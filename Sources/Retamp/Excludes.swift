import AppKit
import SwiftUI
import RetampCore

/// Раскладка с переносом: плашки идут в строку и переносятся на следующую.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(subviews, width: b.width)
        for (i, p) in r.points.enumerated() {
            subviews[i].place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), anchor: .topLeading, proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, points: [CGPoint]) {
        var pts: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            pts.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            row = max(row, s.height)
            maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: min(maxX, width), height: y + row), pts)
    }
}

/// Плашка исключения; с `remove` — с крестиком.
struct ExcludeChip: View {
    let text: String
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Text(text).font(.caption.monospaced())
            if let remove {
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(tr("Remove \(text)", "Убрать \(text)"))
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(Capsule().fill(.primary.opacity(0.1)))
    }
}

/// Текст, введённый в поля, но ещё не добавленный: «Сохранить» забирает и его.
struct ExcludeInputs {
    var ext = "", name = "", folder = ""

    static func add(_ input: String, to items: inout [String], normalize: (String) -> String?) {
        for piece in input.split(whereSeparator: { ",;\n".contains($0) }) {
            if let n = normalize(String(piece)), !items.contains(where: { $0.lowercased() == n.lowercased() }) { items.append(n) }
        }
    }

    mutating func commit(into set: inout ExcludeSet) {
        Self.add(ext, to: &set.extensions, normalize: ExcludeSet.normalizeExtension)
        Self.add(name, to: &set.names, normalize: ExcludeSet.normalizeName)
        Self.add(folder, to: &set.folders, normalize: ExcludeSet.normalizeFolder)
        self = ExcludeInputs()
    }
}

/// Редактор исключений: три списка — расширения, имена файлов, папки.
struct ExcludeEditor: View {
    @Binding var set: ExcludeSet
    @Binding var inputs: ExcludeInputs
    /// Наблюдаемая папка — тогда папку можно выбрать в окне и записать путём внутри неё.
    var root: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ExcludeGroup(title: tr("Extensions", "Расширения"), hint: tr("without the dot, for example mp4, log", "без точки, например mp4, log"), items: $set.extensions, input: $inputs.ext,
                         normalize: ExcludeSet.normalizeExtension)
            ExcludeGroup(title: tr("File names", "Имена файлов"), hint: tr("an exact name or a mask, for example .DS_Store, *-wal", "точное имя или маска, например .DS_Store, *-wal"), items: $set.names, input: $inputs.name,
                         normalize: ExcludeSet.normalizeName)
            ExcludeGroup(title: tr("Folders", "Папки"), hint: root == nil ? tr("a folder name at any level, for example bin, obj", "имя папки на любом уровне, например bin, obj") : tr("a name at any level (bin), a path inside the folder (Games/cache), or /cache for the top level only", "имя на любом уровне (bin), путь внутри папки (Games/cache), /cache — только наверху"),
                         items: $set.folders, input: $inputs.folder, normalize: ExcludeSet.normalizeFolder, root: root)
        }
    }
}

private struct ExcludeGroup: View {
    let title: String
    let hint: String
    @Binding var items: [String]
    @Binding var input: String
    let normalize: (String) -> String?
    var root: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.semibold))
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
            if !items.isEmpty {
                FlowLayout {
                    ForEach(items, id: \.self) { it in
                        ExcludeChip(text: it) { items.removeAll { $0 == it } }
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("", text: $input, prompt: Text(tr("Add one or several, separated by commas", "Добавить, можно несколько через запятую")))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button(tr("Add", "Добавить"), action: add).disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
                if root != nil { Button(tr("Choose…", "Выбрать…"), action: pick) }
            }
        }
    }

    private func add() {
        ExcludeInputs.add(input, to: &items, normalize: normalize)
        input = ""
    }

    private func pick() {
        guard let root else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: root)
        panel.prompt = tr("Exclude", "Исключить")
        panel.message = tr("Choose folders inside \((root as NSString).lastPathComponent) that Retamp should not compress.", "Выберите папки внутри \((root as NSString).lastPathComponent), которые Retamp не должен сжимать.")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let path = url.path
            guard path.hasPrefix(root + "/") else { NSSound.beep(); continue }
            let rel = String(path.dropFirst(root.count + 1))
            // Выбранная папка — именно эта: на верхнем уровне пишем «/имя», чтобы не задеть одноимённые глубже.
            let entry = rel.contains("/") ? rel : "/" + rel
            if !items.contains(entry) { items.append(entry) }
        }
    }
}

/// Лист исключений папки: применять ли общие и свои списки.
struct ExcludesSheet: View {
    @Environment(\.dismiss) var dismiss
    @State private var draft: FolderConfig
    @State private var inputs = ExcludeInputs()
    let global: ExcludeSet
    let save: (FolderConfig) -> Void

    init(folder: FolderConfig, global: ExcludeSet, save: @escaping (FolderConfig) -> Void) {
        _draft = State(initialValue: folder)
        self.global = global
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("Exclusions for “\((draft.path as NSString).lastPathComponent)”", "Исключения папки «\((draft.path as NSString).lastPathComponent)»")).font(.title3.bold())
            Text(tr("Retamp does not compress these files. The ones already compressed stay that way.", "Эти файлы Retamp не сжимает. Уже сжатые остаются сжатыми.")).font(.callout).foregroundStyle(.secondary).padding(.top, 2)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(tr("Apply the shared exclusions too", "Применять и общие исключения"), isOn: $draft.useGlobalExcludes)
                            .toggleStyle(.switch).controlSize(.mini)
                        GlobalSummary(set: global).opacity(draft.useGlobalExcludes ? 1 : 0.4)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .box(radius: 12)
                    ExcludeEditor(set: $draft.excludes, inputs: $inputs, root: draft.path)
                }
                .padding(.vertical, 16)
            }
            .frame(maxHeight: 460)
            HStack {
                Button(tr("Clear Own", "Очистить свои")) { draft.excludes = ExcludeSet() }.disabled(draft.excludes.isEmpty)
                Spacer()
                Button(tr("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("Save", "Сохранить")) { inputs.commit(into: &draft.excludes); save(draft); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 560)
    }
}

/// Общие исключения одной строкой: «Папки: bin, obj… · Расширения: sqlite…».
struct GlobalSummary: View {
    let set: ExcludeSet

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            line(tr("Folders", "Папки"), set.folders)
            line(tr("Extensions", "Расширения"), set.extensions)
            line(tr("Names", "Имена"), set.names)
            if set.isEmpty { Text(tr("No shared exclusions", "Общих исключений нет")).font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder func line(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            Text("\(title): ").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                + Text(items.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }
}

/// Вкладка «Правила» общих настроек: большие файлы и исключения для всех папок.
struct RulesPane: View {
    @ObservedObject var store: SettingsStore
    @State private var inputs = ExcludeInputs()

    var body: some View {
        Form {
            Section(tr("Large files", "Большие файлы")) {
                Toggle(isOn: Binding(get: { store.settings.compressBigFiles }, set: { v in store.set { $0.compressBigFiles = v } })) {
                    Text(tr("Compress files over 5 GB", "Сжимать файлы больше 5 ГБ"))
                    Text(tr("Large files are compressed in two passes and read from disk more slowly. Each folder can have its own setting.", "Большие файлы сжимаются в два прохода и читаются с диска медленнее. У каждой папки можно решить иначе."))
                }
            }
            Section(tr("Exclusions for all folders", "Исключения для всех папок")) {
                ExcludeEditor(set: Binding(get: { store.settings.globalExcludes }, set: { v in store.set { $0.globalExcludes = v } }), inputs: $inputs)
                    .padding(.vertical, 4)
                HStack {
                    Text(tr("Retamp checks the folders again a few seconds after a change.", "Через несколько секунд после изменения Retamp заново пройдёт папки."))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(tr("Defaults", "По умолчанию")) { store.set { $0.globalExcludes = .globalDefaults } }
                        .disabled(store.settings.globalExcludes == .globalDefaults)
                }
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .frame(width: 520, height: 600)
    }
}
