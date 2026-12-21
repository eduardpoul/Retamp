import SwiftUI
import RetampCore

/// Лист «Сжать папку?»: итог оценки без записи на диск и решение.
struct EstimateSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let id: UUID
    @State private var watch = true

    var body: some View {
        if let f = model.folder(id) {
            content(f)
        } else {
            Color.clear.frame(width: 1, height: 1).onAppear { dismiss() }
        }
    }

    func content(_ f: Snapshot.Folder) -> some View {
        let e = f.state.estimate
        let estimating = f.busy == .estimate || (e == nil && f.busy == nil)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "folder").font(.system(size: 24)).foregroundStyle(.white.opacity(0.85))
                    .frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x24242a)))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).foregroundStyle(.white.opacity(0.3)))
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr("Compress \(f.config.name)?", "Сжать папку \(f.config.name)?")).font(.title3.bold())
                    Text(f.config.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                if estimating {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(tr("Estimating…", "Оценка…")) }
                        .font(.caption.weight(.semibold))
                } else {
                    Label(tr("Estimate ready", "Оценка готова"), systemImage: "checkmark")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color(hex: 0x4ade80))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Palette.ok.opacity(0.16)))
                }
            }

            if let e, !estimating {
                summary(e)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ProgressView().progressViewStyle(.linear)
                    Text(f.busy == .estimate && model.snap.done > 0 ? tr("Looked at: \(Fmt.files(model.snap.done))", "Просмотрено: \(Fmt.files(model.snap.done))") : tr("Retamp compresses each file in memory and throws the result away. Nothing is written to disk.", "Retamp сжимает каждый файл в памяти и отбрасывает результат — на диск ничего не пишется."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                .padding(.top, 26)
            }

            Toggle(isOn: $watch) {
                Text(tr("Watch the folder and compress changed files again after \(Fmt.duration(f.config.settle))", "Следить и сжимать изменённые файлы снова через \(Fmt.duration(f.config.settle))"))
            }
            .toggleStyle(.checkbox)
            .padding(.top, 18)

            HStack(spacing: 10) {
                Spacer()
                Button(tr("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(watch ? tr("Compress and Watch", "Сжать и следить") : tr("Compress Once", "Сжать один раз")) {
                    if watch { model.service.enableFolder(id) } else { model.service.compressOnce(id) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(estimating || (e?.willCompress ?? 0) == 0)
            }
            .controlSize(.large)
            .padding(.top, 20)
        }
        .padding(26)
        .frame(width: 600)
    }

    func summary(_ e: Estimate) -> some View {
        let pct = e.physical > 0 ? Int((Double(e.saving) / Double(e.physical) * 100).rounded()) : 0
        let notCompressible = (e.skipped[SkipReason.incompressible.rawValue] ?? 0) + (e.skipped[SkipReason.compressedType.rawValue] ?? 0)
        let locked = e.skipped[SkipReason.immutable.rawValue] ?? 0
        let open = e.skipped[SkipReason.open.rawValue] ?? 0
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 16) {
                big(tr("Now", "Сейчас"), Fmt.bytes(e.physical))
                Image(systemName: "arrow.right").font(.title2).foregroundStyle(.secondary).padding(.bottom, 8)
                big(tr("After", "Будет"), "≈ " + Fmt.bytes(e.expected))
                Spacer()
                big(tr("Frees", "Освободится"), "≈ " + Fmt.bytes(e.saving), color: Palette.ok, trailing: true)
            }
            .padding(.top, 22)
            GeometryReader { g in
                HStack(spacing: 0) {
                    Rectangle().fill(Palette.info).frame(width: g.size.width * CGFloat(100 - pct) / 100)
                    Rectangle().fill(Palette.ok.opacity(0.55))
                }
            }
            .frame(height: 8)
            .clipShape(Capsule())
            .padding(.top, 12)
            .accessibilityHidden(true)
            Text(tr("Estimated without writing to disk: each file was compressed in memory and thrown away.", "Оценка без записи на диск: каждый файл сжат в памяти и отброшен."))
                .font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            VStack(spacing: 0) {
                FormRow(title: tr("Will compress", "Сожмутся")) { Text(Fmt.files(e.willCompress)).foregroundStyle(.secondary) }
                Divider()
                FormRow(title: tr("Not compressible", "Не сжимаются"), note: tr("would still take over 95%, already compressed formats, empty files", "сжатое больше 95 %, уже сжатые форматы, пустые")) { Text(Fmt.files(notCompressible)).foregroundStyle(.secondary) }
                if e.cloneOutsideFiles > 0 {
                    Divider()
                    FormRow(title: tr("Clones with copies outside the folder", "Клоны с копиями вне папки"), note: tr("skipped, or they would take more space", "пропустятся: иначе занятое место вырастет")) {
                        Text("\(Fmt.count(e.cloneOutsideFiles)) · \(Fmt.bytes(e.cloneOutsideBytes))").foregroundStyle(Palette.new)
                    }
                }
                if locked > 0 {
                    Divider()
                    FormRow(title: tr("Locked with the uchg flag", "Защищены флагом uchg"), note: tr("left alone", "не трогаются")) { Text(Fmt.count(locked)).foregroundStyle(.secondary) }
                }
                if open > 0 {
                    Divider()
                    FormRow(title: tr("Open in apps", "Открыты программами"), note: tr("compressed once they are closed", "сожмутся, когда их закроют")) { Text(Fmt.count(open)).foregroundStyle(.secondary) }
                }
            }
            .box()
            .padding(.top, 16)
        }
    }

    func big(_ title: String, _ value: String, color: Color = .primary, trailing: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 32, weight: .bold)).foregroundStyle(color).monospacedDigit()
        }
    }
}
