import SwiftUI
import RetampCore

struct OverviewView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Hero()
                if !model.folders.isEmpty {
                    Text(tr("Folders", "Папки")).font(.title3.bold()).padding(.top, 30).padding(.bottom, 4)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 18) {
                            ForEach(model.folders) { f in FolderCard(folder: f) }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                    }
                    .padding(.horizontal, -14)
                    .scrollClipDisabled()
                }
                HStack(alignment: .top, spacing: 18) {
                    NowBox().frame(maxWidth: .infinity, alignment: .topLeading)
                    RecentBox().frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .padding(.top, 18)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 32)
        }
        .background { AmbientBackground().backgroundExtensionEffect() }
        .navigationTitle(tr("Overview", "Обзор"))
        .navigationSubtitle(model.statusLine)
        .toolbar { MainToolbar(model: model) }
    }
}

private struct Hero: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let saved = model.snap.totalSaved
        let (num, unit) = Fmt.split(saved)
        let enabled = model.folders.filter(\.config.enabled)
        let files = enabled.reduce(0) { $0 + $1.state.stats.compressedFiles }
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 28) { text(num, unit, enabled.count, files); Spacer(minLength: 0); Waffle().frame(width: 360) }
            VStack(alignment: .leading, spacing: 22) { text(num, unit, enabled.count, files); Waffle() }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 30)
        .box(radius: 22, fill: Palette.card)
        .shadow(color: .black.opacity(0.45), radius: 24, y: 20)
        .padding(.top, 6)
    }

    func text(_ num: String, _ unit: String, _ folders: Int, _ files: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("Saved on your disks", "Сэкономлено на дисках")).font(.headline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(num).font(.system(size: 64, weight: .bold)).monospacedDigit()
                Text(unit).font(.system(size: 32, weight: .semibold)).foregroundStyle(.secondary)
            }
            if folders == 0 {
                Text(tr("Add a folder. Retamp will estimate it and show how much space it can free.", "Добавьте папку: Retamp оценит её и покажет, сколько освободится.")).foregroundStyle(.secondary)
            } else {
                Text(tr("\(Fmt.folders(folders)) · \(Fmt.files(files)) compressed", "\(Fmt.folders(folders)) · \(Fmt.files(files)) сжато"))
                    .foregroundStyle(.secondary)
                if let f = model.folders.first(where: \.config.enabled) {
                    Text(tr("Changed files are compressed again after \(Fmt.duration(f.config.settle)) of quiet.", "Изменённые файлы сжимаются снова через \(Fmt.duration(f.config.settle)) покоя."))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// «Вафля»: один квадрат — фиксированный объём, цвет — папка.
private struct Waffle: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let enabled = model.folders.filter(\.config.enabled)
        let total = enabled.reduce(Int64(0)) { $0 + $1.state.stats.saved }
        let unit = Self.unit(for: total)
        let cells: [Int] = enabled.flatMap { f -> [Int] in
            let n = Int((Double(f.state.stats.saved) / Double(unit)).rounded())
            return Array(repeating: model.colorIndex(f.id), count: n)
        }
        VStack(alignment: .leading, spacing: 14) {
            let shown = cells.isEmpty ? Array(repeating: -1, count: 13) : cells
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 13), spacing: 5) {
                ForEach(shown.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(shown[i] < 0 ? Color.white.opacity(0.06) : Palette.folder(shown[i]))
                        .aspectRatio(1, contentMode: .fit)
                }
            }
            .accessibilityHidden(true)
            FlowLegend(items: enabled.map { ($0.config.name + " " + Fmt.split($0.state.stats.saved).0, model.color($0.id)) },
                       note: tr("1 square = \(Fmt.bytes(unit))", "1 квадрат = \(Fmt.bytes(unit))"))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tr("Saved per folder, one square is \(Fmt.bytes(unit))", "Сэкономлено по папкам, один квадрат — \(Fmt.bytes(unit))"))
    }

    /// Круглый объём квадрата, чтобы квадратов было не больше 65.
    static func unit(for total: Int64) -> Int64 {
        let steps: [Int64] = [1, 2, 5].flatMap { m in (5...13).map { m * Int64(pow(10, Double($0))) } }.sorted()
        return steps.first { total / $0 <= 65 } ?? 1_000_000_000_000
    }
}

private struct FlowLegend: View {
    let items: [(String, Color)]
    let note: String

    var body: some View {
        // Простой перенос по строкам через ViewThatFits не нужен: элементов мало.
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(it.1).frame(width: 9, height: 9)
                    Text(it.0)
                }
            }
            Text(note).foregroundStyle(.secondary)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

private struct FolderCard: View {
    @EnvironmentObject var model: AppModel
    let folder: Snapshot.Folder

    var body: some View {
        let idx = model.colorIndex(folder.id)
        let enabled = folder.config.enabled
        Button {
            model.page = .folder(folder.id)
            if !enabled { model.estimateFor = folder.id }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(enabled ? Palette.cardGradient(idx) : LinearGradient(colors: [Color(hex: 0x2c2c32), Color(hex: 0x1d1d22)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    if !enabled {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).foregroundStyle(.white.opacity(0.3))
                    }
                    Image(systemName: "folder").font(.system(size: 22)).foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(16)
                    Text(stateText).font(.caption.weight(.semibold)).foregroundStyle(stateColor)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.45)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(12)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(big).font(.system(size: 30, weight: .bold)).monospacedDigit()
                        Text(under).font(.caption).foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                    }
                    .padding(16)
                }
                .frame(width: 272, height: 153)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                Text(folder.config.name).font(.body.weight(.semibold)).padding(.top, 9).lineLimit(1)
                Text(folder.config.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(width: 272, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(LiftButtonStyle())
    }

    var stateText: String {
        if let b = folder.busy { return b == .estimate ? tr("Estimating…", "Оценка…") : b == .compress ? tr("Checking…", "Обход…") : tr("Decompressing…", "Распаковка…") }
        if !folder.config.enabled { return folder.state.stats.compressedFiles > 0 ? tr("Not Watching", "Не следит") : tr("New", "Новая") }
        return tr("Watching", "Следит")
    }

    var stateColor: Color { folder.config.enabled ? Palette.ok : Palette.new }

    var waiting: Int { folder.state.stats.skipped[SkipReason.recent.rawValue] ?? 0 }

    var big: String {
        if folder.config.enabled, folder.state.stats.saved == 0, waiting > 0 { return tr("Waiting", "Ждёт") }
        if folder.config.enabled { return "−" + Fmt.bytes(folder.state.stats.saved) }
        if let e = folder.state.estimate { return "≈ −" + Fmt.bytes(e.saving) }
        return "…"
    }

    var under: String {
        let s = folder.state.stats
        if folder.config.enabled, s.saved == 0, waiting > 0 { return tr("\(Fmt.files(waiting)) waiting after a change", "\(Fmt.files(waiting)) ждут паузы после изменения") }
        if folder.config.enabled { return "\(Fmt.bytes(s.physical + s.saved)) → \(Fmt.bytes(s.physical)) · \(Fmt.files(s.compressedFiles))" }
        if let e = folder.state.estimate { return tr("estimate: \(Fmt.bytes(e.physical)) → \(Fmt.bytes(e.expected))", "оценка: \(Fmt.bytes(e.physical)) → \(Fmt.bytes(e.expected))") }
        return tr("being estimated", "оценивается")
    }
}

private struct NowBox: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Now", "Сейчас")).font(.title3.bold())
            VStack(alignment: .leading, spacing: 4) {
                switch model.snap.state {
                case .paused(let why):
                    Label(tr("Paused: \(why.text)", "Пауза: \(why.text)"), systemImage: "pause.circle").font(.body.weight(.semibold))
                    Text(tr("Changed files waiting: \(model.snap.pending)", "Изменённые файлы подождут: \(model.snap.pending)")).foregroundStyle(.secondary)
                case .working:
                    HStack {
                        Text(model.snap.activity ?? tr("Working", "Работает")).font(.body.weight(.semibold))
                        Spacer()
                        if model.snap.total > 0 {
                            Text(tr("\(model.snap.done) of \(model.snap.total)", "\(model.snap.done) из \(model.snap.total)")).foregroundStyle(.secondary).monospacedDigit()
                        } else if model.snap.done > 0 {
                            Text(Fmt.files(model.snap.done)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    if model.snap.total > 0 {
                        ProgressView(value: Double(model.snap.done), total: Double(max(model.snap.total, 1))).padding(.top, 8)
                    } else {
                        ProgressView().progressViewStyle(.linear).padding(.top, 8)
                    }
                case .idle:
                    Text(model.snap.pending > 0 ? tr("Waiting after a change: \(Fmt.files(model.snap.pending))", "Ждут паузы после изменения: \(Fmt.files(model.snap.pending))") : tr("Everything is compressed", "Всё сжато"))
                        .font(.body.weight(.semibold))
                }
                if let next = model.snap.nextScan {
                    Label(tr("Full check of \(next.name): \(Fmt.weekdayTime(next.date))", "Полный обход \(next.name) — \(Fmt.weekdayTime(next.date))"), systemImage: "clock")
                        .foregroundStyle(.secondary).padding(.top, 10)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .box()
        }
    }
}

private struct RecentBox: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("Recent", "Недавно")).font(.title3.bold())
            VStack(spacing: 0) {
                let lines = Array(model.recent.prefix(5))
                if lines.isEmpty {
                    Text(tr("Nothing yet", "Пока ничего")).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }
                ForEach(Array(lines.enumerated()), id: \.element.id) { i, l in
                    if i > 0 { Divider().opacity(0.5) }
                    HStack(spacing: 12) {
                        Text(l.time).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize().frame(minWidth: 44, alignment: .leading)
                        Text(l.text).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(l.tag).font(.caption.weight(.semibold)).foregroundStyle(l.color)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                }
            }
            .box()
        }
    }
}
