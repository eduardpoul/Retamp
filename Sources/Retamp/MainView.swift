import SwiftUI
import RetampCore

/// Главное окно: боковая панель (стекло) и содержимое на тёмном фоне.
struct MainView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 300)
        } detail: {
            switch model.page ?? .overview {
            case .overview: OverviewView()
            case .log: LogView()
            case .folder(let id):
                if model.folder(id) != nil { FolderView(id: id) } else { OverviewView() }
            }
        }
        .id(model.language)
        .preferredColorScheme(.dark)
        .sheet(item: Binding(get: { model.estimateFor.map(SheetID.init) }, set: { model.estimateFor = $0?.id })) { s in
            EstimateSheet(id: s.id)
                .environmentObject(model)
        }
    }

    struct SheetID: Identifiable { let id: UUID }
}

struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.page) {
            Label(tr("Overview", "Обзор"), systemImage: "square.grid.2x2").tag(AppModel.Page.overview)
            Label(tr("Log", "Журнал"), systemImage: "list.bullet").tag(AppModel.Page.log)
            Section {
                ForEach(model.folders) { f in
                    FolderRow(folder: f, color: model.color(f.id))
                        .tag(AppModel.Page.folder(f.id))
                        .contextMenu {
                            Button(tr("Show in Finder", "Показать в Finder")) { model.reveal(f.id) }
                            if f.config.enabled { Button(tr("Check Now", "Проверить сейчас")) { model.check(f.id) } }
                            Divider()
                            Button(tr("Remove from Retamp…", "Убрать из Retamp…")) { model.confirmRemove(f.id) }
                        }
                }
            } header: {
                HStack {
                    Text(tr("Folders", "Папки"))
                    Spacer()
                    Button { model.addFolder() } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help(tr("Add Folder", "Добавить папку"))
                        .accessibilityLabel(tr("Add Folder", "Добавить папку"))
                }
            }
        }
        .safeAreaBar(edge: .bottom) { SettingsButton() }
    }
}

/// «Настройки» внизу боковой панели: открывает то же окно, что ⌘, и пункт в меню Retamp.
struct SettingsButton: View {
    @State private var hover = false

    var body: some View {
        Button { (NSApp.delegate as? AppDelegate)?.showSettings() } label: {
            Label(tr("Settings", "Настройки"), systemImage: "gearshape")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11.5).padding(.vertical, 7)
                .background(.primary.opacity(hover ? 0.08 : 0), in: .rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(tr("Settings (⌘,)", "Настройки (⌘,)"))
        .padding(.horizontal, 10).padding(.bottom, 10)
    }
}

struct FolderRow: View {
    let folder: Snapshot.Folder
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Label {
                Text(folder.config.name).lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: folder.config.enabled ? "folder" : "folder.badge.questionmark")
                    .foregroundStyle(folder.config.enabled ? color : .secondary)
            }
            Spacer(minLength: 4)
            if folder.busy != nil {
                ProgressView().controlSize(.mini)
            } else if folder.config.enabled {
                Text(Fmt.bytes(folder.state.stats.saved)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            } else {
                Text(tr("new", "новая")).font(.caption2.weight(.semibold)).foregroundStyle(Palette.new)
            }
        }
    }
}

/// Значок проверки: стрелка крутится, пока идёт обход, часы — ждёт конца паузы, галочка — готово.
struct CheckIcon: View {
    let phase: AppModel.CheckPhase

    var body: some View {
        // Отдельные ветки: иначе вращение переходит и на галочку.
        if phase == .running {
            Image(systemName: phase.symbol).symbolEffect(.rotate, options: .repeat(.continuous))
        } else {
            Image(systemName: phase.symbol).id(phase)
        }
    }
}

/// Кнопки панели инструментов — одна группа в стекле. Каждая есть и в меню «Папка».
struct MainToolbar: ToolbarContent {
    @ObservedObject var model: AppModel
    var folder: UUID?

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            let phase = model.checkPhase(folder)
            Button {
                model.check(folder)
            } label: {
                Label { Text(phase.title) } icon: { CheckIcon(phase: phase) }
            }
            .help(phase == .idle ? tr("Check Now (⌘R)", "Проверить сейчас (⌘R)") : phase == .running && model.snap.done > 0 ? tr("Checking: \(Fmt.files(model.snap.done))", "Проверяет: \(Fmt.files(model.snap.done))") : phase.title)
            Button {
                model.togglePause()
            } label: {
                Label(model.isPaused ? tr("Resume", "Продолжить") : tr("Pause", "Пауза"), systemImage: model.isPaused ? "play.fill" : "pause.fill")
            }
            .help(model.isPaused ? tr("Resume", "Продолжить") : tr("Pause", "Пауза"))
            Button {
                model.addFolder()
            } label: { Label(tr("Add Folder", "Добавить папку"), systemImage: "plus") }
                .help(tr("Add Folder (⌘O)", "Добавить папку (⌘O)"))
        }
    }
}
