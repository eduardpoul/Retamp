import Darwin
import Foundation

/// Обход папки через fts: только обычные файлы, без перехода по ссылкам и на другие тома.
/// Файлы из исключений тоже отдаются обработчику, но с пометкой `excluded`: сжатые среди них входят в итоги,
/// несжатые Retamp не трогает. Ничего не накапливает.
public enum Walker {
    /// `visit(путь, stat, исключён)` возвращает false, чтобы остановить обход.
    public static func walk(_ root: String, excludes: Excludes, visit: (String, stat, Bool) -> Bool) {
        let rootLen = root.hasSuffix("/") ? root.count : root.count + 1
        let cRoot = strdup(root)
        defer { free(cRoot) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cRoot, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return }
        defer { fts_close(fts) }
        // Уровень исключённой папки, внутри которой мы сейчас (−1 — не внутри).
        var excludedLevel = Int16(-1)
        while let ent = fts_read(fts) {
            // Временные объекты Foundation освобождаются после каждого файла, а не в конце обхода.
            let goOn: Bool = autoreleasepool {
                let info = Int32(ent.pointee.fts_info)
                let level = ent.pointee.fts_level
                switch info {
                case FTS_D:
                    guard level > 0 else { return true }
                    let path = String(cString: ent.pointee.fts_path)
                    let name = (path as NSString).lastPathComponent
                    if Excludes.isInternal(name) { fts_set(fts, ent, FTS_SKIP); return true }
                    if excludedLevel < 0 {
                        let rel = path.count > rootLen ? String(path.dropFirst(rootLen)) : name
                        if excludes.folder(name: name, relative: rel) { excludedLevel = level }
                    }
                case FTS_DP:
                    if level == excludedLevel { excludedLevel = -1 }
                case FTS_F:
                    let path = String(cString: ent.pointee.fts_path)
                    let name = (path as NSString).lastPathComponent
                    if Excludes.isInternal(name) { return true }
                    guard let sp = ent.pointee.fts_statp else { return true }
                    return visit(path, sp.pointee, excludedLevel >= 0 || excludes.file(name: name))
                default:
                    break
                }
                return true
            }
            if !goOn { return }
        }
    }
}
