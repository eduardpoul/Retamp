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
        tabs.addTabViewItem(pane(tr("General", "Основные"), "gearshape", GeneralPane(store: store)))
        tabs.addTabViewItem(pane(tr("Rules", "Правила"), "line.3.horizontal.decrease.circle", RulesPane(store: store)))
        tabs.addTabViewItem(pane(tr("Load", "Нагрузка"), "cpu", LoadPane(store: store)))
        tabs.addTabViewItem(pane(tr("Access", "Доступ"), "lock", AccessPane()))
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

    func setLanguage(_ l: Language) {
        guard l != L10n.language else { return }
        L10n.language = l
        set { $0.language = l }
        // После выхода из обработчика списка: окно настроек сейчас закроется и откроется заново.
        DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.languageChanged() }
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
            a.messageText = tr("Turn on Retamp in Login Items", "Включите Retamp в «Объектах входа»")
            a.informativeText = tr("macOS does not let an app turn on opening at login if it was turned off before. Go to System Settings → General → Login Items and turn on Retamp there.", "macOS не разрешает программе самой включать запуск при входе, если раньше он был выключен. Откройте «Системные настройки → Основные → Объекты входа» и включите там Retamp.")
                + (failure.map { tr("\n\nThe system says: \($0.localizedDescription)", "\n\nОтвет системы: \($0.localizedDescription)") } ?? "")
            a.addButton(withTitle: tr("Open Login Items", "Открыть объекты входа"))
            a.addButton(withTitle: tr("Cancel", "Отмена"))
            if a.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
        } else if let failure {
            let a = NSAlert()
            a.messageText = tr("Could not turn off opening at login", "Не удалось выключить запуск при входе")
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
            Section {
                Picker(tr("Language", "Язык"), selection: Binding(get: { store.settings.language }, set: { store.setLanguage($0) })) {
                    ForEach(Language.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Section(tr("Startup", "Запуск")) {
                Toggle(tr("Open at login", "Открывать при входе в систему"), isOn: Binding(get: { store.atLogin }, set: { store.setLogin($0) }))
                Toggle(isOn: Binding(get: { store.settings.showMenuBarIcon }, set: { v in
                    store.set { $0.showMenuBarIcon = v }
                    store.status.setVisible(v)
                })) {
                    Text(tr("Menu bar icon", "Значок в строке меню"))
                    Text(tr("Retamp works without the icon too. Open its window from Launchpad or Finder.", "Без значка Retamp всё равно работает; окно открывается из Launchpad или Finder."))
                }
            }
            Section(tr("When to work", "Когда работать")) {
                Toggle(tr("Wait for power when on battery", "От батареи — ждать сети"), isOn: Binding(get: { store.settings.pauseOnBattery }, set: { v in store.set { $0.pauseOnBattery = v } }))
                Toggle(isOn: Binding(get: { store.settings.pauseDuringGames }, set: { v in store.set { $0.pauseDuringGames = v } })) {
                    Text(tr("Pause while a Windows game is running", "Пока идёт игра Windows — пауза"))
                    Text(tr("A game is any Windows program in Wine except Steam, its helpers and launchers.", "Игра — любая программа Windows в Wine, кроме Steam, его помощников и лаунчеров."))
                }
            }
            Section(tr("Memory", "Память")) {
                Label(tr("With the window closed, Retamp keeps only the folder watching in memory. File lists, skip reasons and the log are on disk, and files are compressed as a stream, 64 KB at a time.", "Когда окно закрыто, Retamp держит в памяти только наблюдение за папками. Списки файлов, причины пропуска и журнал лежат на диске; файлы сжимаются потоком, кусками по 64 КБ."), systemImage: "memorychip")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .frame(width: 520, height: 560)
        .onAppear { store.refresh() }
    }
}

struct LoadPane: View {
    @ObservedObject var store: SettingsStore
    @State private var footprint = Sys.footprint()

    var body: some View {
        Form {
            Section {
                Picker(tr("Compress at the same time", "Сжимать одновременно"), selection: Binding(get: { store.settings.parallel }, set: { v in store.set { $0.parallel = v } })) {
                    ForEach(1...4, id: \.self) { Text(Fmt.files($0)).tag($0) }
                }
                Text(tr("Compression runs at background priority: on the efficiency cores and with lower disk priority.", "Сжатие идёт с фоновым приоритетом: на энергоэффективных ядрах и с пониженным приоритетом диска."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section(tr("Now", "Сейчас")) {
                LabeledContent(tr("Memory used by Retamp", "Retamp занимает в памяти"), value: Fmt.bytes(Int64(footprint)))
            }
            Section {
                Button(tr("Check Everything Again", "Проверить всё заново")) { store.service.forgetSkips() }
                Text(tr("Clears the remembered “does not compress” and “changes often” marks. Retamp will look at those files again on the next check.", "Забывает запомненные «не сжимается» и «часто меняется»: при следующем обходе Retamp проверит эти файлы снова."))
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
            Section(tr("Full Disk Access", "Полный доступ к диску")) {
                LabeledContent(tr("Status", "Состояние")) {
                    Label(full ? tr("Granted", "Есть") : tr("Not granted", "Нет"), systemImage: full ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(full ? Palette.ok : Palette.new)
                }
                Text(tr("Needed for folders that macOS protects: Documents, Desktop, Downloads, mail and other apps' data. Not needed for a folder like ~/Dev or for external disks.", "Нужен для папок, которые macOS защищает: Документы, Рабочий стол, Загрузки, почта и данные других программ. Для ~/Dev и внешних дисков не нужен."))
                    .font(.callout).foregroundStyle(.secondary)
                Button(tr("Open Privacy Settings", "Открыть настройки конфиденциальности")) {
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
