import Foundation
import SQLite3

/// Состояние на диске, чтобы не держать списки файлов в памяти:
/// очередь изменённых файлов, запомненные причины пропуска, частота изменений, клоны, итоги папок.
public final class StateDB: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL) {
        sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil)
        exec("""
        PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-512; PRAGMA temp_store=FILE;
        CREATE TABLE IF NOT EXISTS pending(path TEXT PRIMARY KEY, due REAL NOT NULL);
        CREATE INDEX IF NOT EXISTS pending_due ON pending(due);
        CREATE TABLE IF NOT EXISTS skip(dev INTEGER, ino INTEGER, size INTEGER, mtime INTEGER, reason TEXT, PRIMARY KEY(dev, ino));
        CREATE TABLE IF NOT EXISTS churn(path TEXT PRIMARY KEY, count INTEGER, last REAL, until REAL);
        CREATE TABLE IF NOT EXISTS clones(path TEXT PRIMARY KEY, folder TEXT, cloneid INTEGER, refcnt INTEGER);
        CREATE INDEX IF NOT EXISTS clones_id ON clones(cloneid);
        CREATE TABLE IF NOT EXISTS folders(id TEXT PRIMARY KEY, json BLOB);
        """)
    }

    deinit { sqlite3_close(db) }

    func releaseMemory() {
        lock.lock(); defer { lock.unlock() }
        sqlite3_db_release_memory(db)
    }

    @discardableResult
    func exec(_ sql: String) -> Bool { sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK }

    private func withStmt<T>(_ sql: String, _ bind: [Any?], _ body: (OpaquePointer) -> T) -> T? {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return nil }
        defer { sqlite3_finalize(st) }
        for (i, v) in bind.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case let s as String: sqlite3_bind_text(st, idx, s, -1, transient)
            case let d as Double: sqlite3_bind_double(st, idx, d)
            case let n as Int64: sqlite3_bind_int64(st, idx, n)
            case let n as Int: sqlite3_bind_int64(st, idx, Int64(n))
            case let n as UInt64: sqlite3_bind_int64(st, idx, Int64(bitPattern: n))
            case let n as UInt32: sqlite3_bind_int64(st, idx, Int64(n))
            case let d as Data: _ = d.withUnsafeBytes { sqlite3_bind_blob(st, idx, $0.baseAddress, Int32(d.count), transient) }
            default: sqlite3_bind_null(st, idx)
            }
        }
        return body(st)
    }

    private func run(_ sql: String, _ bind: [Any?] = []) {
        lock.lock(); defer { lock.unlock() }
        _ = withStmt(sql, bind) { sqlite3_step($0) }
    }

    private func text(_ st: OpaquePointer, _ col: Int32) -> String {
        sqlite3_column_text(st, col).map { String(cString: $0) } ?? ""
    }

    /// Держит базу на время `body`: другие потоки ждут, записи идут одной транзакцией.
    func transaction(_ body: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        body()
        exec("COMMIT")
    }

    // MARK: Очередь изменённых файлов

    func addPending(_ path: String, due: Double, keepEarlier: Bool = false) {
        if keepEarlier {
            run("INSERT INTO pending(path, due) VALUES(?, ?) ON CONFLICT(path) DO UPDATE SET due = min(due, excluded.due)", [path, due])
        } else {
            run("INSERT INTO pending(path, due) VALUES(?, ?) ON CONFLICT(path) DO UPDATE SET due = excluded.due", [path, due])
        }
    }

    func removePending(_ path: String) { run("DELETE FROM pending WHERE path = ?", [path]) }

    func removePending(under prefix: String) { run("DELETE FROM pending WHERE path = ? OR substr(path, 1, ?) = ?", [prefix, prefix.count + 1, prefix + "/"]) }

    func duePending(now: Double, limit: Int) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return withStmt("SELECT path FROM pending WHERE due <= ? ORDER BY due LIMIT ?", [now, limit]) { st in
            var out: [String] = []
            while sqlite3_step(st) == SQLITE_ROW { out.append(text(st, 0)) }
            return out
        } ?? []
    }

    func pendingCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return withStmt("SELECT count(*) FROM pending", []) { st in sqlite3_step(st) == SQLITE_ROW ? Int(sqlite3_column_int64(st, 0)) : 0 } ?? 0
    }

    func nextDue() -> Double? {
        lock.lock(); defer { lock.unlock() }
        return withStmt("SELECT min(due) FROM pending", []) { st in
            sqlite3_step(st) == SQLITE_ROW && sqlite3_column_type(st, 0) != SQLITE_NULL ? sqlite3_column_double(st, 0) : nil
        } ?? nil
    }

    // MARK: Запомненные причины пропуска (пока файл тот же)

    func skipReason(_ id: FileID, size: Int64, mtime: Int64) -> SkipReason? {
        lock.lock(); defer { lock.unlock() }
        return withStmt("SELECT reason FROM skip WHERE dev = ? AND ino = ? AND size = ? AND mtime = ?", [id.dev, id.ino, size, mtime]) { st in
            sqlite3_step(st) == SQLITE_ROW ? SkipReason(rawValue: text(st, 0)) : nil
        } ?? nil
    }

    func rememberSkip(_ id: FileID, size: Int64, mtime: Int64, _ r: SkipReason) {
        run("INSERT OR REPLACE INTO skip(dev, ino, size, mtime, reason) VALUES(?, ?, ?, ?, ?)", [id.dev, id.ino, size, mtime, r.rawValue])
    }

    func forgetSkips() { run("DELETE FROM skip"); run("DELETE FROM churn WHERE until > 0") }

    // MARK: Файлы, которые часто меняются

    /// Отмечает сжатие. Возвращает, до какого времени файл не трогать (0 — без паузы),
    /// и сжимался ли он раньше вообще (если нет — его экономии ещё нет в итогах).
    func noteCompressed(_ path: String, now: Double, settle: Double) -> (until: Double, firstTime: Bool) {
        lock.lock(); defer { lock.unlock() }
        let prev = withStmt("SELECT count, last FROM churn WHERE path = ?", [path]) { st -> (Int, Double)? in
            sqlite3_step(st) == SQLITE_ROW ? (Int(sqlite3_column_int64(st, 0)), sqlite3_column_double(st, 1)) : nil
        } ?? nil
        var count = 1
        if let (c, last) = prev, now - last < 86400 { count = c + 1 }
        // С третьего сжатия за сутки пауза растёт вдвое: 2×, 4×, 8× задержки… но не больше недели.
        let until = count >= 3 ? now + min(settle * pow(2, Double(count - 2)), 7 * 86400) : 0
        _ = withStmt("INSERT OR REPLACE INTO churn(path, count, last, until) VALUES(?, ?, ?, ?)", [path, count, now, until]) { sqlite3_step($0) }
        return (until, prev == nil)
    }

    func cooldown(_ path: String) -> Double {
        lock.lock(); defer { lock.unlock() }
        return withStmt("SELECT until FROM churn WHERE path = ?", [path]) { st in
            sqlite3_step(st) == SQLITE_ROW ? sqlite3_column_double(st, 0) : 0
        } ?? 0
    }

    func cooling(now: Double, under prefix: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return withStmt("SELECT path FROM churn WHERE until > ? AND substr(path, 1, ?) = ? LIMIT 50", [now, prefix.count + 1, prefix + "/"]) { st in
            var out: [String] = []
            while sqlite3_step(st) == SQLITE_ROW { out.append(text(st, 0)) }
            return out
        } ?? []
    }

    // MARK: Клоны

    func clearClones(folder: String) { run("DELETE FROM clones WHERE folder = ?", [folder]) }

    func addClone(_ path: String, folder: String, id: UInt64, refcnt: UInt32) {
        run("INSERT OR REPLACE INTO clones(path, folder, cloneid, refcnt) VALUES(?, ?, ?, ?)", [path, folder, id, refcnt])
    }

    func removeClone(_ path: String) { run("DELETE FROM clones WHERE path = ?", [path]) }

    /// Семьи, все члены которых найдены, и семьи с членами вне папок.
    func cloneFamilies() -> (complete: [[String]], incomplete: [[String]]) {
        lock.lock(); defer { lock.unlock() }
        var complete: [[String]] = [], incomplete: [[String]] = []
        _ = withStmt("SELECT cloneid, max(refcnt), count(*), group_concat(path, char(0)) FROM clones GROUP BY cloneid", []) { st in
            while sqlite3_step(st) == SQLITE_ROW {
                let refcnt = Int(sqlite3_column_int64(st, 1)), n = Int(sqlite3_column_int64(st, 2))
                // group_concat через нулевой байт: читаем столбец целиком, а не как C-строку.
                let n3 = Int(sqlite3_column_bytes(st, 3))
                let raw = sqlite3_column_blob(st, 3).map { Data(bytes: $0, count: n3) } ?? Data()
                let paths = raw.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
                if n == refcnt { complete.append(paths) } else { incomplete.append(paths) }
            }
        }
        return (complete, incomplete)
    }

    // MARK: Итоги папок

    public func folderState(_ id: UUID) -> FolderState {
        lock.lock(); defer { lock.unlock() }
        let data = withStmt("SELECT json FROM folders WHERE id = ?", [id.uuidString]) { st -> Data? in
            guard sqlite3_step(st) == SQLITE_ROW, let p = sqlite3_column_blob(st, 0) else { return nil }
            return Data(bytes: p, count: Int(sqlite3_column_bytes(st, 0)))
        } ?? nil
        return data.flatMap { try? JSONDecoder().decode(FolderState.self, from: $0) } ?? FolderState()
    }

    func saveFolderState(_ id: UUID, _ s: FolderState) {
        guard let data = try? JSONEncoder().encode(s) else { return }
        run("INSERT OR REPLACE INTO folders(id, json) VALUES(?, ?)", [id.uuidString, data])
    }

    func forgetFolder(_ id: UUID, path: String) {
        run("DELETE FROM folders WHERE id = ?", [id.uuidString])
        clearClones(folder: path)
        removePending(under: path)
        run("DELETE FROM churn WHERE substr(path, 1, ?) = ?", [path.count + 1, path + "/"])
    }
}
