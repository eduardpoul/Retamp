import ServiceManagement
import AppKit
import Foundation
import TampCore

// Командная строка для проверок; без аргументов — приложение со значком в строке меню.
let args = Array(CommandLine.arguments.dropFirst())

func fmt(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

func describe(_ o: Outcome) -> String {
    switch o.kind {
    case .compressed: "сжат \(fmt(o.before)) → \(fmt(o.after))"
    case .wouldCompress: "сожмётся \(fmt(o.before)) → \(fmt(o.after))"
    case .skipped(let r): "пропущен: \(r.title)\(o.detail.map { " (\($0))" } ?? "")"
    }
}

var signalSources: [DispatchSourceSignal] = []

func tempBase() -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return "\(home)/Library/Caches/Tamp-selftest-\(getpid())"
}

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

func homePaths() -> AppPaths { AppPaths(home: option("--home").map { URL(fileURLWithPath: $0) }) }

switch args.first {
case "daemon":
    // Служба без интерфейса — для проверок и для работы без значка.
    let svc = Service(paths: homePaths())
    svc.log.echo = true
    svc.start()
    for sig in [SIGTERM, SIGINT] {
        signal(sig, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        src.setEventHandler { svc.stop(); svc.log.write("Tamp остановлен"); exit(0) }
        src.resume()
        signalSources.append(src)
    }
    dispatchMain()

case "add":
    // Добавить папку в настройки (служба не должна работать в этот момент).
    guard args.count > 1 else { print("add <папка> [--home DIR] [--settle S] [--rescan S] [--enable]"); exit(2) }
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
    print("папка \(f.path): \(f.enabled ? "сжатие и наблюдение" : "только оценка"), пауза после изменения \(Int(f.settle)) с")

case "status":
    let paths = homePaths()
    let s = Settings.load(paths)
    let db = StateDB(url: paths.database)
    for f in s.folders {
        let st = db.folderState(f.id)
        let skipped = st.stats.skipped.map { "\(SkipReason(rawValue: $0.key)?.title ?? $0.key) \($0.value)" }.sorted().joined(separator: ", ")
        print("\(f.path): файлов \(st.stats.files), сжато \(st.stats.compressedFiles), сэкономлено \(fmt(st.stats.saved)); пропущено: \(skipped)")
        if let e = st.estimate { print("  оценка: \(fmt(e.physical)) → \(fmt(e.expected)), сожмётся \(e.willCompress)") }
    }

case "selftest":
    let ok = SelfTest.run(base: tempBase(), verbose: args.contains("-v")) { print($0) }
    exit(ok ? 0 : 1)

case "compress", "estimate":
    var o = Compressor.Options()
    for flag in args.dropFirst() where flag.hasPrefix("--") {
        guard let a = Algorithm(rawValue: String(flag.dropFirst(2))) else {
            print("неизвестный флаг \(flag); алгоритм: --lzbitmap (по умолчанию) или --lzfse")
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
        guard let st = Sys.lstat(p) else { print("\(p): нет"); continue }
        let ci = Sys.cloneInfo(p)
        let how = Sys.compressionType(path: p).map { "сжат \(Sys.compressionName($0)) (\($0))" }
        print("\(p): \(how ?? (Sys.isCompressed(st) ? "сжат" : "не сжат")) size \(st.st_size) disk \(Sys.physical(st)) ino \(st.st_ino) "
              + "clone \(ci?.id ?? 0)×\(ci?.refcnt ?? 0) private \(ci?.privateSize ?? 0) xattrs \(Sys.xattrNames(path: p))")
    }

case "games":
    print("Windows-программы: \(Sys.windowsProcesses().joined(separator: ", "))")
    print("игра идёт: \(Sys.windowsGameRunning() ? "да" : "нет")")

case "openfiles":
    let t0 = Date()
    let s = Sys.openFiles()
    print("открыто или отображено в память: \(s.count) файлов, \(Int(Date().timeIntervalSince(t0) * 1000)) мс")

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
        print("не удалось: \(error.localizedDescription)")
        exit(1)
    }
    let state: String
    switch svc.status {
    case .enabled: state = "включён"
    case .requiresApproval: state = "ждёт разрешения в «Системные настройки → Основные → Объекты входа»"
    case .notRegistered: state = "выключен"
    case .notFound: state = "не найден"
    @unknown default: state = "неизвестно"
    }
    print("запуск при входе: \(state) (\(Bundle.main.bundlePath))")

case "menu-dump":
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        let svc = Service(paths: homePaths())
        let menu = StatusMenu(service: svc, app: nil)
        menu.dump().forEach { print($0) }
    }

case "help", "--help", "-h":
    print("""
    Tamp — держит папки сжатыми прозрачным сжатием APFS.
      Tamp                       приложение (значок в строке меню и окно); --menubar — без окна
      Tamp daemon [--home DIR]   служба без интерфейса
      Tamp add PATH [--home DIR] [--settle S] [--rescan S] [--enable]
      Tamp status [--home DIR]
      Tamp selftest [-v]         проверка движка на временной папке
      Tamp estimate|compress [--lzbitmap|--lzfse] FILE…   оценить или сжать файлы
      Tamp family FILE…          сжать семью клонов
      Tamp decompress FILE…      распаковать
      Tamp info FILE…            сжат ли и чем, clone id, xattrs
      Tamp openfiles | games     открытые файлы; идёт ли игра Windows
      Tamp login on|off|status   запуск при входе в систему
    """)

default:
    MainActor.assumeIsolated { GUI.run() }
}
