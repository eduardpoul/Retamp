import AppKit
import SwiftUI
import RetampCore

/// Состояние окна. Живёт, только пока окно открыто: закрыли окно — модель и всё содержимое выгружены.
@MainActor
final class AppModel: ObservableObject {
    enum Page: Hashable { case overview, log, folder(UUID) }

    let service: Service
    @Published var snap: Snapshot
    @Published var page: Page? = .overview
    @Published var estimateFor: UUID?
    @Published var recent: [LogLine] = []
    private var lastRecent = Date.distantPast

    init(service: Service) {
        self.service = service
        snap = service.snapshot()
        refreshRecent(force: true)
    }

    func update(_ s: Snapshot) {
        snap = s
        settleChecks()
        refreshRecent()
    }

    func refreshRecent(force: Bool = false) {
        guard force || Date().timeIntervalSince(lastRecent) > 2 else { return }
        lastRecent = Date()
        // Пути папок в журнале показываем их именами.
        let names = snap.folders.map { ($0.config.path, $0.config.name) }.sorted { $0.0.count > $1.0.count }
        recent = service.log.tail(400).compactMap { raw in
            var line = raw
            for (path, name) in names { line = line.replacingOccurrences(of: path, with: name) }
            return LogLine(line)
        }.reversed()
    }

    var folders: [Snapshot.Folder] { snap.folders }

    func folder(_ id: UUID) -> Snapshot.Folder? { snap.folders.first { $0.id == id } }

    func colorIndex(_ id: UUID) -> Int { snap.folders.firstIndex { $0.id == id } ?? 0 }

    func color(_ id: UUID) -> Color { Palette.folder(colorIndex(id)) }

    var watchedCount: Int { snap.folders.filter(\.config.enabled).count }

    var statusLine: String {
        let n = watchedCount
        var parts = [n == 0 ? "Папок под наблюдением нет" : "Следит за \(n) \(Fmt.plural(n, "папкой", "папками", "папками"))"]
        switch snap.state {
        case .paused(let why): parts.append("пауза: \(why)")
        case .working: parts.append("работает")
        case .idle: parts.append(Service.onBattery() ? "от батареи" : "от сети")
        }
        return parts.joined(separator: " · ")
    }

    var isPaused: Bool { if case .paused = snap.state { return true }; return false }

    // MARK: Проверка по кнопке

    /// Что показывает кнопка «Проверить сейчас».
    enum CheckPhase {
        case idle, running, waiting, done

        var title: String {
            switch self {
            case .idle: "Проверить сейчас"
            case .running: "Проверяет…"
            case .waiting: "Ждёт конца паузы"
            case .done: "Проверено"
            }
        }

        var symbol: String {
            switch self {
            case .idle, .running: "arrow.clockwise"
            case .waiting: "clock"
            case .done: "checkmark"
            }
        }
    }

    private struct Press { let at = Date(); let before: Date?; var finishing = false }
    /// Нажатия, по которым обход ещё не закончился, и папки, проверенные только что.
    @Published private var pressed: [UUID: Press] = [:]
    @Published private var checked = Set<UUID>()

    private func watched(_ id: UUID?) -> [Snapshot.Folder] { snap.folders.filter { $0.config.enabled && (id == nil || $0.id == id) } }

    /// Полный обход папки (nil — всех). Кнопка отвечает сразу, не дожидаясь снимка от службы.
    func check(_ id: UUID? = nil) {
        for f in watched(id) where pressed[f.id] == nil {
            pressed[f.id] = Press(before: f.state.lastFullScan)
            checked.remove(f.id)
        }
        service.checkNow(id)
    }

    func checkPhase(_ id: UUID? = nil) -> CheckPhase {
        let fs = watched(id)
        if fs.contains(where: { pressed[$0.id] != nil || $0.busy == .compress || $0.waiting }) { return isPaused ? .waiting : .running }
        return fs.contains { checked.contains($0.id) } ? .done : .idle
    }

    /// Обход по нажатию закончился: показать «Проверено» на 3 с. Крутится не меньше 0,8 с, иначе на маленькой папке не заметить.
    private func settleChecks() {
        for (id, p) in pressed where !p.finishing {
            guard let f = folder(id), f.config.enabled else { pressed[id] = nil; continue }
            guard f.busy == nil, !f.waiting else { continue }
            let passed = Date().timeIntervalSince(p.at)
            guard let last = f.state.lastFullScan, last != p.before else {
                // Снимок мог быть сделан до нажатия; если обход так и не начался (его отменили) — просто убрать.
                if passed > 3 { pressed[id] = nil }
                continue
            }
            pressed[id]?.finishing = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, 0.8 - passed)))
                self?.pressed[id] = nil
                self?.checked.insert(id)
                try? await Task.sleep(for: .seconds(3))
                self?.checked.remove(id)
            }
        }
    }

    // MARK: Действия

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Оценить"
        panel.message = "Выберите папку: Retamp сначала оценит её, ничего не записывая."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard Sys.fsType(url.path) == "apfs" else {
            let a = NSAlert()
            a.messageText = "Папка не на APFS"
            a.informativeText = "Прозрачное сжатие работает только на томах APFS."
            a.runModal()
            return
        }
        let id = service.addFolder(url.path)
        page = .folder(id)
        estimateFor = id
    }

    func togglePause() { isPaused ? service.resume() : service.pause(for: nil) }

    func reveal(_ id: UUID) {
        guard let f = folder(id) else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: f.config.path)
    }

    func confirmDecompress(_ id: UUID) {
        guard let f = folder(id) else { return }
        let a = NSAlert()
        a.messageText = "Распаковать «\(f.config.name)»?"
        a.informativeText = "Все сжатые файлы папки будут записаны на диск без сжатия: займут на \(Fmt.bytes(f.state.stats.saved)) больше. Наблюдение выключится."
        a.addButton(withTitle: "Распаковать")
        a.addButton(withTitle: "Отмена")
        a.buttons.first?.hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { service.decompressFolder(id) }
    }

    func confirmRemove(_ id: UUID) {
        guard let f = folder(id) else { return }
        let a = NSAlert()
        a.messageText = "Убрать «\(f.config.name)» из Retamp?"
        a.informativeText = "Сжатые файлы останутся сжатыми, но Retamp перестанет за ними следить."
        a.addButton(withTitle: "Убрать")
        a.addButton(withTitle: "Отмена")
        if a.runModal() == .alertFirstButtonReturn {
            service.removeFolder(id)
            page = .overview
        }
    }
}

/// Строка журнала для «Недавно» и страницы журнала.
struct LogLine: Identifiable, Hashable {
    private static func fmt(_ f: String) -> DateFormatter { let d = DateFormatter(); d.dateFormat = f; return d }
    private static let parse = fmt("yyyy-MM-dd HH:mm:ss"), today = fmt("HH:mm"), other = fmt("d.MM HH:mm")

    enum Kind { case saved, paused, error, info }
    let id = UUID()
    let date: Date
    let time: String
    let text: String
    let tag: String
    let kind: Kind

    init?(_ raw: String) {
        let parts = raw.components(separatedBy: "  ")
        guard parts.count >= 2 else { return nil }
        guard let d = Self.parse.date(from: parts[0]) else { return nil }
        date = d
        time = (Calendar.current.isDateInToday(d) ? Self.today : Self.other).string(from: d)
        var body = parts.dropFirst().joined(separator: "  ")
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        body = body.replacingOccurrences(of: home, with: "~")
        if body.hasPrefix("сжат снова: "), let arrow = body.range(of: " → ") {
            // «сжат снова: путь 2,2 MB → 111 KB» → имя файла и экономия.
            let rest = body.dropFirst("сжат снова: ".count)
            let pathAndBefore = rest[..<arrow.lowerBound]
            let comps = pathAndBefore.split(separator: " ")
            let path = comps.dropLast(2).joined(separator: " ")
            text = "\((path as NSString).lastPathComponent) сжат снова"
            tag = "сжат"
            kind = .saved
        } else if body.hasPrefix("пауза") {
            text = body.prefix(1).uppercased() + body.dropFirst()
            tag = "пауза"
            kind = .paused
        } else if body.hasPrefix("ошибка") || body.contains("не удалось") {
            text = body
            tag = "ошибка"
            kind = .error
        } else {
            text = body.prefix(1).uppercased() + body.dropFirst()
            tag = ""
            kind = .info
        }
    }

    var color: Color {
        switch kind {
        case .saved: Palette.ok
        case .paused: Palette.new
        case .error: Color(hex: 0xff6961)
        case .info: .secondary
        }
    }
}
