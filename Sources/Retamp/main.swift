import ServiceManagement
import AppKit
import Foundation
import RetampCore

// Командная строка для проверок; без аргументов — приложение со значком в строке меню.
let args = Array(CommandLine.arguments.dropFirst())

func fmt(_ n: Int64) -> String { Bytes.text(n) }

func describe(_ o: Outcome) -> String {
    switch o.kind {
    case .compressed: tr("compressed \(fmt(o.before)) → \(fmt(o.after))", "сжат \(fmt(o.before)) → \(fmt(o.after))")
    case .wouldCompress: tr("would compress \(fmt(o.before)) → \(fmt(o.after))", "сожмётся \(fmt(o.before)) → \(fmt(o.after))")
    case .skipped(let r): tr("skipped: ", "пропущен: ") + r.title + (o.detail.map { " (\($0))" } ?? "")
    }
}

var signalSources: [DispatchSourceSignal] = []

/// Язык из настроек. Папку настроек не создаёт: по её отсутствию виден первый запуск после Tamp.
func loadLanguage() {
    let env = ProcessInfo.processInfo.environment["RETAMP_HOME"].flatMap { $0.isEmpty ? nil : $0 }
    let home = (option("--home") ?? env).map { URL(fileURLWithPath: $0) } ?? AppPaths.support("Retamp")
    guard let data = try? Data(contentsOf: home.appendingPathComponent("config.json")),
          let s = try? JSONDecoder().decode(Settings.self, from: data) else { return }
    L10n.language = s.language
}

func tempBase() -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return "\(home)/Library/Caches/Retamp-selftest-\(getpid())"
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func homePaths() -> AppPaths {
    if let h = option("--home") { return AppPaths(home: URL(fileURLWithPath: h)) }
    adoptOldTamp()
    return AppPaths()
}

/// До версии 0.1.7 включительно программа называлась Tamp: при первом запуске Retamp забирает её настройки, журнал и вид окна.
func adoptOldTamp() {
    if let env = ProcessInfo.processInfo.environment["RETAMP_HOME"], !env.isEmpty { return }
    let move = OldTamp.adopt(from: AppPaths.support("Tamp"), to: AppPaths.support("Retamp")) {
        ["local.tamp", "local.tamp.dev"].contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }
    switch move {
    case .notNeeded: return
    case .moved:
        let new = UserDefaults.standard, old = UserDefaults(suiteName: "local.tamp")
        if let frame = old?.string(forKey: "NSWindow Frame TampMain") { new.set(frame, forKey: "NSWindow Frame RetampMain") }
        if let pane = old?.object(forKey: "settingsPane") { new.set(pane, forKey: "settingsPane") }
    case .busy: refuse(tr("Quit Tamp First", "Сначала закройте Tamp"), tr("Retamp is the new name of Tamp. It will take over the settings and the log once the old app is closed.", "Retamp — это новое имя Tamp. Он заберёт настройки и журнал, как только старая программа закроется."))
    case .failed(let why): refuse(tr("Could not move the Tamp settings", "Не удалось перенести настройки Tamp"), tr("The folder ~/Library/Application Support/Tamp is still in place: \(why)", "Папка ~/Library/Application Support/Tamp осталась на месте: \(why)"))
    }
}

/// Без переноса не запускаемся: иначе появились бы пустые настройки, а старые так и остались бы в стороне.
func refuse(_ title: String, _ text: String) -> Never {
    FileHandle.standardError.write(Data("\(title). \(text)\n".utf8))
    if args.isEmpty || args.first == "--menubar" {
        MainActor.assumeIsolated {
            NSApplication.shared.setActivationPolicy(.regular)
            let a = NSAlert()
            a.messageText = title
            a.informativeText = text
            NSApp.activate()
            a.runModal()
        }
    }
    exit(1)
}

loadLanguage()

switch args.first {
case "daemon":
    // Служба без интерфейса — для проверок и для работы без значка.
    let svc = Service(paths: homePaths())
    svc.log.echo = true
    svc.start()
    for sig in [SIGTERM, SIGINT] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { svc.stop(); svc.log.write(LogText.stopped()); exit(0) }
        src.resume()
        signalSources.append(src)
    }
    dispatchMain()

case "add":
    // Добавить папку в настройки (служба не должна работать в этот момент).
    guard args.count > 1 else { print(tr("add <folder> [--home DIR] [--settle S] [--rescan S] [--enable]", "add <папка> [--home DIR] [--settle S] [--rescan S] [--enable]")); exit(2) }
    let paths = homePaths()
    var s = Settings.load(paths)
    var f = FolderConfig(path: args[1])
    if let v = option("--settle").flatMap(Double.init) { f.settle = v }
    if let v = option("--rescan").flatMap(Double.init) { f.rescan = v }
    f.enabled = args.contains("--enable")
    s.folders.removeAll { $0.path == f.path }
    s.folders.append(f)
    // Общие настройки меняются, только если флаг указан явно.
    if args.contains("--ignore-battery") { s.pauseOnBattery = false }
    if args.contains("--ignore-games") { s.pauseDuringGames = false }
    s.save(paths)
    print(tr("folder \(f.path): \(f.enabled ? "compressing and watching" : "estimate only"), \(Int(f.settle)) s of quiet after a change",
             "папка \(f.path): \(f.enabled ? "сжатие и наблюдение" : "только оценка"), пауза после изменения \(Int(f.settle)) с"))

case "status":
    let paths = homePaths()
    let s = Settings.load(paths)
    let db = StateDB(url: paths.database)
    for f in s.folders {
        let st = db.folderState(f.id)
        let skipped = st.stats.skipped.map { "\(SkipReason(rawValue: $0.key)?.title ?? $0.key) \($0.value)" }.sorted().joined(separator: ", ")
        print(tr("\(f.path): \(st.stats.files) files, \(st.stats.compressedFiles) compressed, \(fmt(st.stats.saved)) saved; skipped: \(skipped)",
                 "\(f.path): файлов \(st.stats.files), сжато \(st.stats.compressedFiles), сэкономлено \(fmt(st.stats.saved)); пропущено: \(skipped)"))
        if let e = st.estimate { print(tr("  estimate: \(fmt(e.physical)) → \(fmt(e.expected)), would compress \(e.willCompress)", "  оценка: \(fmt(e.physical)) → \(fmt(e.expected)), сожмётся \(e.willCompress)")) }
    }

case "selftest":
    let ok = SelfTest.run(base: tempBase(), verbose: args.contains("-v")) { print($0) }
    exit(ok ? 0 : 1)

case "compress", "estimate":
    var o = Compressor.Options()
    for flag in args.dropFirst() where flag.hasPrefix("--") {
        guard let a = Algorithm(rawValue: String(flag.dropFirst(2))) else {
            print(tr("unknown flag \(flag); algorithm: --lzbitmap (default) or --lzfse", "неизвестный флаг \(flag); алгоритм: --lzbitmap (по умолчанию) или --lzfse"))
            exit(2)
        }
        o.algorithm = a
    }
    let home = URL(fileURLWithPath: tempBase())
    let comp = Compressor(journal: Journal(home: home), openFiles: OpenFilesCache())
    o.dryRun = args.first == "estimate"
    for p in args.dropFirst() where !p.hasPrefix("--") { print("\(p): \(describe(comp.compress(p, o)))") }
    try? FileManager.default.removeItem(at: home)

case "family":
    let home = URL(fileURLWithPath: tempBase())
    let comp = Compressor(journal: Journal(home: home), openFiles: OpenFilesCache())
    for (p, o) in comp.compressFamily(Array(args.dropFirst())) { print("\(p): \(describe(o))") }
    try? FileManager.default.removeItem(at: home)

case "decompress":
    let comp = Compressor(journal: Journal(home: URL(fileURLWithPath: tempBase())), openFiles: OpenFilesCache())
    for p in args.dropFirst() { print("\(p): \(describe(comp.decompress(p)))") }

case "info":
    for p in args.dropFirst() {
        guard let st = Sys.lstat(p) else { print(tr("\(p): not found", "\(p): нет")); continue }
        let ci = Sys.cloneInfo(p)
        let how = Sys.compressionType(path: p).map { tr("compressed \(Sys.compressionName($0)) (\($0))", "сжат \(Sys.compressionName($0)) (\($0))") }
        print("\(p): \(how ?? (Sys.isCompressed(st) ? "сжат" : "не сжат")) size \(st.st_size) disk \(Sys.physical(st)) ino \(st.st_ino) "
              + "clone \(ci?.id ?? 0)×\(ci?.refcnt ?? 0) private \(ci?.privateSize ?? 0) xattrs \(Sys.xattrNames(path: p))")
    }

case "games":
    print(tr("Windows programs: ", "Windows-программы: ") + Sys.windowsProcesses().joined(separator: ", "))
    print(tr("game running: ", "игра идёт: ") + (Sys.windowsGameRunning() ? tr("yes", "да") : tr("no", "нет")))

case "openfiles":
    let t0 = Date()
    let s = Sys.openFiles()
    print(tr("open or memory-mapped: \(s.count) files, \(Int(Date().timeIntervalSince(t0) * 1000)) ms", "открыто или отображено в память: \(s.count) файлов, \(Int(Date().timeIntervalSince(t0) * 1000)) мс"))

case "login":
    // Запуск при входе (SMAppService): работает для копии в «Программах».
    let svc = SMAppService.mainApp
    do {
        switch args.dropFirst().first {
        case "on": try svc.register()
        case "off": try svc.unregister()
        default: break
        }
    } catch {
        print(tr("failed: \(error.localizedDescription)", "не удалось: \(error.localizedDescription)"))
        exit(1)
    }
    let state: String
    switch svc.status {
    case .enabled: state = tr("on", "включён")
    case .requiresApproval: state = tr("waiting for permission in System Settings → General → Login Items", "ждёт разрешения в «Системные настройки → Основные → Объекты входа»")
    case .notRegistered: state = tr("off", "выключен")
    case .notFound: state = tr("not found", "не найден")
    @unknown default: state = tr("unknown", "неизвестно")
    }
    print(tr("open at login: \(state) (\(Bundle.main.bundlePath))", "запуск при входе: \(state) (\(Bundle.main.bundlePath))"))

case "menu-dump":
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let svc = Service(paths: homePaths())
        let menu = StatusMenu(service: svc, app: nil)
        menu.dump().forEach { print($0) }
    }

case "help", "--help", "-h":
    print(tr("""
    Retamp keeps folders compressed with APFS transparent compression.
      Retamp                       the app (menu bar icon and window); --menubar for no window
      Retamp daemon [--home DIR]   the service without an interface
      Retamp add PATH [--home DIR] [--settle S] [--rescan S] [--enable]
      Retamp status [--home DIR]
      Retamp selftest [-v]         check the engine on a temporary folder
      Retamp estimate|compress [--lzbitmap|--lzfse] FILE…   estimate or compress files
      Retamp family FILE…          compress a family of clones
      Retamp decompress FILE…      decompress
      Retamp info FILE…            is it compressed and with what, clone id, xattrs
      Retamp openfiles | games     open files; is a Windows game running
      Retamp login on|off|status   open at login
    The language is the one chosen in the app's settings.
    """, """
    Retamp — держит папки сжатыми прозрачным сжатием APFS.
      Retamp                       приложение (значок в строке меню и окно); --menubar — без окна
      Retamp daemon [--home DIR]   служба без интерфейса
      Retamp add PATH [--home DIR] [--settle S] [--rescan S] [--enable]
      Retamp status [--home DIR]
      Retamp selftest [-v]         проверка движка на временной папке
      Retamp estimate|compress [--lzbitmap|--lzfse] FILE…   оценить или сжать файлы
      Retamp family FILE…          сжать семью клонов
      Retamp decompress FILE…      распаковать
      Retamp info FILE…            сжат ли и чем, clone id, xattrs
      Retamp openfiles | games     открытые файлы; идёт ли игра Windows
      Retamp login on|off|status   запуск при входе в систему
    Язык — тот, что выбран в настройках программы.
    """))

default:
    adoptOldTamp()
    loadLanguage()   // настройки могли только что переехать
    // Свои надписи системы (окно выбора папки, стандартные меню) — на том же языке; AppKit читает это при запуске.
    UserDefaults.standard.set([L10n.language.rawValue], forKey: "AppleLanguages")
    MainActor.assumeIsolated { GUI.run() }
}
