import CryptoKit
import Darwin
import Foundation

/// Почему файл не сжат.
public enum SkipReason: String, Codable, Sendable, CaseIterable {
    case notRegular, empty, alreadyCompressed, immutable, resourceFork, staleXattr
    case compressedType, incompressible, forkTooLarge
    case open, changed, permission, sharedClone, cloneOutside, cooldown, recent, excluded, bigFile, error

    /// Причина не уйдёт сама, пока файл не изменится: её можно запомнить.
    public var isLasting: Bool {
        switch self {
        case .incompressible, .forkTooLarge, .resourceFork, .compressedType, .permission, .immutable, .staleXattr: true
        default: false
        }
    }

    public var title: String {
        switch self {
        case .notRegular: tr("not a regular file", "не обычный файл")
        case .empty: tr("empty", "пустой")
        case .alreadyCompressed: tr("already compressed", "уже сжат")
        case .immutable: tr("locked with the uchg flag", "защищён флагом uchg")
        case .resourceFork: tr("has a resource fork", "есть resource fork")
        case .staleXattr: tr("leftovers of another compression", "остатки чужого сжатия")
        case .compressedType: tr("already compressed format", "уже сжатый формат")
        case .incompressible: tr("does not compress", "не сжимается")
        case .forkTooLarge: tr("over 4 GiB when compressed", "сжатое больше 4 ГиБ")
        case .open: tr("open in an app", "открыт программой")
        case .changed: tr("changed while being compressed", "менялся во время сжатия")
        case .permission: tr("no permission", "нет прав")
        case .sharedClone: tr("clone of another file", "клон другого файла")
        case .cloneOutside: tr("clones with copies outside the folders", "клоны с копиями вне папок")
        case .cooldown: tr("changes often", "часто меняется")
        case .recent: tr("changed recently", "изменён недавно")
        case .excluded: tr("excluded", "в исключениях")
        case .bigFile: tr("over 5 GB", "больше 5 ГБ")
        case .error: tr("error", "ошибка")
        }
    }
}

public struct Outcome: Sendable, Error {
    public enum Kind: Sendable, Equatable {
        case compressed, wouldCompress, skipped(SkipReason)
    }
    public var kind: Kind
    public var logical: Int64 = 0
    public var before: Int64 = 0   // занято до
    public var after: Int64 = 0    // занято после (для оценки — ожидаемое)
    public var detail: String?

    static func skip(_ r: SkipReason, _ st: stat? = nil, _ detail: String? = nil) -> Outcome {
        var o = Outcome(kind: .skipped(r), detail: detail)
        if let st { o.logical = Int64(st.st_size); o.before = Sys.physical(st); o.after = o.before }
        return o
    }

    public var reason: SkipReason? { if case .skipped(let r) = kind { return r }; return nil }
    public var saved: Int64 { before - after }
}

/// Результат чтения файла: размеры сжатых блоков, хэш и, если файл небольшой, сами сжатые блоки.
struct Analysis {
    var st: stat
    var sizes: [UInt32] = []
    var payload: UInt64 = 0
    var kept: [UInt8]? = []        // сжатые блоки подряд; nil — не поместились, при записи сжимаем заново
    var hash = ""
    var algorithm: Algorithm

    var inline: Bool { sizes.count == 1 && Int(payload) <= Decmpfs.maxInline && kept != nil }
    var forkSize: UInt64 { Decmpfs.forkSize(sizes: sizes, payload: payload) }
    var physicalAfter: Int64 { inline ? 0 : Sys.round4k(Int64(forkSize)) }
    var compressedTotal: UInt64 { inline ? payload : forkSize }
}

/// Сжимает файлы на месте: тот же inode, жёсткие ссылки, атрибуты (quarantine, provenance) и даты остаются.
/// Порядок: прочитать и сжать в памяти (ничего не пишется) → решить → клон-копия и журнал →
/// записать decmpfs и resource fork → обрезать данные и поставить флаг сжатия → вернуть даты →
/// перечитать через ядро и сверить хэш → убрать копию.
public final class Compressor: @unchecked Sendable {
    public struct Options: Sendable {
        public var algorithm: Algorithm = .lzbitmap
        public var dryRun = false
        public var allowShared = false
        public var verify = true
        public var maxRatio = 0.95
        public var keepLimit = 2 << 20      // сжатое держим в памяти до 2 МиБ, больше — второй проход
        public var skipCompressedTypes = true
        /// Файлы больше этого размера не сжимать (nil — без ограничения).
        public var maxFileSize: Int64?
        public init() {}
    }

    public let journal: Journal
    public let openFiles: OpenFilesCache
    /// Для проверок: вызывается в точках записи; бросив ошибку, можно изобразить сбой.
    public var hook: ((String) throws -> Void)?

    static let compressedTypes: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "avif", "mp4", "mov", "m4v", "mkv", "avi", "webm",
        "mp3", "m4a", "aac", "flac", "ogg", "opus", "zip", "gz", "tgz", "bz2", "xz", "zst", "7z", "rar", "lz4",
        "lzma", "br", "dmg", "pkg", "xip", "ipa", "apk", "jar", "whl", "bik", "bk2", "usm", "ktx2", "basis",
    ]

    public init(journal: Journal, openFiles: OpenFilesCache) {
        self.journal = journal
        self.openFiles = openFiles
    }

    struct Stop: Error { let outcome: Outcome }

    // MARK: Проверки до чтения

    func precheck(_ path: String, _ st: stat, _ o: Options) -> Outcome? {
        guard Sys.isRegular(st) else { return .skip(.notRegular, st) }
        if Sys.isCompressed(st) { return .skip(.alreadyCompressed, st) }
        if st.st_flags & Sys.immutableFlags != 0 { return .skip(.immutable, st) }
        if st.st_size == 0 { return .skip(.empty, st) }
        if o.skipCompressedTypes {
            let ext = (path as NSString).pathExtension.lowercased()
            if !ext.isEmpty, Self.compressedTypes.contains(ext) { return .skip(.compressedType, st) }
        }
        if let m = o.maxFileSize, Int64(st.st_size) > m { return .skip(.bigFile, st) }
        if Sys.hasXattr(path: path, Sys.forkName) { return .skip(.resourceFork, st) }
        if Sys.hasXattr(path: path, Sys.decmpfsName) { return .skip(.staleXattr, st) }
        if !o.allowShared, let ci = Sys.cloneInfo(path), ci.refcnt > 1 { return .skip(.sharedClone, st) }
        if openFiles.current().contains(FileID(st)) { return .skip(.open, st) }
        return nil
    }

    // MARK: Первый проход: только чтение

    func analyze(_ path: String, _ st: stat, _ o: Options, _ b: Buffers) -> Result<Analysis, Outcome> {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return .failure(.skip(errno == EACCES || errno == EPERM ? .permission : .error, st, Sys.lastError)) }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        guard let fst = Sys.fstat(fd), fst.st_ino == st.st_ino, fst.st_size == st.st_size else { return .failure(.skip(.changed, st)) }
        var a = Analysis(st: st, algorithm: o.algorithm)
        let size = Int64(st.st_size)
        let nb = Int((size + Int64(Decmpfs.blockSize) - 1) / Int64(Decmpfs.blockSize))
        a.sizes.reserveCapacity(nb)
        var hasher = SHA256()
        var off: Int64 = 0
        while off < size {
            let want = Int(min(Int64(Decmpfs.blockSize), size - off))
            let n = readFull(fd, b.src, want, off_t(off))
            guard n == want else { return .failure(.skip(n < 0 ? .error : .changed, st, n < 0 ? Sys.lastError : nil)) }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: b.src, count: n))
            let c = b.encode(n, o.algorithm)
            guard c > 0 else { return .failure(.skip(.error, st, tr("the codec did not compress a block", "кодек не сжал блок"))) }
            a.sizes.append(UInt32(c))
            a.payload += UInt64(c)
            if a.kept != nil {
                if a.kept!.count + c <= o.keepLimit {
                    a.kept!.append(contentsOf: UnsafeBufferPointer(start: b.dst, count: c))
                } else {
                    a.kept = nil
                }
            }
            off += Int64(n)
        }
        // Файл вырос, пока его читали?
        if readFull(fd, b.src, 1, off_t(size)) != 0 { return .failure(.skip(.changed, st)) }
        a.hash = FileOps.hex(hasher.finalize())
        return .success(a)
    }

    func decide(_ a: Analysis, _ o: Options) -> Outcome? {
        let st = a.st
        if !a.inline, a.forkSize > Decmpfs.maxFork { return .skip(.forkTooLarge, st) }
        if Double(a.compressedTotal) > o.maxRatio * Double(st.st_size) || a.physicalAfter >= Sys.physical(st) {
            return .skip(.incompressible, st)
        }
        return nil
    }

    // MARK: Вход

    public func compress(_ path: String, _ o: Options = Options()) -> Outcome {
        guard let st = Sys.lstat(path) else { return .skip(.error, nil, tr("no such file", "нет файла")) }
        if let out = precheck(path, st, o) { return out }
        let b = BufferPool.shared.get()
        defer { BufferPool.shared.put(b) }
        let a: Analysis
        switch analyze(path, st, o, b) {
        case .failure(let out): return out
        case .success(let v): a = v
        }
        if let out = decide(a, o) { return out }
        if o.dryRun {
            return Outcome(kind: .wouldCompress, logical: Int64(st.st_size), before: Sys.physical(st), after: a.physicalAfter)
        }
        return apply(path, a, o, b)
    }

    // MARK: Запись

    func apply(_ path: String, _ a: Analysis, _ o: Options, _ b: Buffers) -> Outcome {
        let st = a.st
        var fd = open(path, O_RDWR | O_NOFOLLOW)
        var restoreMode: mode_t?
        if fd < 0, errno == EACCES || errno == EPERM, st.st_uid == getuid() {
            restoreMode = st.st_mode & 0o7777
            if chmod(path, st.st_mode & 0o7777 | S_IWUSR) == 0 { fd = open(path, O_RDWR | O_NOFOLLOW) }
        }
        guard fd >= 0 else {
            if let m = restoreMode { chmod(path, m) }
            return .skip(.permission, st, Sys.lastError)
        }
        var closed = false
        defer {
            if !closed {
                if let m = restoreMode { fchmod(fd, m) }
                close(fd)
            }
        }
        // Запись resource fork сама меняет mtime, поэтому после записи mtime уже не сравнить:
        // перед записью проверяем всё, после — inode, размер и флаг.
        func unchanged(checkTime: Bool) -> Bool {
            guard let f = Sys.fstat(fd) else { return false }
            return f.st_ino == st.st_ino && f.st_size == st.st_size && !Sys.isCompressed(f)
                && (!checkTime || Sys.sameTime(f.st_mtimespec, st.st_mtimespec))
        }
        guard unchanged(checkTime: true) else { return .skip(.changed, st) }

        let entry: JournalEntry
        switch journal.begin(path: path, st: st, hash: a.hash) {
        case .failure(let f): return .skip(.error, st, f.message)
        case .success(let e): entry = e
        }
        func dropXattrs() {
            fremovexattr(fd, Sys.decmpfsName, 0)
            fremovexattr(fd, Sys.forkName, 0)
        }
        do {
            try hook?("backup")
            // Атрибуты сжатия.
            var header = Decmpfs.header(type: a.inline ? o.algorithm.inlineType : o.algorithm.forkType, size: UInt64(st.st_size))
            if a.inline { header.append(contentsOf: a.kept!) }
            guard header.withUnsafeBytes({ fsetxattr(fd, Sys.decmpfsName, $0.baseAddress, header.count, 0, 0) }) == 0 else {
                throw Stop(outcome: .skip(.error, st, "decmpfs: \(Sys.lastError)"))
            }
            if !a.inline { try writeFork(fd, a, o, b) }
            try hook?("xattrs")
            guard unchanged(checkTime: false) else { throw Stop(outcome: .skip(.changed, st)) }
        } catch {
            dropXattrs()
            if (error as? Stop)?.outcome.reason != .changed {
                _ = Sys.setTimes(fd: fd, atime: st.st_atimespec, mtime: st.st_mtimespec)
            }
            journal.finish(entry)
            if let s = error as? Stop { return s.outcome }
            return .skip(.error, st, "\(error)")
        }

        // Точка невозврата: данные уходят, остаётся сжатая копия в атрибутах и клон-копия в рабочей папке.
        var failure: String?
        if ftruncate(fd, 0) != 0 {
            failure = tr("truncating: \(Sys.lastError)", "обрезка: \(Sys.lastError)")
        } else {
            do { try hook?("truncate") } catch {
                // Изображаем сбой: файл остаётся как есть до восстановления по журналу.
                if let m = restoreMode { fchmod(fd, m) }
                close(fd); closed = true
                return .skip(.error, st, tr("interrupted after truncating", "прервано после обрезки"))
            }
            if fchflags(fd, st.st_flags | Sys.compressedFlag) != 0 { failure = tr("compression flag: \(Sys.lastError)", "флаг сжатия: \(Sys.lastError)") }
        }
        if let failure {
            // Вернуть данные из копии в тот же файл.
            let back = FileOps.copyData(from: entry.backup, into: fd)
            dropXattrs()
            _ = Sys.setTimes(fd: fd, atime: st.st_atimespec, mtime: st.st_mtimespec)
            if back { journal.finish(entry) }
            return .skip(.error, st, failure + (back ? "" : tr("; the copy is kept: \(entry.backup)", "; копия оставлена: \(entry.backup)")))
        }
        _ = Sys.setTimes(fd: fd, atime: st.st_atimespec, mtime: st.st_mtimespec)
        if let m = restoreMode { fchmod(fd, m) }
        close(fd); closed = true

        if let hook {
            do { try hook("flag") } catch { return .skip(.error, st, tr("interrupted after setting the flag", "прервано после флага")) }
        }

        // Проверка: читает ядро, распаковывая файл.
        guard let now = Sys.lstat(path), Sys.isCompressed(now), now.st_size == st.st_size else {
            _ = journal.restore(entry)
            return .skip(.error, st, tr("the file did not look compressed after writing, restored", "после записи файл не выглядит сжатым — восстановлен"))
        }
        if o.verify, FileOps.hash(path: path, buffers: b) != a.hash {
            _ = journal.restore(entry)
            return .skip(.error, st, tr("verification failed, the file was restored from the copy", "сверка не сошлась — файл восстановлен из копии"))
        }
        journal.finish(entry)
        return Outcome(kind: .compressed, logical: Int64(st.st_size), before: Sys.physical(st), after: Sys.physical(now))
    }

    /// Таблица блоков и сами блоки — в resource fork, кусками до 256 КиБ.
    private func writeFork(_ fd: Int32, _ a: Analysis, _ o: Options, _ b: Buffers) throws {
        let st = a.st
        let table = Decmpfs.table(sizes: a.sizes)
        var pos: UInt64 = 0
        func put(_ p: UnsafeRawPointer, _ n: Int) throws {
            var done = 0
            while done < n {
                let chunk = min(n - done, Buffers.ioSize)
                if fsetxattr(fd, Sys.forkName, p + done, chunk, UInt32(pos), 0) != 0 {
                    throw Stop(outcome: .skip(.error, st, "resource fork: \(Sys.lastError)"))
                }
                pos += UInt64(chunk)
                done += chunk
            }
        }
        try table.withUnsafeBytes { try put($0.baseAddress!, table.count) }
        if let kept = a.kept {
            try kept.withUnsafeBytes { try put($0.baseAddress!, kept.count) }
            return
        }
        // Второй проход для больших файлов: сжимаем заново тем же кодеком и пишем сразу.
        let src = fd
        _ = fcntl(src, F_NOCACHE, 1)
        var hasher = SHA256()
        var fill = 0
        var off: Int64 = 0
        for (i, expect) in a.sizes.enumerated() {
            let want = Int(min(Int64(Decmpfs.blockSize), Int64(st.st_size) - off))
            let n = readFull(src, b.src, want, off_t(off))
            guard n == want else { throw Stop(outcome: .skip(.changed, st)) }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: b.src, count: n))
            let c = b.encode(n, o.algorithm)
            guard c == Int(expect) else { throw Stop(outcome: .skip(.changed, st, tr("block \(i) compressed differently", "блок \(i) сжался иначе"))) }
            if fill + c > Buffers.ioSize {
                try put(b.io, fill)
                fill = 0
            }
            memcpy(b.io + fill, b.dst, c)
            fill += c
            off += Int64(n)
        }
        if fill > 0 { try put(b.io, fill) }
        guard FileOps.hex(hasher.finalize()) == a.hash else { throw Stop(outcome: .skip(.changed, st)) }
    }

    // MARK: Распаковка

    /// Распаковывает файл на месте: открытие на запись заставляет ядро записать данные обратно. Даты остаются.
    public func decompress(_ path: String) -> Outcome {
        guard let st = Sys.lstat(path) else { return .skip(.error, nil, tr("no such file", "нет файла")) }
        guard Sys.isRegular(st), Sys.isCompressed(st) else { return .skip(.notRegular, st) }
        if openFiles.current().contains(FileID(st)) { return .skip(.open, st) }
        var fd = open(path, O_RDWR | O_NOFOLLOW)
        var mode: mode_t?
        if fd < 0, errno == EACCES || errno == EPERM, st.st_uid == getuid() {
            mode = st.st_mode & 0o7777
            chmod(path, st.st_mode & 0o7777 | S_IWUSR)
            fd = open(path, O_RDWR | O_NOFOLLOW)
        }
        guard fd >= 0 else { if let m = mode { chmod(path, m) }; return .skip(.permission, st, Sys.lastError) }
        _ = Sys.setTimes(fd: fd, atime: st.st_atimespec, mtime: st.st_mtimespec)
        if let m = mode { fchmod(fd, m) }
        close(fd)
        guard let now = Sys.lstat(path) else { return .skip(.error, st) }
        if Sys.isCompressed(now) { return .skip(.error, st, tr("the kernel did not decompress it", "ядро не распаковало")) }
        return Outcome(kind: .compressed, logical: Int64(st.st_size), before: Sys.physical(st), after: Sys.physical(now))
    }
}
