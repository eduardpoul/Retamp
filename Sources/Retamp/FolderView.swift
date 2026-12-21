import SwiftUI
import RetampCore

struct FolderView: View {
    @EnvironmentObject var model: AppModel
    let id: UUID
    @State private var editingExcludes = false

    var body: some View {
        if let f = model.folder(id) {
            content(f)
        }
    }

    func content(_ f: Snapshot.Folder) -> some View {
        let color = model.color(id)
        let s = f.state.stats
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header(f)
                if f.config.enabled || s.compressedFiles > 0 {
                    stats(s)
                } else {
                    newFolderBox(f)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: 22, alignment: .top)], alignment: .leading, spacing: 22) {
                    rules(f)
                    skipped(f)
                }
                .padding(.top, 28)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 32)
        }
        .background { AmbientBackground(tint: color, second: color.opacity(0.6)).backgroundExtensionEffect() }
        .id(id)
        .navigationTitle(f.config.name)
        .navigationSubtitle(f.config.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
        .toolbar { MainToolbar(model: model, folder: id) }
        .sheet(isPresented: $editingExcludes) {
            ExcludesSheet(folder: f.config, global: model.snap.settings.globalExcludes) { model.service.update($0) }
        }
    }

    // MARK: Шапка

    func header(_ f: Snapshot.Folder) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(volumeLine(f.config.path)).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
            Text((f.config.path as NSString).lastPathComponent).font(.system(size: 44, weight: .heavy)).padding(.top, 4)
            Text(f.config.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                .foregroundStyle(.white.opacity(0.8)).padding(.top, 4).textSelection(.enabled)
            HStack(spacing: 8) {
                chip {
                    Circle().fill(f.config.enabled ? Palette.ok : Palette.new).frame(width: 8, height: 8)
                    Text(f.busy.map { $0 == .estimate ? tr("Estimating…", "Оценка…") : $0 == .compress ? tr("Checking…", "Обход…") : tr("Decompressing…", "Распаковка…") } ?? (f.config.enabled ? tr("Watching", "Следит") : tr("Not Watching", "Не следит")))
                }
                chip { Text(f.config.algorithm.title) }
                if f.config.enabled {
                    chip { Text(tr("Again after \(Fmt.duration(f.config.settle)) of quiet", "Снова через \(Fmt.duration(f.config.settle)) покоя")) }
                    chip { Text(f.config.rescan == 0 ? tr("Full check by hand", "Полный обход вручную") : tr("Full check: \(Fmt.rescan(f.config.rescan).lowercased())", "Полный обход: \(Fmt.rescan(f.config.rescan).lowercased())")) }
                }
            }
            .padding(.top, 16)
            HStack(spacing: 10) {
                if f.config.enabled {
                    let phase = model.checkPhase(id)
                    Button { model.check(id) } label: {
                        HStack(spacing: 7) {
                            if phase != .idle { CheckIcon(phase: phase) }
                            Text(phase.title)
                        }
                        .frame(minWidth: 128)
                    }
                    .buttonStyle(.borderedProminent)
                    .allowsHitTesting(phase != .running)
                } else {
                    Button(tr("Compress and Watch…", "Сжать и следить…")) { model.estimateFor = id }.buttonStyle(.borderedProminent)
                }
                Button(tr("Show in Finder", "Показать в Finder")) { model.reveal(id) }.buttonStyle(.bordered)
                Menu {
                    Button(tr("Estimate Again", "Оценить заново")) { model.service.estimate(id) }
                    if f.config.enabled {
                        Button(tr("Stop Watching", "Остановить наблюдение")) {
                            var c = f.config; c.enabled = false; model.service.update(c)
                        }
                    }
                    Divider()
                    Button(tr("Decompress Folder…", "Распаковать папку…")) { model.confirmDecompress(id) }
                    Button(tr("Remove from Retamp…", "Убрать из Retamp…")) { model.confirmRemove(id) }
                } label: { Image(systemName: "ellipsis").frame(width: 20, height: 20) }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .fixedSize()
                    .accessibilityLabel(tr("More", "Ещё"))
            }
            .controlSize(.large)
            .padding(.top, 20)
        }
        .padding(.top, 96)
    }

    func chip<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 7) { c() }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 11).padding(.vertical, 5)
            .background(Capsule().fill(.white.opacity(0.12)))
    }

    func volumeLine(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        let v = try? url.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeIsInternalKey])
        var name = v?.volumeLocalizedName ?? tr("Disk", "Диск")
        if name.hasSuffix(" - Data") { name = String(name.dropLast(7)) }
        if name.hasSuffix(" — данные") { name = String(name.dropLast(9)) }
        let fs = (Sys.fsType(path) ?? "").uppercased()
        return [name, (v?.volumeIsInternal ?? true) ? nil : tr("external disk", "внешний диск"), fs].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Итоги

    func stats(_ s: FolderStats) -> some View {
        // «Было» — сколько папка занимала бы без сжатия.
        let was = s.physical + s.saved
        let pct = was > 0 ? Int((Double(s.saved) / Double(was) * 100).rounded()) : 0
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], spacing: 14) {
            tile(tr("Before", "Было"), Fmt.split(was))
            tile(tr("Now takes", "Занимает"), Fmt.split(s.physical))
            tile(tr("Saved", "Сэкономлено"), Fmt.split(s.saved), extra: tr("· \(pct)%", "· \(pct) %"), color: Palette.ok)
            tile(tr("Files compressed", "Сжато файлов"), (Fmt.count(s.compressedFiles), ""))
        }
        .padding(.top, 26)
    }

    func tile(_ title: String, _ v: (String, String), extra: String = "", color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(v.0).font(.system(size: 30, weight: .bold)).monospacedDigit()
                Text("\(v.1) \(extra)").font(.system(size: 16, weight: .semibold)).foregroundStyle(color == .primary ? .secondary : color)
            }
            .foregroundStyle(color)
        }
        .padding(.horizontal, 18).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .box(radius: 16, fill: Palette.card)
    }

    func newFolderBox(_ f: Snapshot.Folder) -> some View {
        HStack(spacing: 14) {
            if f.busy == .estimate {
                ProgressView().controlSize(.small)
                Text(tr("Estimating: Retamp compresses files in memory and writes nothing…", "Оценка: Retamp сжимает файлы в памяти и ничего не записывает…"))
            } else if let e = f.state.estimate {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.ok)
                Text(tr("Estimate: \(Fmt.bytes(e.physical)) → ≈ \(Fmt.bytes(e.expected)), frees ≈ \(Fmt.bytes(e.saving))", "Оценка: \(Fmt.bytes(e.physical)) → ≈ \(Fmt.bytes(e.expected)), освободится ≈ \(Fmt.bytes(e.saving))"))
                Spacer()
                Button(tr("Details…", "Подробнее…")) { model.estimateFor = id }
            } else {
                Text(tr("The folder has not been estimated yet.", "Папка ещё не оценена."))
                Spacer()
                Button(tr("Estimate", "Оценить")) { model.service.estimate(id) }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .box(radius: 16, fill: Palette.card)
        .padding(.top, 26)
    }

    // MARK: Правила

    func rules(_ f: Snapshot.Folder) -> some View {
        var c = f.config
        func save(_ change: (inout FolderConfig) -> Void) { change(&c); model.service.update(c) }
        return VStack(alignment: .leading, spacing: 8) {
            Text(tr("Rules", "Правила")).font(.headline).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                FormRow(title: tr("Compress again after", "Сжимать снова через"), note: tr("since the last change to the file", "после последнего изменения файла")) {
                    Picker("", selection: Binding(get: { f.config.settle }, set: { v in save { $0.settle = v } })) {
                        ForEach(Fmt.settleChoices, id: \.self) { Text(Fmt.settle($0)).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                Divider()
                FormRow(title: tr("Full check", "Полный обход"), note: tr("finds what the watching missed", "находит то, что пропустило наблюдение")) {
                    Picker("", selection: Binding(get: { Fmt.rescanChoices.contains(f.config.rescan) ? f.config.rescan : 7 * 86400 }, set: { v in save { $0.rescan = v } })) {
                        ForEach(Fmt.rescanChoices, id: \.self) { Text(Fmt.rescan($0)).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                Divider()
                FormRow(title: tr("Algorithm", "Алгоритм"), note: tr("LZBITMAP reads faster, LZFSE compresses more", "LZBITMAP читается быстрее, LZFSE сжимает сильнее")) {
                    Picker("", selection: Binding(get: { f.config.algorithm }, set: { v in save { $0.algorithm = v } })) {
                        ForEach(Algorithm.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                Divider()
                FormRow(title: tr("Files over 5 GB", "Файлы больше 5 ГБ"), note: tr("compressed in two passes, slower to read", "сжимаются в два прохода, читаются медленнее")) {
                    Picker("", selection: Binding(get: { f.config.bigFiles }, set: { v in save { $0.bigFiles = v } })) {
                        Text(model.snap.settings.compressBigFiles ? tr("As in Settings: compress", "Как в общих: сжимать") : tr("As in Settings: skip", "Как в общих: не сжимать")).tag(BigFilesRule.global)
                        Text(tr("Compress", "Сжимать")).tag(BigFilesRule.yes)
                        Text(tr("Skip", "Не сжимать")).tag(BigFilesRule.no)
                    }
                    .labelsHidden().fixedSize()
                }
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(tr("Exclusions", "Исключения"))
                        Spacer()
                        Button(tr("Edit…", "Изменить…")) { editingExcludes = true }.controlSize(.small)
                    }
                    if f.config.excludes.isEmpty {
                        Text(tr("No exclusions of its own", "Своих исключений нет")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        chips(tr("Folders", "Папки"), f.config.excludes.folders)
                        chips(tr("Extensions", "Расширения"), f.config.excludes.extensions)
                        chips(tr("Names", "Имена"), f.config.excludes.names)
                    }
                    if f.config.useGlobalExcludes {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(tr("Shared, from Retamp settings", "Общие, из настроек Retamp")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            GlobalSummary(set: model.snap.settings.globalExcludes)
                        }
                    } else {
                        Text(tr("Shared exclusions do not apply here", "Общие исключения здесь не применяются")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .box()
        }
    }

    @ViewBuilder func chips(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                FlowLayout { ForEach(items, id: \.self) { ExcludeChip(text: $0) } }
            }
        }
    }

    // MARK: Пропущенное

    func skipped(_ f: Snapshot.Folder) -> some View {
        let s = f.state.stats
        let order: [SkipReason] = [.recent, .excluded, .bigFile, .incompressible, .compressedType, .cooldown, .open, .cloneOutside, .immutable, .permission, .forkTooLarge, .resourceFork, .changed, .error]
        let rows = order.filter { (s.skipped[$0.rawValue] ?? 0) > 0 }
        return VStack(alignment: .leading, spacing: 8) {
            Text(tr("Not compressed, and why", "Не сжато и почему")).font(.headline).foregroundStyle(.secondary).padding(.leading, 4)
            VStack(spacing: 0) {
                if rows.isEmpty {
                    FormRow(title: f.state.lastFullScan == nil ? tr("Not checked yet", "Ещё не проверено") : tr("Everything compressible is compressed", "Всё сжимаемое сжато"), note: nil) { EmptyView() }
                }
                ForEach(Array(rows.enumerated()), id: \.element) { i, r in
                    if i > 0 { Divider() }
                    HStack(spacing: 12) {
                        Image(systemName: icon(r)).font(.system(size: 13, weight: .bold)).foregroundStyle(tint(r))
                            .frame(width: 28, height: 28).background(Circle().fill(tint(r).opacity(0.18)))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title(r))
                            Text(note(r, s)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Text(Fmt.files(s.skipped[r.rawValue] ?? 0)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                }
            }
            .box()
            Label(readNote(f.config.algorithm), systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(Color(hex: 0xa9d1ff))
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.info.opacity(0.14)))
                .padding(.top, 4)
        }
    }

    func readNote(_ a: Algorithm) -> String {
        tr("\(a.title) files read from disk more slowly: \(a == .lzfse ? "1–1.3" : "3.5–4") GB/s instead of 10–14. You will not notice it with code and data, but you will with games that have large archives.",
           "Файлы в \(a.title) читаются с диска медленнее: \(a == .lzfse ? "1–1,3" : "3,5–4") ГБ/с вместо 10–14. Для кода и данных незаметно, для игр с большими архивами — заметно.")
    }

    func title(_ r: SkipReason) -> String {
        switch r {
        case .incompressible: tr("Not compressible", "Не сжимаются")
        case .compressedType: tr("Already compressed formats", "Уже сжатые форматы")
        case .cooldown: tr("Change often", "Часто меняются")
        case .recent: tr("Changed recently", "Изменены недавно")
        case .excluded: tr("Excluded", "В исключениях")
        case .bigFile: tr("Over 5 GB", "Больше 5 ГБ")
        case .open: tr("Open in apps", "Открыты программами")
        case .cloneOutside: tr("Clones with copies outside the folder", "Клоны с копиями вне папки")
        case .immutable: tr("Locked with the uchg flag", "Защищены флагом uchg")
        default: r.title.prefix(1).uppercased() + r.title.dropFirst()
        }
    }

    func note(_ r: SkipReason, _ s: FolderStats) -> String {
        let ex = (s.skippedExamples[r.rawValue] ?? []).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        switch r {
        case .incompressible: return ex.isEmpty ? tr("would still take over 95%", "сжатое больше 95 %") : tr("\(ex): would still take over 95%", "\(ex) — сжатое больше 95 %")
        case .compressedType: return tr("jpg, mp4, zip and the like", "jpg, mp4, zip и подобные")
        case .cooldown: return ex.isEmpty ? tr("the wait grows while the file keeps changing", "пауза растёт, пока файл меняется") : tr("\(ex): the wait grows while the file keeps changing", "\(ex) — пауза растёт, пока файл меняется")
        case .open: return tr("checked again in 10 minutes", "проверка ещё раз через 10 минут")
        case .recent: let wait = Fmt.duration(model.folder(id)?.config.settle ?? 600)
            return tr("compressed after \(wait) of quiet", "сожмутся после паузы в \(wait)")
        case .cloneOutside: return tr("compressing one copy would take more space", "сжатие одной копии увеличило бы занятое место")
        case .excluded: return tr("its own and shared exclusions", "свои и общие исключения")
        case .bigFile: return tr("the rule for large files", "правило для больших файлов")
        case .immutable: return ex.isEmpty ? tr("these files are left alone", "файлы не трогаются") : ex
        default: return ex
        }
    }

    func icon(_ r: SkipReason) -> String {
        switch r {
        case .incompressible, .compressedType: "equal"
        case .cooldown: "arrow.triangle.2.circlepath"
        case .recent: "clock"
        case .excluded: "nosign"
        case .bigFile: "shippingbox"
        case .open: "app.badge"
        case .cloneOutside: "square.on.square"
        case .immutable: "lock"
        case .error: "exclamationmark"
        default: "minus"
        }
    }

    func tint(_ r: SkipReason) -> Color {
        switch r {
        case .cooldown: Palette.new
        case .recent: Palette.info
        case .open: Color(hex: 0x7d7aff)
        case .cloneOutside: Color(hex: 0xda8fff)
        case .error: Color(hex: 0xff6961)
        default: .secondary
        }
    }
}
