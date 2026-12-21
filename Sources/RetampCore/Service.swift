import Darwin
import Foundation
import IOKit.ps

/// Что показать в интерфейсе: состояние, текущее дело и итоги папок.
public struct Snapshot: Sendable {
    public enum State: Sendable, Equatable { case idle, working, paused(String) }
    public struct Folder: Sendable, Identifiable {
        public var config: FolderConfig
        public var state: FolderState
        public var busy: Service.ScanKind?
        /// Обход стоит в очереди: идёт другой или пауза.
        public var waiting = false
        public var id: UUID { config.id }
    }
    public var state: State = .idle
    public var activity: String?
    public var done = 0
    public var total = 0
    public var folders: [Folder] = []
    public var pending = 0
    public var nextScan: (name: String, date: Date)?
    public var settings = Settings()
    public var totalSaved: Int64 { folders.filter(\.config.enabled).reduce(0) { $0 + $1.state.stats.saved } }
}

public final class Service: @unchecked Sendable {
    public enum ScanKind: String, Sendable { case estimate, compress, decompress }

    public let paths: AppPaths
    public let log: Log
    public let db: StateDB
    public let journal: Journal
    public let compressor: Compressor
    let openFiles = OpenFilesCache(ttl: 10)

    private let q = DispatchQueue(label: "retamp.service", qos: .utility, autoreleaseFrequency: .workItem)
    private let scanQ = DispatchQueue(label: "retamp.scan", qos: .background, autoreleaseFrequency: .workItem)
    private let work = OperationQueue()

    // Всё ниже меняется только на q.
    private var settings: Settings
    private var states: [UUID: FolderState] = [:]
    private var watcher: Watcher?
    private var timer: DispatchSourceTimer?
    private var inFlight = Set<String>()
    private var scans: [(UUID, ScanKind)] = []
    private var scanning: (UUID, ScanKind)?
    private var scanSeen = 0
    private var cancelScan = false
    private var batchDone = 0, batchTotal = 0
    private var pausedReason: String?
    private var gameRunning = false, lastGameCheck = 0.0
    private var snapshotQueued = false
    private var wasIdle = false
    private var estimated = Set<UUID>()
    private var rulesChanged: [UUID: Double] = [:]
    private let pausedFlag = Flag()
    /// Файлы (по inode), над которыми идёт работа: жёсткие ссылки — один файл под разными именами.
    private let busyFiles = BusySet()

    /// Вызывается на главном потоке при изменениях.
    public var onChange: ((Snapshot) -> Void)?

    public init(paths: AppPaths = AppPaths()) {
        self.paths = paths
        log = Log(url: paths.log)
        db = StateDB(url: paths.database)
        journal = Journal(home: paths.home)
        compressor = Compressor(journal: journal, openFiles: openFiles)
        settings = Settings.load(paths)
        work.qualityOfService = .background
        work.maxConcurrentOperationCount = max(1, settings.parallel)
        journal.log = { [weak self] in self?.log.write($0) }
        for f in settings.folders { states[f.id] = db.folderState(f.id) }
    }

    // MARK: Запуск

    public func start() {
        q.async { [self] in
            let restored = journal.recoverAll(roots: settings.folders.map(\.path))
            if restored > 0 { log.write("после сбоя доделано файлов: \(restored)") }
            log.write("Retamp запущен, папок: \(settings.folders.count), под наблюдением: \(settings.folders.filter(\.enabled).count)")
            restartWatcher()
            let t = DispatchSource.makeTimerSource(queue: q)
            t.schedule(deadline: .now() + 2, repeating: 10, leeway: .seconds(2))
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
            emit()
        }
    }

    public func stop() {
        q.sync {
            saveEventIds()
            watcher?.stop(); watcher = nil
            timer?.cancel(); timer = nil
            cancelScan = true
        }
        work.cancelAllOperations()
        work.waitUntilAllOperationsAreFinished()
    }

    // MARK: Команды из интерфейса

    public var currentSettings: Settings { q.sync { settings } }

    public func change(_ body: @escaping (inout Settings) -> Void) {
        q.async { [self] in
            let before = settings
            body(&settings)
            settings.save(paths)
            work.maxConcurrentOperationCount = max(1, settings.parallel)
            if before.folders.map({ [$0.path, "\($0.enabled)"] }) != settings.folders.map({ [$0.path, "\($0.enabled)"] }) { restartWatcher() }
            // Поменялись исключения или правило для больших файлов: новый обход — когда правки закончатся.
            for f in settings.folders {
                if let o = before.folders.first(where: { $0.id == f.id }), before.rules(for: o) != settings.rules(for: f) {
                    rulesChanged[f.id] = Date().timeIntervalSince1970
                }
            }
            tick()
            emit()
        }
    }

    /// Добавляет папку и сразу оценивает её (ничего не записывая).
    @discardableResult
    public func addFolder(_ path: String, enable: Bool = false, settle: Double? = nil, rescan: Double? = nil) -> UUID {
        var f = FolderConfig(path: path)
        if let settle { f.settle = settle }
        if let rescan { f.rescan = rescan }
        f.enabled = enable
        q.async { [self] in
            guard !settings.folders.contains(where: { $0.path == f.path }) else { return }
            settings.folders.append(f)
            settings.save(paths)
            states[f.id] = FolderState()
            log.write("добавлена папка \(f.path)")
            if enable { restartWatcher(); schedule(f.id, .compress) } else { schedule(f.id, .estimate) }
            emit()
        }
        return f.id
    }

    public func enableFolder(_ id: UUID) {
        q.async { [self] in
            guard let i = settings.folders.firstIndex(where: { $0.id == id }) else { return }
            settings.folders[i].enabled = true
            settings.save(paths)
            log.write("сжатие и наблюдение: \(settings.folders[i].path)")
            restartWatcher()
            schedule(id, .compress)
            emit()
        }
    }

    public func removeFolder(_ id: UUID) {
        q.async { [self] in
            guard let f = settings.folders.first(where: { $0.id == id }) else { return }
            if scanning?.0 == id { cancelScan = true }
            scans.removeAll { $0.0 == id }
            settings.folders.removeAll { $0.id == id }
            settings.save(paths)
            states[id] = nil
            db.forgetFolder(id, path: f.path)
            log.write("папка убрана из Retamp: \(f.path)")
            restartWatcher()
            emit()
        }
    }

    public func decompressFolder(_ id: UUID) {
        q.async { [self] in
            guard let i = settings.folders.firstIndex(where: { $0.id == id }) else { return }
            settings.folders[i].enabled = false
            settings.save(paths)
            if scanning?.0 == id { cancelScan = true }
            scans.removeAll { $0.0 == id }
            db.removePending(under: settings.folders[i].path)
            restartWatcher()
            schedule(id, .decompress)
            emit()
        }
    }

    /// Полный обход сейчас: одной папки или всех, за которыми идёт наблюдение.
    public func checkNow(_ id: UUID? = nil) {
        q.async { [self] in
            for f in settings.folders where f.enabled && (id == nil || f.id == id) { schedule(f.id, .compress) }
            emit()
        }
    }

    public func estimate(_ id: UUID) { q.async { [self] in schedule(id, .estimate); emit() } }

    /// Сжать папку один раз, не включая наблюдение.
    public func compressOnce(_ id: UUID) { q.async { [self] in schedule(id, .compress); emit() } }

    /// Сохранить настройки одной папки.
    public func update(_ folder: FolderConfig) {
        change { s in
            if let i = s.folders.firstIndex(where: { $0.id == folder.id }) { s.folders[i] = folder }
        }
    }

    /// Забыть запомненные причины пропуска: при следующем обходе всё проверится заново.
    public func forgetSkips() { q.async { [self] in db.forgetSkips(); log.write("запомненные пропуски сброшены") } }

    public func pause(for seconds: Double?) {
        change { s in
            if let seconds { s.pausedUntil = Date().addingTimeInterval(seconds); s.paused = false } else { s.paused = true }
        }
    }

    public func resume() { change { s in s.paused = false; s.pausedUntil = nil } }

    public func snapshot() -> Snapshot { q.sync { makeSnapshot() } }

    /// Ничего не сжимает и не обходит прямо сейчас.
    public var isIdle: Bool { q.sync { scanning == nil && scans.isEmpty && inFlight.isEmpty } && work.operationCount == 0 }

    // MARK: Наблюдение

    private func restartWatcher() {
        saveEventIds()
        watcher?.stop(); watcher = nil
        let folders = settings.folders.filter { $0.enabled && Sys.lstat($0.path) != nil }
        guard !folders.isEmpty else { return }
        let ids = folders.compactMap { states[$0.id]?.lastEventId }.filter { $0 > 0 }
        let since = ids.min() ?? Watcher.currentEventId()
        for f in folders where (states[f.id]?.lastEventId ?? 0) == 0 { states[f.id, default: FolderState()].lastEventId = since }
        watcher = Watcher(paths: folders.map(\.path), since: since, queue: q) { [weak self] in self?.handle(events: $0) }
        watcher?.start()
    }

    /// Номер события системы, взятый на прошлом такте: всё, что было до него, уже доставлено (задержка 3 с, такт 10 с).
    /// Сохраняем не меньше него — иначе при перезапуске система перешлёт и события от сжатия самим Retamp
    /// (фильтр «свои события» работает только для новых событий, не для пересылаемых).
    private var deliveredMark: UInt64 = 0

    private func saveEventIds() {
        guard let w = watcher else { return }
        let last = w.lastEventId == UInt64(kFSEventStreamEventIdSinceNow) ? 0 : w.lastEventId
        let upTo = max(last, deliveredMark)
        deliveredMark = Watcher.currentEventId()
        guard upTo > 0 else { return }
        for f in settings.folders where f.enabled {
            if var s = states[f.id], s.lastEventId < upTo {
                s.lastEventId = upTo
                states[f.id] = s
                db.saveFolderState(f.id, s)
            }
        }
    }

    private func handle(events: [Watcher.Event]) {
        let now = Date().timeIntervalSince1970
        db.transaction {
            for e in events where !e.historyDone {
                guard let f = settings.folder(for: e.path), f.enabled else { continue }
                if e.mustRescan || e.rootChanged {
                    if !scans.contains(where: { $0.0 == f.id }) && scanning?.0 != f.id { schedule(f.id, .compress) }
                    continue
                }
                if e.isFile || e.isDir { db.addPending(e.path, due: now + f.settle) }
            }
        }
        emit()
    }

    // MARK: Таймер

    private func tick() {
        let now = Date().timeIntervalSince1970
        if now - lastGameCheck > 30 {
            lastGameCheck = now
            gameRunning = settings.pauseDuringGames && Sys.windowsGameRunning()
        }
        let reason = currentPauseReason()
        if reason != pausedReason {
            pausedReason = reason
            pausedFlag.set(reason != nil)
            work.isSuspended = reason != nil
            log.write(reason.map { "пауза: \($0)" } ?? "работа продолжается")
        }
        saveEventIds()
        if reason == nil {
            for f in settings.folders where f.enabled {
                // Первый обход — всегда, дальше — по расписанию папки.
                let last = states[f.id]?.lastFullScan?.timeIntervalSince1970
                let due = last == nil || (f.rescan > 0 && now - last! > f.rescan)
                if due, scanning?.0 != f.id, !scans.contains(where: { $0.0 == f.id }) { schedule(f.id, .compress) }
            }
            // Обход прошёл по другим правилам, и последние 10 с их не меняли — пройти заново.
            for f in settings.folders where f.enabled {
                guard let st = states[f.id], st.lastFullScan != nil, st.rules != settings.rules(for: f) else { continue }
                if let t = rulesChanged[f.id], now - t <= 10 { continue }
                rulesChanged[f.id] = nil
                guard scanning?.0 != f.id, !scans.contains(where: { $0.0 == f.id }) else { continue }
                log.write("правила изменены, новый обход: \(f.path)")
                schedule(f.id, .compress)
            }
            // Новая папка без оценки (например, добавлена в настройки вручную) — оценить один раз.
            for f in settings.folders where !f.enabled && !estimated.contains(f.id) {
                estimated.insert(f.id)
                let st = states[f.id]
                if st?.estimate == nil, st?.lastFullScan == nil, scanning?.0 != f.id, !scans.contains(where: { $0.0 == f.id }) {
                    schedule(f.id, .estimate)
                }
            }
            startNextScan()
            processDue(now)
        }
        let idle = work.operationCount == 0 && scanning == nil && inFlight.isEmpty
        if idle && !wasIdle {
            // Работа кончилась: вернуть системе буферы, кэш базы и свободные страницы malloc.
            BufferPool.shared.drain()
            db.releaseMemory()
            malloc_zone_pressure_relief(nil, 0)
        }
        wasIdle = idle
        emit()
    }

    private func currentPauseReason() -> String? {
        if settings.paused { return "вручную" }
        if let u = settings.pausedUntil {
            if u > Date() {
                let df = DateFormatter(); df.dateFormat = "HH:mm"
                return "до \(df.string(from: u))"
            }
            settings.pausedUntil = nil
            settings.save(paths)
        }
        if settings.pauseOnBattery, Self.onBattery() { return "от батареи" }
        if gameRunning { return "идёт игра" }
        return nil
    }

    public static func onBattery() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() else { return false }
        return (type as String) == "Battery Power"
    }

    // MARK: Изменённые файлы

    private func options(for f: FolderConfig) -> Compressor.Options {
        var o = Compressor.Options()
        o.algorithm = f.algorithm
        o.maxFileSize = settings.allowsBigFiles(f) ? nil : Settings.bigFileLimit
        return o
    }

    private func processDue(_ now: Double) {
        // Большая пачка (пересборка проекта меняет тысячи файлов) подаётся быстрее: до 1000 за такт,
        // а когда очередь работы пустеет, следующая порция берётся сразу, не дожидаясь такта.
        guard work.operationCount < 256 else { return }
        let due = db.duePending(now: now, limit: 1000)
        if due.isEmpty, inFlight.isEmpty { batchDone = 0; batchTotal = 0 }
        for path in due where !inFlight.contains(path) {
            guard let f = settings.folder(for: path), f.enabled else { db.removePending(path); continue }
            guard let st = Sys.lstat(path) else { db.removePending(path); db.removeClone(path); continue }
            let rel = String(path.dropFirst(f.path.count + 1))
            if settings.excludes(for: f).excludes(relativePath: rel, isDir: Sys.isDir(st)) { db.removePending(path); continue }
            if Sys.isDir(st) {
                db.removePending(path)
                queueSubtree(path, f)
                continue
            }
            guard Sys.isRegular(st), !Sys.isCompressed(st), st.st_size > 0 else { db.removePending(path); continue }
            let mtime = Sys.seconds(st.st_mtimespec)
            if now - mtime < f.settle { db.addPending(path, due: mtime + f.settle); continue }
            let cd = db.cooldown(path)
            if cd > now { db.addPending(path, due: cd); continue }
            if db.skipReason(FileID(st), size: Int64(st.st_size), mtime: Int64(st.st_mtimespec.tv_sec)) != nil { db.removePending(path); continue }
            db.removePending(path)
            if let ci = Sys.cloneInfo(path), ci.refcnt > 1 {
                db.addClone(path, folder: f.path, id: ci.id, refcnt: ci.refcnt)
                tryFamily(containing: path)
                continue
            }
            inFlight.insert(path)
            batchTotal += 1
            let o = options(for: f)
            work.addOperation { [weak self] in
                guard let self else { return }
                let r = self.busyFiles.with([FileID(st)]) { self.compressor.compress(path, o) } ?? .skip(.changed, st)
                self.q.async {
                    self.finished(path, f, r, st, fromScan: false)
                    if self.inFlight.isEmpty, self.pausedReason == nil { self.processDue(Date().timeIntervalSince1970) }
                }
            }
        }
    }

    private func tryFamily(containing path: String) {
        let fams = db.cloneFamilies().complete.filter { $0.contains(path) }
        for fam in fams {
            let folders = fam.compactMap { settings.folder(for: $0) }
            guard folders.count == fam.count, folders.allSatisfy(\.enabled), let f = settings.folder(for: fam[0]) else { continue }
            guard fam.allSatisfy({ !inFlight.contains($0) }) else { continue }
            fam.forEach { inFlight.insert($0) }
            batchTotal += fam.count
            let o = options(for: f)
            let ids = fam.compactMap { Sys.lstat($0).map(FileID.init) }
            work.addOperation { [weak self] in
                guard let self else { return }
                let res = self.busyFiles.with(ids) { self.compressor.compressFamily(fam, o) } ?? [:]
                self.q.async {
                    for (p, r) in res { self.finished(p, self.settings.folder(for: p) ?? f, r, Sys.lstat(p) ?? stat(), fromScan: false) }
                }
            }
        }
    }

    private func queueSubtree(_ dir: String, _ f: FolderConfig) {
        let ex = settings.excludes(for: f)
        let now = Date().timeIntervalSince1970
        scanQ.async { [weak self] in
            guard let self else { return }
            Walker.walk(dir, excludes: ex) { p, st, excluded in
                if !excluded, !Sys.isCompressed(st), st.st_size > 0 {
                    self.db.addPending(p, due: max(now, Sys.seconds(st.st_mtimespec) + f.settle))
                }
                return true
            }
        }
    }

    /// Итог одного файла (на q).
    private func finished(_ path: String, _ f: FolderConfig, _ r: Outcome, _ st: stat, fromScan: Bool) {
        inFlight.remove(path)
        if !fromScan { batchDone += 1 }
        let now = Date().timeIntervalSince1970
        switch r.kind {
        case .compressed:
            let first = db.noteCompressed(path, now: now, settle: f.settle)
            if !fromScan, first.firstTime, var s = states[f.id] {
                // Новый файл: его экономии ещё нет в итогах последнего обхода.
                s.stats.compressedFiles += 1
                s.stats.compressedLogical += Sys.round4k(r.logical)
                s.stats.compressedPhysical += r.after
                s.stats.physical -= r.saved
                states[f.id] = s
            }
            if !fromScan { log.write("сжат снова: \(path) \(fmtBytes(r.before)) → \(fmtBytes(r.after))") }
        case .wouldCompress:
            break
        case .skipped(let reason):
            if reason.isLasting, Sys.isRegular(st) {
                db.rememberSkip(FileID(st), size: Int64(st.st_size), mtime: Int64(st.st_mtimespec.tv_sec), reason)
            } else if reason == .open {
                db.addPending(path, due: now + max(10, f.settle))
            } else if reason == .changed {
                db.addPending(path, due: now + f.settle)
            }
            if reason == .error { log.write("ошибка: \(path): \(r.detail ?? "")") }
        }
        emit()
    }

    // MARK: Полный обход

    private func schedule(_ id: UUID, _ kind: ScanKind) {
        if let s = scanning, s.0 == id, s.1 == kind { return }
        scans.removeAll { $0.0 == id }
        scans.append((id, kind))
        startNextScan()
    }

    private func startNextScan() {
        // На паузе обход не начинается — подождёт в очереди.
        guard scanning == nil, !scans.isEmpty, pausedReason == nil else { return }
        let (id, kind) = scans.removeFirst()
        guard let f = settings.folders.first(where: { $0.id == id }) else { startNextScan(); return }
        scanning = (id, kind)
        scanSeen = 0
        cancelScan = false
        log.write("\(kind == .estimate ? "оценка" : kind == .compress ? "обход" : "распаковка"): \(f.path)")
        let enabledFolders = settings.folders.filter(\.enabled)
        // Правила и исключения берём здесь, на своей очереди: обход идёт на другой.
        var o = options(for: f)
        o.dryRun = kind == .estimate
        let ex = settings.excludes(for: f)
        let rules = settings.rules(for: f)
        scanQ.async { [weak self] in self?.runScan(f, kind, enabledFolders, o, ex, rules) }
    }

    private func runScan(_ f: FolderConfig, _ kind: ScanKind, _ enabled: [FolderConfig], _ o: Compressor.Options, _ ex: Excludes, _ rules: String) {
        let t0 = Date()
        let now = t0.timeIntervalSince1970
        let lock = NSLock()
        var stats = FolderStats()
        var est = Estimate()
        let group = DispatchGroup()
        if kind != .decompress { db.clearClones(folder: f.path) }

        func account(_ r: Outcome, _ path: String) {
            lock.lock(); defer { lock.unlock() }
            switch r.kind {
            case .compressed:
                if kind == .decompress { stats.physical += r.after - r.before; return }
                stats.compressedFiles += 1
                stats.compressedLogical += Sys.round4k(r.logical)
                stats.compressedPhysical += r.after
                stats.physical -= r.saved
            case .wouldCompress:
                est.willCompress += 1
                est.expected -= r.saved
            case .skipped(let reason):
                stats.addSkip(reason, path)
                est.skipped[reason.rawValue, default: 0] += 1
            }
        }
        func enqueue(_ block: @escaping () -> Void) {
            // Не больше 64 задач в очереди и ничего, пока пауза.
            while (work.operationCount > 64 || pausedFlag.value) && !q.sync(execute: { cancelScan }) { usleep(100_000) }
            group.enter()
            work.addOperation { block(); group.leave() }
        }

        var seen = 0
        var linked = Set<FileID>()
        var linkedSeen = Set<FileID>()
        do {
            Walker.walk(f.path, excludes: ex) { path, st, excluded in
                seen += 1
                if seen % 2000 == 0 {
                    if q.sync(execute: { cancelScan }) { return false }
                    let n = seen
                    q.async { self.scanSeen = n; self.emit() }
                }
                let size = Int64(st.st_size)
                if st.st_nlink > 1 {
                    lock.lock(); let counted = linkedSeen.contains(FileID(st)); linkedSeen.insert(FileID(st)); lock.unlock()
                    if counted { return true }
                }
                let shared = Sys.isCompressed(st) || size > 0 ? max(1, Int64(Sys.cloneInfo(path)?.refcnt ?? 1)) : 1
                lock.lock()
                stats.files += 1
                stats.logical += size
                stats.physical += Sys.physical(st) / shared
                est.files += 1
                est.logical += size
                est.physical += Sys.physical(st) / shared
                est.expected += Sys.physical(st) / shared
                lock.unlock()
                if kind == .decompress {
                    if Sys.isCompressed(st) { enqueue { account(self.busyFiles.with([FileID(st)]) { self.compressor.decompress(path) } ?? .skip(.changed, st), path) } }
                    return true
                }
                if Sys.isCompressed(st) {
                    lock.lock()
                    stats.compressedFiles += 1
                    stats.compressedLogical += Sys.round4k(size) / shared
                    stats.compressedPhysical += Sys.physical(st) / shared
                    lock.unlock()
                    return true
                }
                if size == 0 { return true }
                if excluded {
                    // Исключённые несжатые файлы только считаем.
                    lock.lock(); stats.addSkip(.excluded, path); est.skipped[SkipReason.excluded.rawValue, default: 0] += 1; lock.unlock()
                    return true
                }
                let id = FileID(st)
                if let r = db.skipReason(id, size: size, mtime: Int64(st.st_mtimespec.tv_sec)) {
                    lock.lock(); stats.addSkip(r, path); est.skipped[r.rawValue, default: 0] += 1; lock.unlock()
                    return true
                }
                if kind == .compress {
                    let mtime = Sys.seconds(st.st_mtimespec)
                    if now - mtime < f.settle {
                        db.addPending(path, due: mtime + f.settle, keepEarlier: true)
                        lock.lock(); stats.addSkip(.recent, path); lock.unlock()
                        return true
                    }
                    if db.cooldown(path) > now { lock.lock(); stats.addSkip(.cooldown, path); lock.unlock(); return true }
                }
                if shared > 1, let ci = Sys.cloneInfo(path) {
                    db.addClone(path, folder: f.path, id: ci.id, refcnt: ci.refcnt)
                    return true
                }
                if st.st_nlink > 1 {
                    // Вторая жёсткая ссылка на тот же файл — уже в работе или сделана.
                    lock.lock(); let again = !linked.insert(id).inserted; lock.unlock()
                    if again { return true }
                }
                enqueue {
                    let r = self.busyFiles.with([id]) { self.compressor.compress(path, o) } ?? .skip(.changed, st)
                    account(r, path)
                    if kind == .compress || r.reason?.isLasting == true { self.q.async { self.finished(path, f, r, st, fromScan: true) } }
                }
                return true
            }
        }
        group.wait()

        // Семьи клонов: целиком внутри папок под наблюдением — сжимаются вместе, иначе пропускаются.
        if kind != .decompress, !q.sync(execute: { cancelScan }) {
            let fams = db.cloneFamilies()
            for fam in fams.complete where fam.contains(where: { f.contains($0) }) {
                let inside = fam.allSatisfy { p in f.contains(p) || enabled.contains { $0.contains(p) } }
                if !inside {
                    lock.lock()
                    for p in fam where f.contains(p) { stats.addSkip(.cloneOutside, p); est.cloneOutsideFiles += 1 }
                    lock.unlock()
                    continue
                }
                let ids = fam.compactMap { Sys.lstat($0).map(FileID.init) }
                enqueue {
                    let res = self.busyFiles.with(ids) { self.compressor.compressFamily(fam, o) } ?? [:]
                    for (p, r) in res where f.contains(p) {
                        account(r, p)
                        if kind == .compress, let st = Sys.lstat(p) { self.q.async { self.finished(p, f, r, st, fromScan: true) } }
                    }
                }
            }
            for fam in fams.incomplete where fam.contains(where: { f.contains($0) }) {
                lock.lock()
                for p in fam where f.contains(p) {
                    stats.addSkip(.cloneOutside, p)
                    est.cloneOutsideFiles += 1
                    est.cloneOutsideBytes += Int64(Sys.lstat(p)?.st_size ?? 0)
                }
                lock.unlock()
            }
            group.wait()
        }

        let cancelled = q.sync { cancelScan }
        q.async { [self] in
            if !cancelled, var s = states[f.id] {
                switch kind {
                case .estimate:
                    est.date = Date()
                    s.estimate = est
                    log.write("оценка \(f.path): \(est.files) файлов, \(fmtBytes(est.physical)) → \(fmtBytes(est.expected))")
                case .compress:
                    s.stats = stats
                    s.lastFullScan = t0
                    s.rules = rules
                    log.write("обход \(f.path): сжато файлов \(stats.compressedFiles), сэкономлено \(fmtBytes(stats.saved)), \(Int(Date().timeIntervalSince(t0))) с")
                case .decompress:
                    s.stats = FolderStats()
                    s.lastFullScan = nil
                    log.write("распакована папка \(f.path)")
                }
                states[f.id] = s
                db.saveFolderState(f.id, s)
            }
            scanning = nil
            startNextScan()
            emit()
        }
    }

    // MARK: Снимок для интерфейса

    private func makeSnapshot() -> Snapshot {
        var s = Snapshot()
        s.settings = settings
        s.folders = settings.folders.map { f in
            Snapshot.Folder(config: f, state: states[f.id] ?? FolderState(), busy: scanning?.0 == f.id ? scanning?.1 : nil,
                            waiting: scans.contains { $0.0 == f.id && $0.1 == .compress })
        }
        s.pending = db.pendingCount()
        if let p = pausedReason {
            s.state = .paused(p)
        } else if let (id, kind) = scanning, let f = settings.folders.first(where: { $0.id == id }) {
            s.state = .working
            let verb = kind == .estimate ? "Оценка" : kind == .compress ? "Обход" : "Распаковка"
            s.activity = "\(verb) · \(f.name)"
            s.done = scanSeen
        } else if !inFlight.isEmpty || batchDone < batchTotal {
            s.state = .working
            let names = Set(inFlight.compactMap { settings.folder(for: $0)?.name })
            s.activity = "Сжимает снова · \(names.sorted().first ?? "")"
            s.done = batchDone
            s.total = batchTotal
        }
        let next = settings.folders.filter { $0.enabled && $0.rescan > 0 }.map { f -> (String, Date) in
            let last = states[f.id]?.lastFullScan ?? Date()
            return (f.name, last.addingTimeInterval(f.rescan))
        }.min { $0.1 < $1.1 }
        s.nextScan = next.map { (name: $0.0, date: $0.1) }
        return s
    }

    private func emit() {
        guard onChange != nil, !snapshotQueued else { return }
        snapshotQueued = true
        q.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.snapshotQueued = false
            let s = self.makeSnapshot()
            DispatchQueue.main.async { self.onChange?(s) }
        }
    }
}

final class BusySet: @unchecked Sendable {
    private let lock = NSLock()
    private var ids = Set<FileID>()

    /// Выполняет `body`, если ни один из файлов не занят другой задачей; иначе nil.
    func with<T>(_ files: [FileID], _ body: () -> T) -> T? {
        lock.lock()
        if files.contains(where: { ids.contains($0) }) { lock.unlock(); return nil }
        files.forEach { ids.insert($0) }
        lock.unlock()
        defer { lock.lock(); files.forEach { ids.remove($0) }; lock.unlock() }
        return body()
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
    func set(_ x: Bool) { lock.lock(); v = x; lock.unlock() }
}

public func fmtBytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}
