import Darwin
import Foundation

/// Семья клонов APFS: файлы с общим clone id делят одни и те же блоки.
/// Сжать одного члена на месте мало: остальные держат старые блоки, и место только растёт.
/// Поэтому: сжать одного, остальных заменить его клонами и вернуть каждому свои атрибуты, права, флаги и даты.
extension Compressor {
    struct MemberState {
        let path: String
        let st: stat
        let xattrs: [String: [UInt8]]
        let birth: timespec
    }

    /// Результат по каждому пути. Члены, кроме первого сжатого, получают новый inode.
    public func compressFamily(_ paths: [String], _ o: Options = Options()) -> [String: Outcome] {
        var out: [String: Outcome] = [:]
        func all(_ r: SkipReason, _ detail: String? = nil) -> [String: Outcome] {
            for p in paths where out[p] == nil { out[p] = .skip(r, Sys.lstat(p), detail) }
            return out
        }
        guard paths.count > 1 else { return paths.first.map { [$0: compress($0, o)] } ?? [:] }

        // Все члены на месте, одна семья, ни один не открыт и не защищён.
        var members: [MemberState] = []
        var id: UInt64?
        let open = openFiles.current()
        let me = getuid()
        for p in paths {
            guard let st = Sys.lstat(p), Sys.isRegular(st) else { return all(.changed, tr("a member of the clone family is gone", "член семьи пропал")) }
            guard !Sys.isCompressed(st) else { return all(.alreadyCompressed) }
            guard st.st_flags & Sys.immutableFlags == 0 else { return all(.immutable) }
            guard st.st_uid == me else { return all(.permission, tr("a member of the clone family belongs to someone else", "член семьи чужой")) }
            guard !open.contains(FileID(st)) else { return all(.open) }
            guard let ci = Sys.cloneInfo(p), ci.refcnt == UInt32(paths.count) else { return all(.cloneOutside) }
            if id == nil { id = ci.id } else if id != ci.id { return all(.changed, tr("different clone ids", "разные clone id")) }
            if let first = members.first, first.st.st_size != st.st_size { return all(.changed, tr("different sizes", "разный размер")) }
            guard !Sys.hasXattr(path: p, Sys.forkName), !Sys.hasXattr(path: p, Sys.decmpfsName) else { return all(.resourceFork) }
            members.append(MemberState(path: p, st: st, xattrs: Sys.xattrSnapshot(path: p), birth: st.st_birthtimespec))
        }
        // Жёсткие ссылки рвутся у заменяемых членов, поэтому такой член может быть только первым.
        let linked = members.filter { $0.st.st_nlink > 1 }
        if linked.count > 1 { return all(.sharedClone, tr("several members have hard links", "у нескольких членов жёсткие ссылки")) }
        if let l = linked.first, let i = members.firstIndex(where: { $0.path == l.path }) { members.swapAt(0, i) }
        let primary = members[0]

        var po = o
        po.allowShared = true
        let b = BufferPool.shared.get()
        defer { BufferPool.shared.put(b) }
        if let pre = precheck(primary.path, primary.st, po) { return all(pre.reason ?? .error, pre.detail) }
        return finishFamily(members, po, b)
    }

    private func finishFamily(_ members: [MemberState], _ o: Options, _ b: Buffers) -> [String: Outcome] {
        var out: [String: Outcome] = [:]
        let primary = members[0]
        let a: Analysis
        switch analyze(primary.path, primary.st, o, b) {
        case .failure(let f):
            for m in members { out[m.path] = f }
            return out
        case .success(let v): a = v
        }
        if let d = decide(a, o) {
            for m in members { out[m.path] = d }
            return out
        }
        // Содержимое остальных совпадает с первым (clone id это обещает, но проверяем).
        for m in members.dropFirst() where FileOps.hash(path: m.path, buffers: b) != a.hash {
            for x in members { out[x.path] = .skip(.changed, x.st, tr("members of the clone family differ", "содержимое членов семьи разное")) }
            return out
        }
        let size = Int64(primary.st.st_size)
        let before = Sys.physical(primary.st)   // блоки общие: семья занимает их один раз
        if o.dryRun {
            out[primary.path] = Outcome(kind: .wouldCompress, logical: size, before: before, after: a.physicalAfter)
            for m in members.dropFirst() { out[m.path] = Outcome(kind: .wouldCompress, logical: size, before: 0, after: 0) }
            return out
        }
        let first = apply(primary.path, a, o, b)
        out[primary.path] = first
        guard first.kind == .compressed else {
            for m in members.dropFirst() { out[m.path] = .skip(first.reason ?? .error, m.st, tr("the first member was not compressed", "первый член не сжат")) }
            return out
        }
        for m in members.dropFirst() {
            if let err = reclone(from: primary.path, to: m) {
                out[m.path] = .skip(.error, m.st, err)
            } else {
                out[m.path] = Outcome(kind: .compressed, logical: size, before: 0, after: 0)
            }
        }
        return out
    }

    /// Заменяет член семьи клоном сжатого файла и возвращает ему его атрибуты, права, флаги и даты.
    func reclone(from src: String, to m: MemberState) -> String? {
        let dir = (m.path as NSString).deletingLastPathComponent
        guard let dst = Sys.lstat(dir) else { return tr("no such folder", "нет папки") }
        // Файл не должен был измениться с проверки.
        guard let cur = Sys.lstat(m.path), cur.st_ino == m.st.st_ino, Sys.sameTime(cur.st_mtimespec, m.st.st_mtimespec),
              cur.st_size == m.st.st_size, !openFiles.current().contains(FileID(cur)) else { return tr("a member of the clone family changed", "член семьи изменился") }
        let needW = access(dir, W_OK) != 0
        if needW { guard chmod(dir, dst.st_mode & 0o7777 | S_IWUSR) == 0 else { return tr("the folder is read-only", "папка только для чтения") } }
        defer {
            if needW { chmod(dir, dst.st_mode & 0o7777) }
            _ = Sys.setTimes(path: dir, atime: dst.st_atimespec, mtime: dst.st_mtimespec)
        }
        let tmp = "\(dir)/.retamp-\(UUID().uuidString).tmp"
        guard clonefile(src, tmp, UInt32(CLONE_NOFOLLOW | CLONE_NOOWNERCOPY)) == 0 else { return tr("clone: \(Sys.lastError)", "клон: \(Sys.lastError)") }
        var ok = false
        defer { if !ok { unlink(tmp) } }
        chmod(tmp, 0o600)
        let failed = Sys.applyXattrs(path: tmp, m.xattrs)
        guard failed.isEmpty else { return tr("attributes were not written: ", "атрибуты не записались: ") + failed.joined(separator: ", ") }
        let flags = (m.st.st_flags & ~Sys.compressedFlag) | Sys.compressedFlag
        guard chflags(tmp, flags) == 0 else { return tr("flags: \(Sys.lastError)", "флаги: \(Sys.lastError)") }
        guard chmod(tmp, m.st.st_mode & 0o7777) == 0 else { return tr("permissions: \(Sys.lastError)", "права: \(Sys.lastError)") }
        _ = Sys.setTimes(path: tmp, atime: m.st.st_atimespec, mtime: m.st.st_mtimespec)
        _ = Sys.setBirthtime(path: tmp, m.birth)
        guard let t = Sys.lstat(tmp), Sys.isCompressed(t), t.st_size == m.st.st_size else { return tr("the clone is not compressed", "клон не сжат") }
        guard rename(tmp, m.path) == 0 else { return tr("replacing: \(Sys.lastError)", "замена: \(Sys.lastError)") }
        ok = true
        return nil
    }
}
