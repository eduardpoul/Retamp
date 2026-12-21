import Foundation

/// Где Retamp держит свои файлы. RETAMP_HOME (или --home) переносит всё в другую папку — так проверки не трогают настоящие.
public struct AppPaths: Sendable {
    public let home: URL
    public var config: URL { home.appendingPathComponent("config.json") }
    public var database: URL { home.appendingPathComponent("state.sqlite") }
    public var log: URL { home.appendingPathComponent("retamp.log") }

    /// Папка в ~/Library/Application Support.
    public static func support(_ name: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
    }

    public init(home: URL? = nil) {
        if let home {
            self.home = home
        } else if let env = ProcessInfo.processInfo.environment["RETAMP_HOME"], !env.isEmpty {
            self.home = URL(fileURLWithPath: env)
        } else {
            self.home = Self.support("Retamp")
        }
        try? FileManager.default.createDirectory(at: self.home, withIntermediateDirectories: true)
    }
}

/// Переезд с Tamp: так программа называлась до версии 0.1.7 включительно.
public enum OldTamp {
    public enum Move: Equatable { case notNeeded, moved, busy, failed(String) }

    /// Папка старых файлов целиком становится папкой Retamp: настройки, база, журнал, незаконченные записи.
    /// Пока старый Tamp работает, её не трогаем — он пишет в те же файлы.
    public static func adopt(from old: URL, to new: URL, oldIsRunning: () -> Bool) -> Move {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: new.path), fm.fileExists(atPath: old.path) else { return .notNeeded }
        if oldIsRunning() { return .busy }
        guard rename(old.path, new.path) == 0 else { return .failed(Sys.lastError) }
        for ext in ["", ".1"] { rename(new.path + "/tamp.log" + ext, new.path + "/retamp.log" + ext) }
        return .moved
    }
}

/// Сжимать ли файлы больше 5 ГБ: как в общих настройках или своё решение у папки.
public enum BigFilesRule: String, Codable, CaseIterable, Sendable { case global, yes, no }

/// Что не сжимать. Три списка: расширения (без точки), имена файлов (можно маски `*`, `?`),
/// папки — имя на любом уровне (`bin`) или путь внутри папки (`Games/cache`). Папка исключает всё, что в ней.
public struct ExcludeSet: Codable, Hashable, Sendable {
    public var extensions: [String]
    public var names: [String]
    public var folders: [String]

    public init(extensions: [String] = [], names: [String] = [], folders: [String] = []) {
        self.extensions = extensions; self.names = names; self.folders = folders
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        extensions = try c.decodeIfPresent([String].self, forKey: .extensions) ?? []
        names = try c.decodeIfPresent([String].self, forKey: .names) ?? []
        folders = try c.decodeIfPresent([String].self, forKey: .folders) ?? []
    }

    public var isEmpty: Bool { extensions.isEmpty && names.isEmpty && folders.isEmpty }
    public var count: Int { extensions.count + names.count + folders.count }

    /// Общие исключения по умолчанию: базы SQLite и их журналы, служебные файлы, папки сборки.
    public static let globalDefaults = ExcludeSet(
        extensions: ["sqlite", "sqlite-wal", "sqlite-shm", "db", "lock"],
        names: [".DS_Store", "*-wal", "*-shm"],
        folders: ["bin", "obj", "build", ".build", "DerivedData"])

    /// Список масок версий до 0.1.3 (он же был списком по умолчанию у каждой папки).
    static let oldDefaultMasks = [".DS_Store", "*.sqlite", "*.sqlite-wal", "*.sqlite-shm", "*-wal", "*-shm", "*.db", "*.lock"]

    /// Маски старых версий → три списка. Старый список по умолчанию теперь общий, поэтому у папки он пуст.
    static func fromMasks(_ masks: [String]) -> ExcludeSet {
        if masks == oldDefaultMasks { return ExcludeSet() }
        var s = ExcludeSet()
        for m in masks {
            if m.contains("/") {
                if let f = normalizeFolder(m) { s.folders.append(f) }
            } else if m.hasPrefix("*."), !m.dropFirst(2).contains(where: { "*?[".contains($0) }) {
                if let e = normalizeExtension(m) { s.extensions.append(e) }
            } else if let n = normalizeName(m) {
                // Раньше маска без «/» относилась и к файлам, и к папкам.
                s.names.append(n)
                s.folders.append(n)
            }
        }
        return s
    }

    public static func normalizeExtension(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while t.hasPrefix("*") || t.hasPrefix(".") { t.removeFirst() }
        return t.isEmpty || t.contains("/") ? nil : t
    }

    public static func normalizeName(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty || t.contains("/") ? nil : t
    }

    /// `bin` — имя на любом уровне, `Games/cache` — путь внутри папки, `/cache` — только на верхнем уровне.
    public static func normalizeFolder(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasPrefix("./") { t.removeFirst(2) }
        let anchored = t.hasPrefix("/")
        while t.hasPrefix("/") { t.removeFirst() }
        if t.hasSuffix("/*") { t.removeLast(2) }
        while t.hasSuffix("/") { t.removeLast() }
        guard !t.isEmpty else { return nil }
        return anchored && !t.contains("/") ? "/" + t : t
    }
}

public struct FolderConfig: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var path: String
    /// Следить и сжимать. Новая папка сначала выключена: её только оценивают.
    public var enabled = false
    /// Через сколько секунд покоя после изменения сжимать файл снова.
    public var settle: Double = 600
    /// Полный обход раз в столько секунд; 0 — только вручную.
    public var rescan: Double = 7 * 86400
    public var algorithm: Algorithm = .lzbitmap
    /// Файлы больше 5 ГБ: как в общих настройках, сжимать или нет.
    public var bigFiles: BigFilesRule = .global
    /// Свои исключения папки (вдобавок к общим).
    public var excludes = ExcludeSet()
    /// Применять ли здесь общие исключения.
    public var useGlobalExcludes = true

    private enum LegacyKeys: String, CodingKey { case largeFiles }

    /// Поля, которых нет в старом файле настроек, получают значения по умолчанию — настройки не теряются.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        settle = try c.decodeIfPresent(Double.self, forKey: .settle) ?? 600
        rescan = try c.decodeIfPresent(Double.self, forKey: .rescan) ?? 7 * 86400
        // Без ключа — настройки тех версий, где по умолчанию был LZFSE: такая папка на нём и остаётся.
        algorithm = try c.decodeIfPresent(Algorithm.self, forKey: .algorithm) ?? .lzfse
        useGlobalExcludes = try c.decodeIfPresent(Bool.self, forKey: .useGlobalExcludes) ?? true
        if let masks = try? c.decode([String].self, forKey: .excludes) {
            excludes = ExcludeSet.fromMasks(masks)          // до 0.1.3 — список масок
        } else {
            excludes = try c.decodeIfPresent(ExcludeSet.self, forKey: .excludes) ?? ExcludeSet()
        }
        if let rule = try c.decodeIfPresent(BigFilesRule.self, forKey: .bigFiles) {
            bigFiles = rule
        } else {
            // До 0.1.3 было «Большие файлы» (больше 4 ГиБ): выключенное означает «не сжимать».
            let old = try d.container(keyedBy: LegacyKeys.self)
            bigFiles = try old.decodeIfPresent(Bool.self, forKey: .largeFiles) == false ? .no : .global
        }
    }

    public init(path: String) { self.path = (path as NSString).standardizingPath }

    public var name: String {
        let p = path as NSString
        let last = p.lastPathComponent
        if path.hasPrefix("/Volumes/") {
            let vol = path.split(separator: "/").dropFirst().first.map(String.init) ?? ""
            return last == vol ? vol : "\(vol) · \(last)"
        }
        let parent = (p.deletingLastPathComponent as NSString).lastPathComponent
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home + "/" + last { return "~/\(last)" }
        return parent.isEmpty ? last : "\(parent)/\(last)"
    }

    public func contains(_ p: String) -> Bool { p == path || p.hasPrefix(path.hasSuffix("/") ? path : path + "/") }
}

public struct Settings: Codable, Sendable {
    public var folders: [FolderConfig] = []
    public var pauseOnBattery = true
    public var pauseDuringGames = true
    /// Сколько файлов сжимать одновременно.
    public var parallel = 2
    public var paused = false
    public var pausedUntil: Date?
    public var showMenuBarIcon = true
    /// Общие исключения для всех папок.
    public var globalExcludes = ExcludeSet.globalDefaults
    /// Сжимать ли файлы больше 5 ГБ (папка может решить иначе).
    public var compressBigFiles = true
    /// Язык программы; в настройках до 0.1.9 его нет — значит, английский.
    public var language = Language.en

    public static let bigFileLimit: Int64 = 5_000_000_000

    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        folders = try c.decodeIfPresent([FolderConfig].self, forKey: .folders) ?? []
        pauseOnBattery = try c.decodeIfPresent(Bool.self, forKey: .pauseOnBattery) ?? true
        pauseDuringGames = try c.decodeIfPresent(Bool.self, forKey: .pauseDuringGames) ?? true
        parallel = try c.decodeIfPresent(Int.self, forKey: .parallel) ?? 2
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        showMenuBarIcon = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? true
        globalExcludes = try c.decodeIfPresent(ExcludeSet.self, forKey: .globalExcludes) ?? .globalDefaults
        compressBigFiles = try c.decodeIfPresent(Bool.self, forKey: .compressBigFiles) ?? true
        language = (try? c.decodeIfPresent(Language.self, forKey: .language)) ?? .en
    }

    /// Можно ли сжимать в этой папке файлы больше 5 ГБ.
    public func allowsBigFiles(_ f: FolderConfig) -> Bool {
        switch f.bigFiles {
        case .global: compressBigFiles
        case .yes: true
        case .no: false
        }
    }

    public func excludes(for f: FolderConfig) -> Excludes {
        Excludes((f.useGlobalExcludes ? [globalExcludes] : []) + [f.excludes])
    }

    /// Действующие правила папки одной строкой (алгоритма здесь нет: его смена не пересжимает сжатое). Не совпали с правилами последнего обхода — нужен новый:
    /// так подхватываются и правки в окне, и смена общих правил, и обновление Retamp.
    func rules(for f: FolderConfig) -> String {
        let sets = (f.useGlobalExcludes ? [globalExcludes] : []) + [f.excludes]
        let e = Set(sets.flatMap(\.extensions).map { $0.lowercased() }).sorted()
        let n = Set(sets.flatMap(\.names)).sorted()
        let d = Set(sets.flatMap(\.folders)).sorted()
        return "e:\(e.joined(separator: ","))|n:\(n.joined(separator: ","))|d:\(d.joined(separator: ","))|big:\(allowsBigFiles(f))"
    }

    public static func load(_ paths: AppPaths) -> Settings {
        guard let data = try? Data(contentsOf: paths.config),
              let s = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return s
    }

    public func save(_ paths: AppPaths) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(self) else { return }
        try? data.write(to: paths.config, options: .atomic)
    }

    public func folder(for path: String) -> FolderConfig? {
        folders.filter { $0.contains(path) }.max { $0.path.count < $1.path.count }
    }
}

/// Проверка исключений: собранные списки общих и своих исключений папки.
public struct Excludes: Sendable {
    private let extensions: Set<String>
    private let exactNames: Set<String>
    private let nameMasks: [String]
    private let exactFolders: Set<String>
    private let folderMasks: [String]
    private let folderPaths: [String]

    private static func hasWildcard(_ s: String) -> Bool { s.contains { "*?[".contains($0) } }

    public init(_ sets: [ExcludeSet]) {
        extensions = Set(sets.flatMap(\.extensions).compactMap(ExcludeSet.normalizeExtension))
        let names = sets.flatMap(\.names).compactMap(ExcludeSet.normalizeName)
        exactNames = Set(names.filter { !Self.hasWildcard($0) }.map { $0.lowercased() })
        nameMasks = names.filter(Self.hasWildcard)
        let folders = sets.flatMap(\.folders).compactMap(ExcludeSet.normalizeFolder)
        exactFolders = Set(folders.filter { !$0.contains("/") && !Self.hasWildcard($0) }.map { $0.lowercased() })
        folderMasks = folders.filter { !$0.contains("/") && Self.hasWildcard($0) }
        folderPaths = folders.filter { $0.contains("/") }.map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 }
    }

    /// Служебные файлы самого Retamp (клон-копии, временные) — всегда мимо.
    /// `.tamp-` — такие же файлы от прежнего имени программы, они могли остаться после сбоя.
    public static func isInternal(_ name: String) -> Bool { name.hasPrefix(".retamp-") || name.hasPrefix(".tamp-") }

    /// Папка (имя и путь внутри наблюдаемой папки) исключена вместе со всем содержимым.
    public func folder(name: String, relative: String) -> Bool {
        if exactFolders.contains(name.lowercased()) { return true }
        for m in folderMasks where fnmatch(m, name, FNM_CASEFOLD) == 0 { return true }
        for p in folderPaths where fnmatch(p, relative, FNM_CASEFOLD) == 0 || relative.lowercased() == p.lowercased() { return true }
        return false
    }

    public func file(name: String) -> Bool {
        if !extensions.isEmpty {
            let ext = (name as NSString).pathExtension.lowercased()
            if !ext.isEmpty, extensions.contains(ext) { return true }
        }
        if exactNames.contains(name.lowercased()) { return true }
        for m in nameMasks where fnmatch(m, name, FNM_CASEFOLD) == 0 { return true }
        return false
    }

    /// Полная проверка пути внутри папки (для событий FSEvents): каждый уровень папок и сам файл.
    public func excludes(relativePath rel: String, isDir: Bool) -> Bool {
        let parts = rel.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return false }
        var acc = ""
        for (i, p) in parts.enumerated() {
            if Self.isInternal(p) { return true }
            acc = acc.isEmpty ? p : acc + "/" + p
            let last = i == parts.count - 1
            if !last || isDir { if folder(name: p, relative: acc) { return true } }
            if last && !isDir { return file(name: p) }
        }
        return false
    }
}

/// Итог по папке: сколько всего, сколько сжато, сколько сэкономлено и почему пропущено.
public struct FolderStats: Codable, Sendable, Equatable {
    public var files: Int = 0
    public var logical: Int64 = 0
    public var physical: Int64 = 0
    public var compressedFiles: Int = 0
    public var compressedLogical: Int64 = 0      // размер сжатых файлов, округлённый до блоков 4 КБ
    public var compressedPhysical: Int64 = 0
    public var skipped: [String: Int] = [:]       // причина → число файлов
    public var skippedExamples: [String: [String]] = [:]

    public init() {}
    public var saved: Int64 { max(0, compressedLogical - compressedPhysical) }

    mutating func addSkip(_ r: SkipReason, _ path: String) {
        skipped[r.rawValue, default: 0] += 1
        if (skippedExamples[r.rawValue]?.count ?? 0) < 3 { skippedExamples[r.rawValue, default: []].append(path) }
    }
}

/// Оценка новой папки (ничего не записано).
public struct Estimate: Codable, Sendable, Equatable {
    public var files = 0
    public var logical: Int64 = 0
    public var physical: Int64 = 0
    public var expected: Int64 = 0                // сколько будет занято после сжатия
    public var willCompress = 0
    public var cloneOutsideFiles = 0
    public var cloneOutsideBytes: Int64 = 0
    public var skipped: [String: Int] = [:]
    public var date = Date()
    public var saving: Int64 { max(0, physical - expected) }
}

public struct FolderState: Codable, Sendable {
    public var lastFullScan: Date?
    public var lastEventId: UInt64 = 0
    public var stats = FolderStats()
    public var estimate: Estimate?
    /// Правила, по которым прошёл последний полный обход; nil — обход был до 0.1.4.
    public var rules: String?
    public init() {}
}
