import Foundation

/// Язык программы. По умолчанию английский, даже если система на другом языке; выбор хранится в настройках.
public enum Language: String, Codable, CaseIterable, Sendable {
    case en, ru

    /// Название на самом языке — так его узнает тот, кому он нужен.
    public var title: String { self == .en ? "English" : "Русский" }
    public var locale: Locale { Locale(identifier: self == .en ? "en_US" : "ru_RU") }
}

public enum L10n {
    /// Действующий язык. Меняется из главного потока при запуске и в настройках.
    nonisolated(unsafe) public static var language: Language = .en
}

/// Текст на обоих языках сразу: они стоят рядом, и забыть один из них не даст компилятор.
public func tr(_ en: @autoclosure () -> String, _ ru: @autoclosure () -> String) -> String {
    L10n.language == .en ? en() : ru()
}

public enum Bytes {
    /// «40.83 GB» или «40,83 ГБ»; пробел неразрывный на обоих языках.
    public static func text(_ n: Int64) -> String {
        n.formatted(.byteCount(style: .file, spellsOutZero: false).locale(L10n.language.locale))
            .replacingOccurrences(of: " ", with: "\u{a0}").replacingOccurrences(of: "kB", with: "KB")
    }

    private static let units = [("bytes", "Б"), ("bytes", "байт"), ("byte", "байт"), ("B", "Б"), ("KB", "КБ"), ("kB", "КБ"), ("MB", "МБ"), ("GB", "ГБ"), ("TB", "ТБ")]

    /// Размер из старой записи журнала — на действующем языке.
    static func localized(_ s: String) -> String {
        let parts = s.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 2, let u = units.first(where: { $0.0 == parts[1] || $0.1 == parts[1] }) else { return s }
        let number = tr(parts[0].replacingOccurrences(of: ",", with: "."), parts[0].replacingOccurrences(of: ".", with: ","))
        return "\(number)\u{a0}\(tr(u.0, u.1))"
    }
}

/// Почему служба стоит.
public enum PauseReason: Equatable, Sendable {
    case manual, until(String), battery, game

    public var text: String { let p = Self.pair(self); return tr(p.0, p.1) }

    private static func pair(_ r: PauseReason) -> (String, String) {
        switch r {
        case .manual: ("by hand", "вручную")
        case .until(let time): ("until \(time)", "до \(time)")
        case .battery: ("on battery power", "от батареи")
        case .game: ("a game is running", "идёт игра")
        }
    }

    /// Причина из записи журнала — на действующем языке.
    static func localized(_ s: String) -> String {
        for r in [PauseReason.manual, .battery, .game] where pair(r).0 == s || pair(r).1 == s { return r.text }
        for prefix in ["until ", "до "] where s.hasPrefix(prefix) { return PauseReason.until(String(s.dropFirst(prefix.count))).text }
        return s
    }
}

/// Записи журнала. В файл они пишутся на языке, который выбран в этот момент, а в окне показываются на действующем:
/// запись узнаётся по шаблону любого языка. `{0}` — любое значение, `{0s}` — размер.
public enum LogText: CaseIterable, Sendable {
    case started, stopped, recovered, folderAdded, folderEnabled, folderRemoved, skipsForgotten, paused, resumed, rulesChanged
    case recompressed, failed, estimateStarted, scanStarted, decompressStarted, estimateDone, scanDone, decompressDone
    case leanRelaunch, relaunchFailed, restoreGone, restoreReplaced, restoreFailed, restoreNoAccess, restored   // порядок важен: сначала более точный шаблон

    var pair: (en: String, ru: String) {
        switch self {
        case .started: ("Retamp started, folders: {0}, watched: {1}", "Retamp запущен, папок: {0}, под наблюдением: {1}")
        case .stopped: ("Retamp stopped", "Retamp остановлен")
        case .recovered: ("files finished after a crash: {0}", "после сбоя доделано файлов: {0}")
        case .folderAdded: ("folder added: {0}", "добавлена папка {0}")
        case .folderEnabled: ("compressing and watching: {0}", "сжатие и наблюдение: {0}")
        case .folderRemoved: ("folder removed from Retamp: {0}", "папка убрана из Retamp: {0}")
        case .skipsForgotten: ("remembered skips cleared", "запомненные пропуски сброшены")
        case .paused: ("paused: {0}", "пауза: {0}")
        case .resumed: ("back to work", "работа продолжается")
        case .rulesChanged: ("rules changed, checking again: {0}", "правила изменены, новый обход: {0}")
        case .recompressed: ("compressed again: {0} {1s} → {2s}", "сжат снова: {0} {1s} → {2s}")
        case .failed: ("error: {0}: {1}", "ошибка: {0}: {1}")
        case .estimateStarted: ("estimate: {0}", "оценка: {0}")
        case .scanStarted: ("full check: {0}", "обход: {0}")
        case .decompressStarted: ("decompression: {0}", "распаковка: {0}")
        case .estimateDone: ("estimate of {0}: {1} files, {2s} → {3s}", "оценка {0}: {1} файлов, {2s} → {3s}")
        case .scanDone: ("full check of {0}: {1} files compressed, {2s} saved, {3} s", "обход {0}: сжато файлов {1}, сэкономлено {2s}, {3} с")
        case .decompressDone: ("folder decompressed: {0}", "распакована папка {0}")
        case .leanRelaunch: ("relaunching without a window to free memory", "перезапуск без окна, чтобы освободить память")
        case .relaunchFailed: ("could not relaunch: {0}", "перезапуск не удался: {0}")
        case .restoreGone: ("recovery: {0} is gone, its copy is kept in {1}", "восстановление: {0} пропал, копия сохранена в {1}")
        case .restoreReplaced: ("recovery: {0} was replaced by another file, the copy is deleted", "восстановление: {0} заменён другим файлом, копия удалена")
        case .restoreNoAccess: ("recovery of {0}: {1}, the copy is kept: {2}", "восстановление {0}: {1}, копия оставлена: {2}")
        case .restoreFailed: ("recovery of {0} failed, the copy is kept: {1}", "восстановление {0} не удалось, копия оставлена: {1}")
        case .restored: ("restored from the copy: {0}", "восстановлен из копии: {0}")
        }
    }

    public func callAsFunction(_ args: CustomStringConvertible...) -> String { text(args.map(\.description)) }

    func text(_ args: [String]) -> String {
        var s = tr(pair.en, pair.ru)
        for (i, a) in args.enumerated() { for m in ["{\(i)}", "{\(i)s}"] { s = s.replacingOccurrences(of: m, with: a) } }
        return s
    }

    /// Запись на любом языке → что это и с какими значениями (размеры и причина паузы — уже на действующем языке).
    public static func parse(_ line: String) -> (kind: LogText, args: [String])? {
        // До 0.1.7 включительно программа называлась Tamp.
        let l = line.hasPrefix("Tamp ") ? "Ret" + line.dropFirst() : line
        let all = NSRange(l.startIndex..., in: l)
        for p in patterns {
            guard let m = p.regex.firstMatch(in: l, range: all) else { continue }
            var args = [String](repeating: "", count: p.slots.count)
            for (k, slot) in p.slots.enumerated() {
                guard let r = Range(m.range(at: k + 1), in: l) else { continue }
                let v = String(l[r])
                args[slot.index] = slot.size ? Bytes.localized(v) : p.kind == .paused ? PauseReason.localized(v) : v
            }
            return (p.kind, args)
        }
        return nil
    }

    /// Та же запись на действующем языке; незнакомая — как есть.
    public static func localized(_ line: String) -> String { parse(line).map { $0.kind.text($0.args) } ?? line }

    private struct Pattern { let kind: LogText; let regex: NSRegularExpression; let slots: [(index: Int, size: Bool)] }

    nonisolated(unsafe) private static let patterns: [Pattern] = allCases.flatMap { kind in
        [kind.pair.en, kind.pair.ru].map { template in
            var slots: [(index: Int, size: Bool)] = [], re = "^", rest = template[...]
            while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
                re += NSRegularExpression.escapedPattern(for: String(rest[..<open]))
                let slot = rest[rest.index(after: open)..<close], size = slot.hasSuffix("s")
                slots.append((Int(slot.prefix { $0.isNumber })!, size))
                re += size ? #"([^\s]+[\s\u00a0\u202f][^\s,]+)"# : slots.count == 1 && template.contains("s}") ? "(.+)" : "(.+?)"
                rest = rest[rest.index(after: close)...]
            }
            re += NSRegularExpression.escapedPattern(for: String(rest)) + "$"
            return Pattern(kind: kind, regex: try! NSRegularExpression(pattern: re), slots: slots)
        }
    }
}
