import SwiftUI
import TampCore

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
            Label("Обзор", systemImage: "square.grid.2x2").tag(AppModel.Page.overview)
            Label("Журнал", systemImage: "list.bullet").tag(AppModel.Page.log)
            Section {
                ForEach(model.folders) { f in
                    FolderRow(folder: f, color: model.color(f.id))
                        .tag(AppModel.Page.folder(f.id))
                        .contextMenu {
                            Button("Показать в Finder") { model.reveal(f.id) }
                            if f.config.enabled { Button("Проверить сейчас") { model.service.checkNow(f.id) } }
                            Divider()
                            Button("Убрать из Tamp…") { model.confirmRemove(f.id) }
                        }
                }
            } header: {
                HStack {
                    Text("Папки")
                    Spacer()
                    Button { model.addFolder() } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help("Добавить папку")
                        .accessibilityLabel("Добавить папку")
                }
            }
        }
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
                Text("новая").font(.caption2.weight(.semibold)).foregroundStyle(Palette.new)
            }
        }
    }
}

/// Кнопки панели инструментов — одна группа в стекле. Каждая есть и в меню «Папка».
struct MainToolbar: ToolbarContent {
    @ObservedObject var model: AppModel
    var folder: UUID?

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.service.checkNow(folder)
            } label: { Label("Проверить сейчас", systemImage: "arrow.clockwise") }
                .help("Проверить сейчас (⌘R)")
            Button {
                model.togglePause()
            } label: {
                Label(model.isPaused ? "Продолжить" : "Пауза", systemImage: model.isPaused ? "play.fill" : "pause.fill")
            }
            .help(model.isPaused ? "Продолжить" : "Пауза")
            Button {
                model.addFolder()
            } label: { Label("Добавить папку", systemImage: "plus") }
                .help("Добавить папку (⌘O)")
        }
    }
}
