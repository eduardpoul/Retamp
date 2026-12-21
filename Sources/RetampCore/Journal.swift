import CryptoKit
import Darwin
import Foundation

/// Запись о файле, который сейчас сжимается. Пока она есть, рядом лежит клон-копия исходного файла.
/// Клон занимает место только под метаданные: блоки у копии и у файла общие, пока файл не обрезан.
public struct JournalEntry: Codable, Sendable {
    public var id: String
    public var path: String
    public var backup: String
    public var dev: UInt64
    public var ino: UInt64
    public var size: Int64
    public var atime: [Int]
    public var mtime: [Int]
    public var hash: String
    public var created: Double
}

public struct JournalFailure: Error { public let message: String }

enum FileOps {
    /// SHA-256 содержимого, без засорения кэша (F_NOCACHE). nil — файл не прочитать.
    static func hash(path: String, buffers: Buffers? = nil) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        let b = buffers ?? BufferPool.shared.get()
        defer { if buffers == nil { BufferPool.shared.put(b) } }
        var h = SHA256()
        var off: off_t = 0
        while true {
            let n = readFull(fd, b.io, Buffers.ioSize, off)
            if n < 0 { return nil }
            if n == 0 { break }
            h.update(bufferPointer: UnsafeRawBufferPointer(start: b.io, count: n))
            off += off_t(n)
        }
        return hex(h.finalize())
    }

    static func hex(_ d: SHA256.Digest) -> String { d.map { String(format: "%02x", $0) }.joined() }

    /// Переписывает содержимое `fd` данными из файла `from` (тот же inode остаётся).
    static func copyData(from: String, into fd: Int32) -> Bool {
        let src = open(from, O_RDONLY | O_NOFOLLOW)
        guard src >= 0 else { return false }
        defer { close(src) }
        guard ftruncate(fd, 0) == 0 else { return false }
        let b = BufferPool.shared.get()
        defer { BufferPool.shared.put(b) }
        var off: off_t = 0
        while true {
            let n = readFull(src, b.io, Buffers.ioSize, off)
            if n < 0 { return false }
            if n == 0 { break }
            var done = 0
            while done < n {
                let w = pwrite(fd, b.io + done, n - done, off + off_t(done))
                if w < 0 { if errno == EINTR { continue }; return false }
                done += w
            }
            off += off_t(n)
        }
        return fsync(fd) == 0
    }
}

public final class Journal: @unchecked Sendable {
    /// Рабочая папка на других томах и её имя до переименования (версии до 0.1.7 включительно).
    static let volumeWork = "/.retamp-work", oldVolumeWork = "/.tamp-work"
    public let homeWork: String
    public let recovered: String
    private let homeDev: UInt64
    private var dirs: [UInt64: String] = [:]
    private let lock = NSLock()
    public var log: (String) -> Void = { _ in }

    public init(home: URL) {
        homeWork = home.appendingPathComponent("work").path
        recovered = home.appendingPathComponent("recovered").path
        try? FileManager.default.createDirectory(atPath: homeWork, withIntermediateDirectories: true)
        homeDev = Sys.lstat(homeWork).map { FileID($0).dev } ?? 0
    }

    /// Папка для клон-копий на том же томе, что и файл.
    func workDir(for path: String, dev: UInt64) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let d = dirs[dev] { return d }
        let dir: String
        if dev == homeDev {
            dir = homeWork
        } else {
            guard let mp = Sys.mountPoint(path) else { return nil }
            dir = (mp == "/" ? "" : mp) + Self.volumeWork
        }
        if Sys.lstat(dir) == nil {
            guard mkdir(dir, 0o700) == 0 || errno == EEXIST else { return nil }
        }
        guard let st = Sys.lstat(dir), Sys.isDir(st), FileID(st).dev == dev else { return nil }
        dirs[dev] = dir
        return dir
    }

    /// Делает клон-копию файла и записывает журнал. Возвращает запись или текст ошибки.
    func begin(path: String, st: stat, hash: String) -> Result<JournalEntry, JournalFailure> {
        let id = FileID(st)
        guard let dir = workDir(for: path, dev: id.dev) else { return .failure(JournalFailure(message: "нет рабочей папки на томе")) }
        let uid = UUID().uuidString
        let backup = "\(dir)/\(uid).data"
        guard clonefile(path, backup, UInt32(CLONE_NOFOLLOW)) == 0 else {
            return .failure(JournalFailure(message: "клон-копия: \(Sys.lastError)"))
        }
        let e = JournalEntry(
            id: uid, path: path, backup: backup, dev: id.dev, ino: id.ino, size: Int64(st.st_size),
            atime: [Int(st.st_atimespec.tv_sec), st.st_atimespec.tv_nsec],
            mtime: [Int(st.st_mtimespec.tv_sec), st.st_mtimespec.tv_nsec],
            hash: hash, created: Date().timeIntervalSince1970)
        guard write(e, dir: dir) else {
            unlink(backup)
            return .failure(JournalFailure(message: "журнал: \(Sys.lastError)"))
        }
        return .success(e)
    }

    private func write(_ e: JournalEntry, dir: String) -> Bool {
        guard let data = try? JSONEncoder().encode(e) else { return false }
        let tmp = "\(dir)/\(e.id).tmp", final = "\(dir)/\(e.id).json"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return false }
        let ok = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, data.count) } == data.count && fsync(fd) == 0
        close(fd)
        guard ok, rename(tmp, final) == 0 else { unlink(tmp); return false }
        return true
    }

    func finish(_ e: JournalEntry) {
        unlink(e.backup)
        unlink((e.backup as NSString).deletingPathExtension + ".json")
    }

    /// Возвращает файлу исходное содержимое из клон-копии (тот же inode). Вызывается при ошибке и при восстановлении.
    func restore(_ e: JournalEntry) -> Bool {
        guard let st = Sys.lstat(e.path) else {
            // Файла нет: копию не выбрасываем, а кладём в recovered.
            try? FileManager.default.createDirectory(atPath: recovered, withIntermediateDirectories: true)
            let dst = "\(recovered)/\((e.path as NSString).lastPathComponent)-\(e.id)"
            if rename(e.backup, dst) != 0 { _ = copyfile(e.backup, dst, nil, copyfile_flags_t(COPYFILE_ALL)); unlink(e.backup) }
            log("восстановление: \(e.path) пропал, копия сохранена в \(dst)")
            finish(e)
            return true
        }
        guard FileID(st).ino == e.ino else {
            // На месте файла уже другой файл: исходная копия не нужна.
            log("восстановление: \(e.path) заменён другим файлом, копия удалена")
            finish(e)
            return true
        }
        if Sys.isCompressed(st), Int64(st.st_size) == e.size, FileOps.hash(path: e.path) == e.hash {
            finish(e)   // сжатие успело закончиться
            return true
        }
        if !Sys.isCompressed(st) {
            removexattr(e.path, Sys.decmpfsName, XATTR_NOFOLLOW)
            removexattr(e.path, Sys.forkName, XATTR_NOFOLLOW)
            if Int64(st.st_size) == e.size, FileOps.hash(path: e.path) == e.hash {
                restoreTimes(e)
                finish(e)
                return true
            }
        }
        // Открытие на запись распаковывает сжатый файл; дальше пишем исходные данные поверх.
        var fd = open(e.path, O_RDWR | O_NOFOLLOW)
        var mode: mode_t?
        if fd < 0, errno == EACCES || errno == EPERM, st.st_uid == getuid() {
            mode = st.st_mode & 0o7777
            chmod(e.path, st.st_mode & 0o7777 | S_IWUSR)
            fd = open(e.path, O_RDWR | O_NOFOLLOW)
        }
        guard fd >= 0 else { log("восстановление \(e.path): \(Sys.lastError), копия оставлена: \(e.backup)"); return false }
        let ok = FileOps.copyData(from: e.backup, into: fd)
        if let m = mode { fchmod(fd, m) }
        close(fd)
        removexattr(e.path, Sys.decmpfsName, XATTR_NOFOLLOW)
        removexattr(e.path, Sys.forkName, XATTR_NOFOLLOW)
        guard ok, FileOps.hash(path: e.path) == e.hash else {
            log("восстановление \(e.path) не удалось, копия оставлена: \(e.backup)")
            return false
        }
        restoreTimes(e)
        finish(e)
        log("восстановлен из копии: \(e.path)")
        return true
    }

    private func restoreTimes(_ e: JournalEntry) {
        _ = Sys.setTimes(path: e.path, atime: timespec(tv_sec: e.atime[0], tv_nsec: e.atime[1]),
                         mtime: timespec(tv_sec: e.mtime[0], tv_nsec: e.mtime[1]))
    }

    /// Доделывает то, что прервалось (сбой, выключение). `roots` — точки монтирования томов с папками.
    @discardableResult
    public func recoverAll(roots: [String]) -> Int {
        var dirsToCheck = Set([homeWork])
        for r in roots {
            guard let mp = Sys.mountPoint(r) else { continue }
            for w in [Self.volumeWork, Self.oldVolumeWork] { dirsToCheck.insert((mp == "/" ? "" : mp) + w) }
        }
        var n = 0
        for dir in dirsToCheck {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for name in names where name.hasSuffix(".json") {
                guard let data = FileManager.default.contents(atPath: "\(dir)/\(name)"),
                      var e = try? JSONDecoder().decode(JournalEntry.self, from: data) else { continue }
                // Копия всегда лежит рядом с записью. Путь внутри записи мог устареть: папка переехала с Tamp на Retamp.
                e.backup = "\(dir)/\(e.id).data"
                if restore(e) { n += 1 }
            }
            // Копии без записи журнала (сбой между клоном и записью) не нужны.
            for name in names where name.hasSuffix(".data") || name.hasSuffix(".tmp") {
                let base = (name as NSString).deletingPathExtension
                if !names.contains(base + ".json") { unlink("\(dir)/\(name)") }
            }
            if dir != homeWork, (try? FileManager.default.contentsOfDirectory(atPath: dir))?.isEmpty == true { rmdir(dir) }
        }
        return n
    }
}
