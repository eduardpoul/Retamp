import Darwin
import Foundation

/// Проверка движка на временной папке. Ничего вне `base` не трогает.
public enum SelfTest {
    public static func run(base: String, verbose: Bool = false, out: (String) -> Void) -> Bool {
        var failures = 0
        var current = ""
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1; out("FAIL \(current): \(what)") } else if verbose { out("  ok \(what)") }
        }
        func section(_ name: String) { current = name; if verbose { out("== \(name)") } }

        let fm = FileManager.default
        try? fm.removeItem(atPath: base)
        try? fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        guard Sys.fsType(base) == "apfs" else { out("FAIL: \(base) не на APFS"); return false }
        let home = URL(fileURLWithPath: base + "/home")
        let journal = Journal(home: home)
        let open = OpenFilesCache(ttl: 0)
        let comp = Compressor(journal: journal, openFiles: open)
        var o = Compressor.Options()

        func text(_ path: String, lines: Int, seed: Int = 1) {
            var s = ""
            s.reserveCapacity(lines * 48)
            for i in 0..<lines { s += "line \(i) compressible payload \((i * 7919 + seed) % 1000) retamp\n" }
            fm.createFile(atPath: path, contents: Data(s.utf8))
        }
        func random(bytes: Int) -> Data {
            var d = Data(count: bytes)
            d.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, bytes) }
            return d
        }
        func setX(_ path: String, _ name: String, _ value: String) {
            _ = value.withCString { setxattr(path, name, $0, strlen($0), 0, XATTR_NOFOLLOW) }
        }
        let old = timespec(tv_sec: 1_577_968_496, tv_nsec: 123_000_000)
        let older = timespec(tv_sec: 1_546_300_800, tv_nsec: 0)

        // 1. Обычный файл: тот же inode, ссылка, атрибуты, даты.
        section("текст, xattrs, жёсткая ссылка, даты")
        let d1 = base + "/t1"
        try? fm.createDirectory(atPath: d1, withIntermediateDirectories: true)
        let a = d1 + "/a.txt"
        text(a, lines: 30000)
        setX(a, "com.apple.quarantine", "0083;6765a1b2;Safari;8C1D2B3E-1111-2222-3333-444455556666")
        setX(a, "user.retamp.test", "hello")
        link(a, d1 + "/b.txt")
        _ = Sys.setTimes(path: a, atime: old, mtime: old)
        _ = Sys.setBirthtime(path: a, older)
        let st0 = Sys.lstat(a)!, x0 = Sys.xattrSnapshot(path: a), h0 = FileOps.hash(path: a)
        let r1 = comp.compress(a, o)
        let st1 = Sys.lstat(a)!
        check(r1.kind == .compressed, "сжат (\(r1.kind) \(r1.detail ?? ""))")
        check(Sys.isCompressed(st1), "флаг сжатия")
        check(st1.st_ino == st0.st_ino, "тот же inode")
        check(st1.st_nlink == 2, "жёсткая ссылка цела")
        check(Sys.sameTime(st1.st_mtimespec, old), "mtime")
        check(Sys.sameTime(st1.st_birthtimespec, older), "дата создания")
        check(Sys.xattrSnapshot(path: a) == x0, "xattrs без изменений (quarantine с именем программы)")
        check(FileOps.hash(path: a) == h0, "содержимое")
        check(r1.after < r1.before / 4, "места меньше: \(r1.before) → \(r1.after)")
        check((try? fm.contentsOfDirectory(atPath: journal.homeWork))?.isEmpty == true, "рабочая папка пуста")

        check(o.algorithm == .lzbitmap && Sys.compressionType(path: a) == 14, "по умолчанию LZBITMAP (тип 14)")

        // 2–3. Оба алгоритма: маленький файл (данные внутри атрибута) и несжимаемые блоки внутри файла.
        for algo in Algorithm.allCases {
            var oa = o
            oa.algorithm = algo
            section("\(algo.title): маленький файл")
            for lines in [5, 20, 150] {
                let s2 = base + "/small-\(algo.rawValue)-\(lines).txt"
                text(s2, lines: lines)
                let hs2 = FileOps.hash(path: s2)
                let r2 = comp.compress(s2, oa)
                check(r2.kind == .compressed && FileOps.hash(path: s2) == hs2, "\(lines) строк: сжат и читается (\(r2.kind) \(r2.detail ?? ""))")
                check(Sys.compressionType(path: s2) == algo.inlineType, "\(lines) строк: внутри атрибута, тип \(algo.inlineType)")
            }

            // Несжимаемые блоки в начале, в середине и неполный в конце; keepLimit 0 — запись вторым проходом.
            section("\(algo.title): несжимаемые блоки внутри")
            var t = ""
            for i in 0..<20000 { t += "row \(i) mixed test data \(i % 97)\n" }
            let rows = Data(t.utf8)
            for keep in [o.keepLimit, 0] {
                let s3 = base + "/mixed-\(algo.rawValue)-\(keep).bin"
                let d3 = random(bytes: 65536 * 2) + rows + random(bytes: 65536 * 2) + rows + random(bytes: 1000)
                fm.createFile(atPath: s3, contents: d3)
                oa.keepLimit = keep
                let r3 = comp.compress(s3, oa)
                check(r3.kind == .compressed && Sys.compressionType(path: s3) == algo.forkType, "сжат, тип \(algo.forkType) (\(r3.kind) \(r3.detail ?? ""))")
                check((try? Data(contentsOf: URL(fileURLWithPath: s3))) == d3, "содержимое байт в байт")
            }
        }

        // 3а. Сжатое раньше (другим алгоритмом или не Retamp) не пересжимается.
        section("сжатое раньше")
        var oz = o
        oz.algorithm = .lzfse
        let e1 = base + "/was-lzfse.txt"
        text(e1, lines: 20000)
        check(comp.compress(e1, oz).kind == .compressed, "LZFSE сжат")
        // zlib и LZVN внутри атрибута: байт-метка «без сжатия» и сами данные — так их пишет система.
        let raw = [UInt8](repeating: 0x41, count: 3000)
        func foreign(_ path: String, type: UInt32, mark: UInt8) {
            fm.createFile(atPath: path, contents: nil)
            let attr = Decmpfs.header(type: type, size: UInt64(raw.count)) + [mark] + raw
            _ = attr.withUnsafeBytes { setxattr(path, Sys.decmpfsName, $0.baseAddress, attr.count, 0, XATTR_NOFOLLOW) }
            chflags(path, Sys.compressedFlag)
        }
        let e2 = base + "/was-zlib.txt", e3 = base + "/was-lzvn.txt"
        foreign(e2, type: 3, mark: 0xff)
        foreign(e3, type: 7, mark: 0x06)
        for (p, type) in [(e1, UInt32(12)), (e2, 3), (e3, 7)] {
            let name = Sys.compressionName(type), before = Sys.lstat(p)!
            if p != e1 { check(fm.contents(atPath: p) == Data(raw), "\(name) читается") }
            for algo in Algorithm.allCases {
                var oe = o
                oe.algorithm = algo
                check(comp.compress(p, oe).reason == .alreadyCompressed, "\(name) → \(algo.title): пропущен")
            }
            check(Sys.compressionType(path: p) == type && Sys.sameTime(Sys.lstat(p)!.st_ctimespec, before.st_ctimespec), "\(name): файл не тронут")
        }

        // 4. Несжимаемый файл не трогается вовсе.
        section("несжимаемый")
        let s4 = base + "/random.bin"
        fm.createFile(atPath: s4, contents: random(bytes: 1 << 20))
        let st4 = Sys.lstat(s4)!
        let r4 = comp.compress(s4, o)
        let st4b = Sys.lstat(s4)!
        check(r4.reason == .incompressible, "пропущен: \(r4.kind)")
        check(Sys.sameTime(st4.st_ctimespec, st4b.st_ctimespec), "ctime не изменился — ничего не записано")

        // 5. Файл только для чтения.
        section("только для чтения")
        let s5 = base + "/ro.txt"
        text(s5, lines: 5000)
        chmod(s5, 0o444)
        let r5 = comp.compress(s5, o)
        check(r5.kind == .compressed, "сжат (\(r5.kind))")
        check(Sys.lstat(s5)!.st_mode & 0o7777 == 0o444, "права вернулись")

        // 6. Флаг uchg.
        section("uchg")
        let s6 = base + "/locked.txt"
        text(s6, lines: 5000)
        chflags(s6, UInt32(UF_IMMUTABLE))
        check(comp.compress(s6, o).reason == .immutable, "пропущен")
        chflags(s6, 0)

        // 7. Открытый другой программой.
        section("открыт программой")
        let s7 = base + "/open.txt"
        text(s7, lines: 5000)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        p.standardInput = FileHandle(forReadingAtPath: s7)
        try? p.run()
        usleep(200_000)
        let r7 = comp.compress(s7, o)
        check(r7.reason == .open, "пропущен, пока открыт (\(r7.kind))")
        p.terminate(); p.waitUntilExit()
        let r7b = comp.compress(s7, o)
        check(r7b.kind == .compressed, "сжат после закрытия (\(r7b.kind))")

        // 8. Семья клонов.
        section("семья клонов")
        let d8 = base + "/fam"
        try? fm.createDirectory(atPath: d8 + "/ro", withIntermediateDirectories: true)
        let fa = d8 + "/a.json", fb = d8 + "/b.json", fc = d8 + "/ro/c.json"
        text(fa, lines: 60000, seed: 5)
        clonefile(fa, fb, 0)
        clonefile(fa, fc, 0)
        setX(fb, "com.apple.quarantine", "0081;6765a1b2;Chrome;AAAAAAAA-1111-2222-3333-444455556666")
        setX(fc, "user.only.c", "c")
        chmod(fc, 0o640)
        _ = Sys.setTimes(path: fb, atime: old, mtime: old)
        chmod(d8 + "/ro", 0o555)
        let fx = [fa, fb, fc].map { Sys.xattrSnapshot(path: $0) }
        let fm0 = [fa, fb, fc].map { Sys.lstat($0)! }
        let fh = FileOps.hash(path: fa)
        check(comp.compress(fb, o).reason == .sharedClone, "одиночный клон не сжимается")
        let r8 = comp.compressFamily([fa, fb, fc], o)
        for (i, f) in [fa, fb, fc].enumerated() {
            let st = Sys.lstat(f)!
            check(r8[f]?.kind == .compressed, "\((f as NSString).lastPathComponent) сжат (\(r8[f]?.kind as Any) \(r8[f]?.detail ?? ""))")
            check(Sys.isCompressed(st), "\((f as NSString).lastPathComponent) флаг")
            check(Sys.xattrSnapshot(path: f) == fx[i], "\((f as NSString).lastPathComponent) свои xattrs")
            check(st.st_mode == fm0[i].st_mode, "\((f as NSString).lastPathComponent) права")
            check(Sys.sameTime(st.st_mtimespec, fm0[i].st_mtimespec), "\((f as NSString).lastPathComponent) mtime")
            check(FileOps.hash(path: f) == fh, "\((f as NSString).lastPathComponent) содержимое")
        }
        let ids = [fa, fb, fc].compactMap { Sys.cloneInfo($0) }
        check(ids.count == 3 && Set(ids.map(\.id)).count == 1 && ids[0].refcnt == 3, "снова одна семья из трёх")
        check(ids.allSatisfy { $0.privateSize == 0 }, "блоки общие (private 0)")
        check(Sys.lstat(d8 + "/ro")!.st_mode & 0o777 == 0o555, "права папки вернулись")
        chmod(d8 + "/ro", 0o755)
        // Семья с членом вне списка.
        let fd1 = d8 + "/d.json", fd2 = d8 + "/e.json", fd3 = base + "/outside.json"
        text(fd1, lines: 20000, seed: 9)
        clonefile(fd1, fd2, 0); clonefile(fd1, fd3, 0)
        let r8b = comp.compressFamily([fd1, fd2], o)
        check(r8b[fd1]?.reason == .cloneOutside, "неполная семья пропущена (\(r8b[fd1]?.kind as Any))")

        // 9. Большой файл: второй проход.
        section("второй проход")
        let s9 = base + "/big.txt"
        text(s9, lines: 250_000)
        let hs9 = FileOps.hash(path: s9)
        var o9 = o
        o9.keepLimit = 65536
        let r9 = comp.compress(s9, o9)
        check(r9.kind == .compressed && FileOps.hash(path: s9) == hs9, "сжат и читается (\(r9.kind) \(r9.detail ?? ""))")

        // 10. Распаковка.
        section("распаковка")
        let x10 = Sys.xattrSnapshot(path: a)
        let r10 = comp.decompress(a)
        let st10 = Sys.lstat(a)!
        check(r10.kind == .compressed && !Sys.isCompressed(st10), "распакован")
        check(FileOps.hash(path: a) == h0 && Sys.sameTime(st10.st_mtimespec, old) && Sys.xattrSnapshot(path: a) == x10,
              "содержимое, mtime и xattrs те же")

        // 11. Сбой посреди записи и восстановление по журналу.
        section("сбой и восстановление")
        let s11 = base + "/crash.txt"
        text(s11, lines: 40000)
        _ = Sys.setTimes(path: s11, atime: old, mtime: old)
        let hs11 = FileOps.hash(path: s11)
        comp.hook = { if $0 == "truncate" { throw Outcome.skip(.error) } }
        _ = comp.compress(s11, o)
        comp.hook = nil
        check(Sys.lstat(s11)!.st_size == 0, "файл обрезан, как при сбое")
        let n = journal.recoverAll(roots: [])
        let st11 = Sys.lstat(s11)!
        check(n == 1 && FileOps.hash(path: s11) == hs11 && !Sys.isCompressed(st11), "восстановлен из клон-копии")
        check(!Sys.hasXattr(path: s11, Sys.decmpfsName) && Sys.sameTime(st11.st_mtimespec, old), "без остатков, mtime тот же")
        comp.hook = { if $0 == "xattrs" { throw Outcome.skip(.error) } }
        _ = comp.compress(s11, o)
        comp.hook = nil
        check(!Sys.hasXattr(path: s11, Sys.decmpfsName) && !Sys.hasXattr(path: s11, Sys.forkName) && FileOps.hash(path: s11) == hs11,
              "отмена до обрезки ничего не оставляет")
        check((try? fm.contentsOfDirectory(atPath: journal.homeWork))?.isEmpty == true, "рабочая папка пуста")

        // 11а. Переезд с Tamp: папка старых файлов переезжает целиком, прерванная запись доделывается на новом месте.
        section("переезд с Tamp")
        let oldHome = URL(fileURLWithPath: base + "/Tamp"), newHome = URL(fileURLWithPath: base + "/Retamp")
        let oldComp = Compressor(journal: Journal(home: oldHome), openFiles: open)
        fm.createFile(atPath: oldHome.path + "/config.json", contents: Data("{}".utf8))
        fm.createFile(atPath: oldHome.path + "/tamp.log", contents: Data("строка\n".utf8))
        let s11a = base + "/crash-old.txt"
        text(s11a, lines: 40000)
        let hs11a = FileOps.hash(path: s11a)
        oldComp.hook = { if $0 == "truncate" { throw Outcome.skip(.error) } }
        _ = oldComp.compress(s11a, o)
        check(Sys.lstat(s11a)!.st_size == 0, "файл обрезан, как при сбое")
        check(OldTamp.adopt(from: oldHome, to: newHome, oldIsRunning: { true }) == .busy && fm.fileExists(atPath: oldHome.path),
              "пока старый Tamp работает, папка на месте")
        check(OldTamp.adopt(from: oldHome, to: newHome, oldIsRunning: { false }) == .moved && !fm.fileExists(atPath: oldHome.path),
              "папка переехала")
        check(fm.fileExists(atPath: newHome.path + "/config.json") && fm.fileExists(atPath: newHome.path + "/retamp.log"), "настройки и журнал на новом месте")
        let moved = Journal(home: newHome)
        check(moved.recoverAll(roots: []) == 1 && FileOps.hash(path: s11a) == hs11a, "прерванный файл восстановлен после переезда")
        check((try? fm.contentsOfDirectory(atPath: moved.homeWork))?.isEmpty == true, "рабочая папка пуста")
        try? fm.createDirectory(at: oldHome, withIntermediateDirectories: true)
        check(OldTamp.adopt(from: oldHome, to: newHome, oldIsRunning: { false }) == .notNeeded && fm.fileExists(atPath: newHome.path + "/config.json"),
              "второй раз не переезжает и ничего не затирает")

        // 12. Оценка ничего не пишет.
        section("оценка")
        let s12 = base + "/dry.txt"
        text(s12, lines: 10000)
        let st12 = Sys.lstat(s12)!
        var o12 = o
        o12.dryRun = true
        let r12 = comp.compress(s12, o12)
        check(r12.kind == .wouldCompress && r12.after < r12.before, "оценка: \(r12.before) → \(r12.after)")
        check(Sys.sameTime(Sys.lstat(s12)!.st_ctimespec, st12.st_ctimespec), "файл не тронут")

        // 13. Исключения: расширения, имена, папки на любом уровне и пути внутри папки.
        section("исключения")
        let ex = Excludes([.globalDefaults, ExcludeSet(extensions: ["log"], names: ["secret-*"], folders: ["Games/cache", "/top"])])
        let cases: [(String, Bool, Bool)] = [
            ("src/bin/Debug/app.dll", false, true), ("OBJ/x.json", false, true), ("deep/a/b/obj/y.o", false, true),
            ("bin", true, true), ("binary/data.json", false, false), ("notes/robin.txt", false, false),
            ("Games/cache/pak.bin", false, true), ("other/Games/cache/pak.bin", false, false),
            ("a/server.LOG", false, true), ("a/secret-key.txt", false, true), ("a/store.sqlite", false, true),
            ("a/store.sqlite-wal", false, true), ("a/x-wal", false, true), (".DS_Store", false, true),
            ("a/readme.md", false, false), ("a/.retamp-1.tmp", false, true), ("a/.tamp-1.tmp", false, true),
            ("top/x.json", false, true), ("a/top/x.json", false, false),
        ]
        for (path, isDir, want) in cases {
            check(ex.excludes(relativePath: path, isDir: isDir) == want, "\(path) → \(want ? "исключён" : "нет")")
        }
        let d13 = base + "/ex"
        for p in ["src", "src/bin/Debug", "src/obj"] { try? fm.createDirectory(atPath: d13 + "/" + p, withIntermediateDirectories: true) }
        text(d13 + "/src/a.json", lines: 100); text(d13 + "/src/bin/Debug/b.json", lines: 100); text(d13 + "/src/obj/c.json", lines: 100)
        text(d13 + "/src/d.log", lines: 100)
        var seen: [String: Bool] = [:]
        Walker.walk(d13, excludes: ex) { p, _, excluded in seen[(p as NSString).lastPathComponent] = excluded; return true }
        check(seen == ["a.json": false, "b.json": true, "c.json": true, "d.log": true], "обход помечает исключённые: \(seen)")
        let ro = Excludes([ExcludeSet(folders: ["ex"])])
        var rootSeen = 0
        Walker.walk(d13, excludes: ro) { _, _, excluded in if !excluded { rootSeen += 1 }; return true }
        check(rootSeen == 4, "сама наблюдаемая папка под своё имя не попадает")

        // 14. Файлы больше 5 ГБ и старый файл настроек.
        section("настройки")
        var o14 = o
        o14.maxFileSize = 1000
        check(comp.compress(d13 + "/src/a.json", o14).reason == .bigFile, "файл больше предела пропущен")
        let old14 = """
        {"folders":[{"algorithm":"lzfse","enabled":true,"excludes":[".DS_Store","*.sqlite","*.sqlite-wal","*.sqlite-shm","*-wal","*-shm","*.db","*.lock"],
        "id":"36A557C2-7F28-434D-A231-0F1E4AF5977F","largeFiles":true,"path":"/Users/x/Dev","rescan":604800,"settle":600},
        {"algorithm":"lzvn","enabled":false,"excludes":["*.mp3","node_modules","Games/cache"],"id":"46A557C2-7F28-434D-A231-0F1E4AF5977F",
        "largeFiles":false,"path":"/Users/x/B","rescan":0,"settle":60}],
        "parallel":3,"pauseDuringGames":true,"pauseOnBattery":false,"paused":false,"showMenuBarIcon":true}
        """
        if let s14 = try? JSONDecoder().decode(Settings.self, from: Data(old14.utf8)), s14.folders.count == 2 {
            let a14 = s14.folders[0], b14 = s14.folders[1]
            check(a14.enabled && a14.path == "/Users/x/Dev" && a14.excludes.isEmpty && a14.bigFiles == .global && a14.useGlobalExcludes,
                  "первая папка: включена, старые маски перешли в общие")
            check(b14.excludes == ExcludeSet(extensions: ["mp3"], names: ["node_modules"], folders: ["node_modules", "Games/cache"]) && b14.bigFiles == .no
                  && b14.settle == 60, "вторая папка: свои маски разложены, «большие файлы» выключены (\(b14.excludes))")
            check(a14.algorithm == .lzfse && b14.algorithm == .lzbitmap, "алгоритм: LZFSE остаётся, LZVN переходит на LZBITMAP")
            check(s14.parallel == 3 && !s14.pauseOnBattery && s14.globalExcludes == .globalDefaults && s14.compressBigFiles, "общие настройки на месте")
            check(!s14.allowsBigFiles(b14) && s14.allowsBigFiles(a14), "правило больших файлов по папкам")
            if let again = try? JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s14)) {
                check(again.folders == s14.folders && again.globalExcludes == s14.globalExcludes, "новый формат читается обратно")
            } else { check(false, "новый формат не читается") }
        } else { check(false, "старый файл настроек не прочитан") }
        let bare = try? JSONDecoder().decode(FolderConfig.self, from: Data(#"{"path":"/Users/x/C"}"#.utf8))
        check(bare?.algorithm == .lzfse, "папка из старых настроек без алгоритма остаётся на LZFSE")
        var fresh = FolderConfig(path: "/Users/x/D")
        check(fresh.algorithm == .lzbitmap, "новая папка получает LZBITMAP")
        let rules = Settings().rules(for: fresh)
        fresh.algorithm = .lzfse
        check(Settings().rules(for: fresh) == rules, "смена алгоритма не меняет правил обхода")

        // 15. Два языка: по умолчанию английский, запись журнала узнаётся на любом и показывается на выбранном.
        section("языки")
        let was = L10n.language
        check(Settings().language == .en && (try? JSONDecoder().decode(Settings.self, from: Data("{}".utf8)))?.language == .en, "без выбора — английский")
        let paths = ["/Users/x/a b/файл: 1.txt", "2.5 KB"]
        for kind in LogText.allCases {
            let n = (0..<4).filter { kind.pair.en.contains("{\($0)") }.count
            for (from, to) in [(Language.en, Language.ru), (.ru, .en)] {
                func args() -> [String] {
                    if kind == .paused { return [PauseReason.until("18:30").text] }
                    return (0..<n).map { kind.pair.en.contains("{\($0)s}") ? Bytes.text(1_250_000_000) : $0 == 0 ? paths[0] : "7" }
                }
                L10n.language = from; let line = kind.text(args())
                L10n.language = to; let want = kind.text(args())
                check(LogText.localized(line) == want, "\(line) → \(LogText.localized(line)), ждали \(want)")
            }
        }
        L10n.language = .en
        check(LogText.localized("обход /Users/x/Dev: сжато файлов 340569, сэкономлено 40,83 ГБ, 22 с") == "full check of /Users/x/Dev: 340569 files compressed, 40.83\u{a0}GB saved, 22 s", "старая запись: обход")
        check(LogText.localized("Tamp остановлен") == "Retamp stopped" && LogText.localized("пауза: идёт игра") == "paused: a game is running", "старое имя и причина паузы")
        check(LogText.localized("что-то незнакомое") == "что-то незнакомое", "незнакомая запись остаётся как есть")
        L10n.language = was

        o = Compressor.Options()
        try? fm.removeItem(atPath: base)
        out(failures == 0 ? "selftest ok" : "selftest: \(failures) ошибок")
        return failures == 0
    }
}
