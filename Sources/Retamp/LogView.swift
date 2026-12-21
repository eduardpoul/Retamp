import SwiftUI
import RetampCore

struct LogView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(model.recent.enumerated()), id: \.element.id) { i, l in
                    if i > 0 { Divider().opacity(0.5) }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(l.time).foregroundStyle(.secondary).monospacedDigit().frame(width: 76, alignment: .leading)
                        Text(l.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        Text(l.tag).font(.caption.weight(.semibold)).foregroundStyle(l.color)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
            .box()
            .padding(.horizontal, 28).padding(.vertical, 20)
        }
        .background { AmbientBackground().backgroundExtensionEffect() }
        .navigationTitle("Журнал")
        .navigationSubtitle(model.statusLine)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([model.service.paths.log])
                } label: { Label("Показать файл журнала", systemImage: "doc.text.magnifyingglass") }
                    .help("Показать файл журнала в Finder")
            }
        }
        .onAppear { model.refreshRecent(force: true) }
    }
}
