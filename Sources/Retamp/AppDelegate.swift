import AppKit
import SwiftUI
import RetampCore

/// Приложение: значок в строке меню всегда, окно — по запросу.
/// Пока открыто окно, у Retamp есть значок в Dock и меню приложения; закрыли — окно, модель и SwiftUI выгружены.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let service: Service
    private var status: StatusMenu!
    private var mainWindow: NSWindow?
    private var model: AppModel?
    private var settingsWC: SettingsWindowController?
    private var termSource: DispatchSourceSignal?

    init(service: Service) {
        self.service = service
        super.init()
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = makeMainMenu()
        status = StatusMenu(service: service, app: self)
        status.setVisible(service.currentSettings.showMenuBarIcon)
        service.onChange = { [weak self] s in
            MainActor.assumeIsolated {
                self?.status.update(s)
                self?.model?.update(s)
            }
        }
        service.start()
        // SIGTERM (pkill, установка новой версии) — штатный выход: служба дожидается своих файлов.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // Не NSApp.terminate: открытый лист или диалог его блокирует.
        term.setEventHandler { [weak self] in
            self?.service.stop()
            self?.service.log.write("Retamp остановлен")
            exit(0)
        }
        term.resume()
        termSource = term
        // При входе в систему окно не открывается; при обычном запуске — открывается.
        let ev = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = ev?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin && !CommandLine.arguments.contains("--menubar") { showMain() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMain()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { service.stop() }

    // MARK: Окна

    func showMain(page: AppModel.Page? = nil, estimate: UUID? = nil) {
        if mainWindow == nil {
            let m = AppModel(service: service)
            model = m
            let host = NSHostingController(rootView: MainView().environmentObject(m))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.toolbarStyle = .unified
            w.title = "Retamp"
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setContentSize(NSSize(width: 1180, height: 800))
            w.minSize = NSSize(width: 760, height: 560)
            w.setFrameAutosaveName("RetampMain")
            if !w.setFrameUsingName("RetampMain") { w.center() }
            mainWindow = w
        }
        windowWasOpened = true
        leanTimer?.invalidate()
        if let page { model?.page = page }
        if let estimate { model?.estimateFor = estimate }
        becomeRegular()
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func showSettings() {
        if settingsWC == nil {
            let wc = SettingsWindowController(service: service, status: status)
            wc.onClose = { [weak self] in
                self?.settingsWC = nil
                self?.becomeAccessoryIfNoWindows()
            }
            settingsWC = wc
        }
        windowWasOpened = true
        leanTimer?.invalidate()
        becomeRegular()
        settingsWC?.showWindow(nil)
        settingsWC?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func addFolder() {
        showMain()
        model?.addFolder()
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        // Выгрузить окно и всё, что в нём: дальше в памяти только служба и значок.
        mainWindow?.contentViewController = nil
        mainWindow = nil
        model = nil
        DispatchQueue.main.async { [weak self] in self?.becomeAccessoryIfNoWindows() }
    }

    private func becomeRegular() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    private func becomeAccessoryIfNoWindows() {
        guard mainWindow == nil, settingsWC == nil else { return }
        NSApp.setActivationPolicy(.accessory)
        scheduleLeanRelaunch(after: 30)
    }

    // MARK: Память после окна

    /// После окна SwiftUI оставляет ~30 МБ (кэши и дыры в куче malloc), хотя само окно выгружено.
    /// Поэтому, когда окна закрыты и работа стоит, Retamp перезапускается в режиме «только значок» (~16 МБ).
    /// Сначала полностью останавливается служба, потом стартует новая копия, затем выходит эта.
    private var leanTimer: Timer?
    private var windowWasOpened = false

    private func scheduleLeanRelaunch(after seconds: TimeInterval) {
        leanTimer?.invalidate()
        guard windowWasOpened else { return }
        leanTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.leanRelaunchIfIdle() }
        }
    }

    private func leanRelaunchIfIdle() {
        guard mainWindow == nil, settingsWC == nil, windowWasOpened else { return }
        guard service.isIdle else { scheduleLeanRelaunch(after: 30); return }
        service.stop()
        service.log.write("перезапуск без окна, чтобы освободить память")
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        cfg.activates = false
        cfg.addsToRecentItems = false
        cfg.arguments = ["--menubar"]
        if let home = ProcessInfo.processInfo.environment["RETAMP_HOME"] { cfg.environment = ["RETAMP_HOME": home] }
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { [weak self] _, error in
            DispatchQueue.main.async {
                if error == nil { exit(0) }
                self?.service.log.write("перезапуск не удался: \(error!.localizedDescription)")
                self?.service.start()
            }
        }
    }

    // MARK: Меню приложения (видно, пока открыто окно)

    @objc func menuSettings() { showSettings() }
    @objc func menuAdd() { addFolder() }
    /// Проверка всех папок из меню значка: если окно открыто, его кнопки это покажут.
    func checkAll() { if let model { model.check() } else { service.checkNow() } }
    @objc func menuCheck() {
        guard let model else { service.checkNow(); return }
        if case .folder(let id) = model.page { model.check(id) } else { model.check() }
    }
    @objc func menuPause() { if case .paused = service.snapshot().state { service.resume() } else { service.pause(for: nil) } }
    @objc func menuReveal() { if case .folder(let id) = model?.page { model?.reveal(id) } }
    @objc func menuOverview() { showMain(page: .overview) }
    @objc func menuLog() { showMain(page: .log) }
    @objc func menuAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "Держит выбранные папки сжатыми прозрачным сжатием APFS.",
                                         attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]),
        ])
        NSApp.activate()
    }

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach { m.addItem($0) }
            it.submenu = m
            main.addItem(it)
        }
        func item(_ t: String, _ sel: Selector?, _ key: String = "", mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target   // nil — по цепочке ответчиков (правка текста, окно)
            return i
        }
        sub("Retamp", [
            item("О программе Retamp", #selector(menuAbout), target: self),
            .separator(),
            item("Настройки…", #selector(menuSettings), ",", target: self),
            .separator(),
            item("Скрыть Retamp", #selector(NSApplication.hide(_:)), "h", target: NSApp),
            item("Скрыть остальные", #selector(NSApplication.hideOtherApplications(_:)), "h", mods: [.command, .option], target: NSApp),
            item("Показать все", #selector(NSApplication.unhideAllApplications(_:)), target: NSApp),
            .separator(),
            item("Выйти из Retamp", #selector(NSApplication.terminate(_:)), "q", target: NSApp),
        ])
        sub("Файл", [
            item("Добавить папку…", #selector(menuAdd), "o", target: self),
            .separator(),
            item("Закрыть", #selector(NSWindow.performClose(_:)), "w"),
        ])
        sub("Правка", [
            item("Отменить", Selector(("undo:")), "z"),
            item("Повторить", Selector(("redo:")), "z", mods: [.command, .shift]),
            .separator(),
            item("Вырезать", #selector(NSText.cut(_:)), "x"),
            item("Скопировать", #selector(NSText.copy(_:)), "c"),
            item("Вставить", #selector(NSText.paste(_:)), "v"),
            item("Выбрать все", #selector(NSText.selectAll(_:)), "a"),
        ])
        sub("Папка", [
            item("Проверить сейчас", #selector(menuCheck), "r", target: self),
            item("Пауза или продолжить", #selector(menuPause), "p", mods: [.command, .option], target: self),
            item("Показать в Finder", #selector(menuReveal), "r", mods: [.command, .shift], target: self),
        ])
        sub("Вид", [
            item("Обзор", #selector(menuOverview), "1", target: self),
            item("Журнал", #selector(menuLog), "2", target: self),
            .separator(),
            item("Показать или скрыть боковую панель", #selector(NSSplitViewController.toggleSidebar(_:)), "s", mods: [.command, .control]),
        ])
        let window = NSMenuItem(title: "Окно", action: nil, keyEquivalent: "")
        let wm = NSMenu(title: "Окно")
        wm.addItem(item("Свернуть", #selector(NSWindow.performMiniaturize(_:)), "m"))
        wm.addItem(item("Увеличить", #selector(NSWindow.performZoom(_:))))
        window.submenu = wm
        main.addItem(window)
        NSApp.windowsMenu = wm
        return main
    }
}

enum GUI {
    @MainActor static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate(service: Service())
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
