import Darwin
import Foundation
import RetampSys

/// Файл на томе: номер тома и inode.
public struct FileID: Hashable, Sendable {
    public let dev: UInt64
    public let ino: UInt64
    public init(dev: UInt64, ino: UInt64) { self.dev = dev; self.ino = ino }
    public init(_ st: stat) { dev = UInt64(UInt32(bitPattern: st.st_dev)); ino = st.st_ino }
}

public struct CloneInfo: Sendable {
    public let id: UInt64
    public let refcnt: UInt32
    public let privateSize: Int64
}

/// Тонкие обёртки над вызовами POSIX. Пути всегда без перехода по ссылкам (NOFOLLOW).
public enum Sys {
    public static let compressedFlag = UInt32(UF_COMPRESSED)
    public static let immutableFlags = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
    public static let decmpfsName = "com.apple.decmpfs"
    public static let forkName = "com.apple.ResourceFork"

    public static func lstat(_ path: String) -> stat? {
        var st = stat()
        return Darwin.lstat(path, &st) == 0 ? st : nil
    }

    public static func fstat(_ fd: Int32) -> stat? {
        var st = stat()
        return Darwin.fstat(fd, &st) == 0 ? st : nil
    }

    public static func isRegular(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFREG }
    public static func isDir(_ st: stat) -> Bool { (st.st_mode & S_IFMT) == S_IFDIR }
    public static func isCompressed(_ st: stat) -> Bool { st.st_flags & compressedFlag != 0 }
    public static func physical(_ st: stat) -> Int64 { Int64(st.st_blocks) * 512 }
    public static func round4k(_ n: Int64) -> Int64 { (n + 4095) / 4096 * 4096 }

    public static func cloneInfo(_ path: String) -> CloneInfo? {
        var ci = retamp_clone_info()
        guard retamp_clone_info_path(path, &ci) == 0 else { return nil }
        return CloneInfo(id: ci.clone_id, refcnt: ci.refcnt, privateSize: ci.private_size)
    }

    public static var lastError: String { String(cString: strerror(errno)) }

    // MARK: Расширенные атрибуты

    public static func xattrNames(path: String, showCompression: Bool = false) -> [String] {
        let opts = XATTR_NOFOLLOW | (showCompression ? XATTR_SHOWCOMPRESSION : 0)
        let n = listxattr(path, nil, 0, opts)
        guard n > 0 else { return [] }
        var buf = [CChar](repeating: 0, count: n)
        let m = listxattr(path, &buf, n, opts)
        guard m > 0 else { return [] }
        return splitNames(buf, m)
    }

    public static func xattrNames(fd: Int32) -> [String] {
        let n = flistxattr(fd, nil, 0, 0)
        guard n > 0 else { return [] }
        var buf = [CChar](repeating: 0, count: n)
        let m = flistxattr(fd, &buf, n, 0)
        guard m > 0 else { return [] }
        return splitNames(buf, m)
    }

    private static func splitNames(_ buf: [CChar], _ len: Int) -> [String] {
        var out: [String] = []
        var start = 0
        for i in 0..<len where buf[i] == 0 {
            if i > start {
                let bytes = buf[start..<i].map { UInt8(bitPattern: $0) }
                out.append(String(decoding: bytes, as: UTF8.self))
            }
            start = i + 1
        }
        return out
    }

    public static func hasXattr(path: String, _ name: String) -> Bool {
        getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    public static func xattr(path: String, _ name: String) -> [UInt8]? {
        let n = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard n >= 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: max(n, 1))
        let m = getxattr(path, name, &buf, n, 0, XATTR_NOFOLLOW)
        guard m >= 0 else { return nil }
        return Array(buf.prefix(m))
    }

    /// Тип сжатия decmpfs у сжатого файла (12 — LZFSE, 14 — LZBITMAP и т. д.); nil — файл не сжат.
    public static func compressionType(path: String) -> UInt32? {
        guard let st = lstat(path), isCompressed(st) else { return nil }
        var h = [UInt8](repeating: 0, count: 4096)   // атрибут не бывает больше 3802 байт
        let n = getxattr(path, decmpfsName, &h, h.count, 0, XATTR_NOFOLLOW | XATTR_SHOWCOMPRESSION)
        guard n >= 16 else { return nil }
        return h[4..<8].reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// Название алгоритма по типу decmpfs.
    public static func compressionName(_ type: UInt32) -> String {
        switch type {
        case 3, 4: "zlib"
        case 7, 8: "LZVN"
        case 11, 12: "LZFSE"
        case 13, 14: "LZBITMAP"
        default: tr("type \(type)", "тип \(type)")
        }
    }

    /// Все пользовательские атрибуты файла (без служебных атрибутов сжатия).
    public static func xattrSnapshot(path: String) -> [String: [UInt8]] {
        var out: [String: [UInt8]] = [:]
        for name in xattrNames(path: path) {
            if let v = xattr(path: path, name) { out[name] = v }
        }
        return out
    }

    /// Делает набор атрибутов файла равным `want`. Возвращает имена, которые не удалось записать.
    @discardableResult
    public static func applyXattrs(path: String, _ want: [String: [UInt8]]) -> [String] {
        var failed: [String] = []
        for name in xattrNames(path: path) where want[name] == nil {
            if removexattr(path, name, XATTR_NOFOLLOW) != 0 { failed.append(name) }
        }
        let have = xattrSnapshot(path: path)
        for (name, value) in want where have[name] != value {
            let r = value.withUnsafeBytes { setxattr(path, name, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
            if r != 0 { failed.append(name) }
        }
        return failed
    }

    // MARK: Время

    public static func birthtime(_ st: stat) -> timespec { st.st_birthtimespec }

    public static func setTimes(fd: Int32, atime: timespec, mtime: timespec) -> Bool {
        var ts = [atime, mtime]
        return futimens(fd, &ts) == 0
    }

    public static func setTimes(path: String, atime: timespec, mtime: timespec) -> Bool {
        var ts = [atime, mtime]
        return utimensat(AT_FDCWD, path, &ts, AT_SYMLINK_NOFOLLOW) == 0
    }

    public static func setBirthtime(path: String, _ t: timespec) -> Bool { retamp_set_crtime_path(path, t) == 0 }

    public static func sameTime(_ a: timespec, _ b: timespec) -> Bool { a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec }

    public static func seconds(_ t: timespec) -> Double { Double(t.tv_sec) + Double(t.tv_nsec) / 1e9 }

    // MARK: Тома

    public static func mountPoint(_ path: String) -> String? {
        var sfs = statfs()
        guard statfs(path, &sfs) == 0 else { return nil }
        return withUnsafePointer(to: &sfs.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    public static func fsType(_ path: String) -> String? {
        var sfs = statfs()
        guard statfs(path, &sfs) == 0 else { return nil }
        return withUnsafePointer(to: &sfs.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
    }

    public static func footprint() -> UInt64 { retamp_footprint() }

    public static func processRunning(_ needle: String) -> Bool { retamp_process_running(needle) != 0 }

    /// Windows-программы, запущенные в Wine (имена .exe в нижнем регистре).
    public static func windowsProcesses() -> [String] {
        guard let p = retamp_windows_processes() else { return [] }
        defer { free(p) }
        return String(cString: p).split(separator: "\n").map(String.init)
    }

    /// Служебные программы Wine, Steam и лаунчеров: они работают и без игры.
    static let notGames: Set<String> = [
        "steam.exe", "steamwebhelper.exe", "steamservice.exe", "steamerrorreporter.exe", "steamerrorreporter64.exe",
        "services.exe", "winedevice.exe", "plugplay.exe", "svchost.exe", "explorer.exe", "rpcss.exe", "conhost.exe",
        "start.exe", "winedbg.exe", "rundll32.exe", "wineboot.exe", "cmd.exe", "tabtip.exe", "mscorsvw.exe",
        "msiexec.exe", "regsvr32.exe", "iexplore.exe", "control.exe", "winemenubuilder.exe", "crashpad_handler.exe",
        "epicgameslauncher.exe", "epicwebhelper.exe", "eadesktop.exe", "eabackgroundservice.exe", "battle.net.exe",
        "agent.exe", "galaxyclient.exe", "galaxyclient helper.exe", "upc.exe", "uplaywebcore.exe", "ubisoftconnect.exe",
        "gameoverlayui.exe", "gameoverlayui64.exe",
    ]

    /// Идёт ли игра Windows (а не только Steam или лаунчер в фоне).
    public static func windowsGameRunning() -> Bool {
        guard processRunning("wineserver") else { return false }
        return windowsProcesses().contains { !notGames.contains($0) }
    }

    /// Все файлы, которые сейчас открыты или отображены в память программами этого пользователя.
    public static func openFiles() -> Set<FileID> {
        var ptr: UnsafeMutablePointer<retamp_file_id>?
        let n = retamp_open_files(&ptr)
        defer { free(ptr) }
        guard n > 0, let p = ptr else { return [] }
        var out = Set<FileID>(minimumCapacity: n)
        for i in 0..<n { out.insert(FileID(dev: p[i].dev, ino: p[i].ino)) }
        return out
    }
}

/// Снимок открытых файлов, который обновляется не чаще раза в `ttl` секунд.
public final class OpenFilesCache: @unchecked Sendable {
    private let lock = NSLock()
    private var set: Set<FileID> = []
    private var taken: Double = 0
    public var ttl: Double

    public init(ttl: Double = 10) { self.ttl = ttl }

    public func current() -> Set<FileID> {
        lock.lock(); defer { lock.unlock() }
        let now = Date().timeIntervalSince1970
        if now - taken > ttl {
            set = Sys.openFiles()
            taken = Date().timeIntervalSince1970
        }
        return set
    }

    public func invalidate() {
        lock.lock(); taken = 0; set = []; lock.unlock()
    }
}
