import AppKit
import ServiceManagement
import SwiftUI
import RetampCore

/// Окно настроек: панель инструментов с разделами (как в системе), заголовок — имя раздела,
/// кнопки «свернуть» и «развернуть» выключены, открывается последний раздел.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?

    init(service: Service, status: StatusMenu) {
        let tabs = SettingsTabs()
        tabs.tabStyle = .toolbar
        func pane<V: View>(_ title: String, _ symbol: String, _ view: V) -> NSTabViewItem {
            let host = NSHostingController(rootView: view.preferredColorScheme(.dark))
            host.sizingOptions = [.preferredContentSize]
            host.title = title   // окно берёт заголовок у выбранного раздела
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            return item
        }
        let store = SettingsStore(service: service, status: status)
        tabs.addTabViewItem(pane("Основные", "gearshape", GeneralPane(store: store)))
        tabs.addTabViewItem(pane("Правила", "line.3.horizontal.decrease.circle", RulesPane(store: store)))
        tabs.addTabViewItem(pane("Нагрузка", "cpu", LoadPane(store: store)))
        tabs.addTabViewItem(pane("Доступ", "lock", AccessPane()))
        tabs.selectedTabViewItemIndex = min(UserDefaults.standard.integer(forKey: "settingsPane"), 3)
        let w = NSWindow(contentViewController: tabs)
        w.styleMask = [.titled, .closable]
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.title = tabs.tabViewItems[tabs.selectedTabViewItemIndex].label
        super.init(window: w)
        w.delegate = self
        w.center()
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        if let tabs = window?.contentViewController as? NSTabViewController {
            UserDefaults.standard.set(tabs.selectedTabViewItemIndex, forKey: "settingsPane")
        }
        onClose?()
    }
}

/// Заголовок окна — имя выбранного раздела (HIG), выбор запоминается.
final class SettingsTabs: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        if let item {
            view.window?.title = item.label
            UserDefaults.standard.set(tabView.indexOfTabViewItem(item), forKey: "settingsPane")
        }
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    let service: Service
    let status: StatusMenu
    @Published var settings: RetampCore.Settings
    @Published var atLogin: Bool

    init(service: Service, status: StatusMenu) {
        self.service = service
        self.status = status
        settings = service.currentSettings
        atLogin = SMAppService.mainApp.status == .enabled
    }

    func set(_ change: @escaping (inout RetampCore.Settings) -> Void) {
        change(&settings)
        service.change(change)
    }

    func setLogin(_ on: Bool) {
        var failure: Error?
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            failure = error
        }
        atLogin = SMAppService.mainApp.status == .enabled
        // macOS не даёт программе включить себя, если запись в «Объектах входа» выключена — включить может только пользователь.
        if on, !atLogin {
            let a = NSAlert()
            a.messageText = "Включите Retamp в «Объектах входа»"
            a.informativeText = "macOS не разрешает программе самой включать запуск при входе, если раньше он был выключен. Откройте «Системные настройки → Основные → Объекты входа» и включите там Retamp."
                + (failure.map { "\n\nОтвет системы: \($0.localizedDescription)" } ?? "")
            a.addButton(withTitle: "Открыть объекты входа")
            a.addButton(withTitle: "Отмена")
            if a.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
        } else if let failure {
            let a = NSAlert()
            a.messageText = "Не удалось выключить запуск при входе"
            a.informativeText = failure.localizedDescription
            a.runModal()
        }
    }

    func refresh() { atLogin = SMAppService.mainApp.status == .enabled }
}

struct GeneralPane: View {
    @ObservedObject var store: SettingsStore

    var body: some View {
        Form {
            Section("Запуск") {
                Toggle("Открывать при входе в систему", isOn: Binding(get: { store.atLogin }, set: { store.setLogin($0) }))
                Toggle(isOn: Binding(get: { store.settings.showMenuBarIcon }, set: { v in
                    store.set { $0.showMenuBarIcon = v }
                    store.status.setVisible(v)
                })) {
                    Text("Значок в строке меню")
                    Text("Без значка Retamp всё равно работает; окно открывается из Launchpad или Finder.")
                }
            }
            Section("Когда работать") {
                Toggle("От батареи — ждать сети", isOn: Binding(get: { store.settings.pauseOnBattery }, set: { v in store.set { $0.pauseOnBattery = v } }))
                Toggle(isOn: Binding(get: { store.settings.pauseDuringGames }, set: { v in store.set { $0.pauseDuringGames = v } })) {
                    Text("Пока идёт игра Windows — пауза")
                    Text("Игра — любая программа Windows в Wine, кроме Steam, его помощников и лаунчеров.")
                }
            }
            Section("Память") {
                Label("Когда окно закрыто, Retamp держит в памяти только наблюдение за папками. Списки файлов, причины пропуска и журнал лежат на диске; файлы сжимаются потоком, кусками по 64 КБ.", systemImage: "memorychip")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .frame(width: 520, height: 500)
        .onAppear { store.refresh() }
    }
}

struct LoadPane: View {
    @ObservedObject var store: SettingsStore
    @State private var footprint = Sys.footprint()

    var body: some View {
        Form {
            Section {
                Picker("Сжимать одновременно", selection: Binding(get: { store.settings.parallel }, set: { v in store.set { $0.parallel = v } })) {
                    ForEach(1...4, id: \.self) { Text("\($0) \(Fmt.plural($0, "файл", "файла", "файлов"))").tag($0) }
                }
                Text("Сжатие идёт с фоновым приоритетом: на энергоэффективных ядрах и с пониженным приоритетом диска.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Сейчас") {
                LabeledContent("Retamp занимает в памяти", value: Fmt.bytes(Int64(footprint)))
            }
            Section {
                Button("Проверить всё заново") { store.service.forgetSkips() }
                Text("Забывает запомненные «не сжимается» и «часто меняется»: при следующем обходе Retamp проверит эти файлы снова.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .frame(width: 520, height: 360)
        .onAppear { footprint = Sys.footprint() }
    }
}

struct AccessPane: View {
    @State private var full = AccessPane.hasFullDiskAccess()

    var body: some View {
        Form {
            Section("Полный доступ к диску") {
                LabeledContent("Состояние") {
                    Label(full ? "Есть" : "Нет", systemImage: full ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(full ? Palette.ok : Palette.new)
                }
                Text("Нужен для папок, которые macOS защищает: Документы, Рабочий стол, Загрузки, почта и данные других программ. Для ~/Dev и внешних дисков не нужен.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Открыть настройки конфиденциальности") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .frame(width: 520, height: 280)
        .onAppear { full = Self.hasFullDiskAccess() }
    }

    /// Папка Safari закрыта без полного доступа к диску.
    static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return (try? FileManager.default.contentsOfDirectory(atPath: home + "/Library/Safari")) != nil
    }
}
