import AppKit
import RetampCore

/// Значок в строке меню. По HIG открывает обычное меню, а не панель.
/// Меню собирается заново при каждом открытии из снимка службы — между открытиями в памяти ничего нет.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let service: Service
    weak var app: AppDelegate?

    init(service: Service, app: AppDelegate?) {
        self.service = service
        self.app = app
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.image = Self.icon()
        item.button?.setAccessibilityLabel("Retamp")
        item.behavior = .removalAllowed
    }

    /// Плита и пружина под ней, как на иконке программы.
    /// Шаблон: macOS сама красит его в белый или чёрный под строку меню.
    static func icon() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()
            NSBezierPath(roundedRect: NSRect(x: 2, y: 1, width: 14, height: 2.5), xRadius: 1, yRadius: 1).fill()
            let spring = NSBezierPath()
            spring.lineWidth = 1.5
            spring.lineCapStyle = .round
            spring.lineJoinStyle = .round
            spring.move(to: NSPoint(x: 3.7, y: 5.7))
            for (x, y) in [(14.3, 8.4), (3.7, 11), (14.3, 13), (3.7, 14.9), (14.3, 16.4)] { spring.line(to: NSPoint(x: x, y: y)) }
            spring.stroke()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Retamp"
        return img
    }

    func setVisible(_ v: Bool) { item.isVisible = v }

    /// Для проверки: текст меню, как его увидит пользователь.
    func dump() -> [String] {
        let m = NSMenu()
        menuNeedsUpdate(m)
        func lines(_ menu: NSMenu, _ indent: String) -> [String] {
            menu.items.flatMap { it -> [String] in
                if it.isSeparatorItem { return [indent + "———"] }
                if let v = it.view as? HeaderView { return [indent + "[header] " + v.text] }
                let title = (it.attributedTitle?.string ?? it.title).replacingOccurrences(of: "\t", with: "  …  ")
                let key = it.keyEquivalent.isEmpty ? "" : "  ⌘" + it.keyEquivalent.uppercased()
                let head = it.isSectionHeader ? "[section] " : ""
                return [indent + head + title + key] + (it.submenu.map { lines($0, indent + "    ") } ?? [])
            }
        }
        NSStatusBar.system.removeStatusItem(item)
        return lines(m, "")
    }

    func update(_ s: Snapshot) {
        // На паузе значок бледнеет: так macOS показывает неактивные значки строки меню.
        let paused = if case .paused = s.state { true } else { false }
        item.button?.appearsDisabled = paused
        item.button?.setAccessibilityLabel(paused ? tr("Retamp, paused", "Retamp, на паузе") : "Retamp")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let s = service.snapshot()
        menu.removeAllItems()

        let head = NSMenuItem()
        head.view = HeaderView(snapshot: s)
        menu.addItem(head)
        menu.addItem(.separator())

        let checking = s.state == .working && s.folders.contains { $0.busy == .compress }
        let check = action(checking ? tr("Checking…", "Проверяет…") : tr("Check Now", "Проверить сейчас"), "arrow.clockwise", key: "r") { [weak self] in
            if let app = self?.app { app.checkAll() } else { self?.service.checkNow() }
        }
        check.isEnabled = !checking
        menu.addItem(check)
        if case .paused = s.state {
            menu.addItem(action(tr("Resume", "Продолжить"), "play.fill") { [weak self] in self?.service.resume() })
        } else {
            let pause = NSMenuItem(title: tr("Pause", "Пауза"), action: nil, keyEquivalent: "")
            pause.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: nil)
            let sub = NSMenu()
            sub.addItem(action(tr("For 1 Hour", "На 1 час"), nil) { [weak self] in self?.service.pause(for: 3600) })
            sub.addItem(action(tr("Until Tomorrow", "До завтра"), nil) { [weak self] in
                let tomorrow = Calendar.current.startOfDay(for: Date().addingTimeInterval(86400)).addingTimeInterval(6 * 3600)
                self?.service.pause(for: tomorrow.timeIntervalSinceNow)
            })
            sub.addItem(action(tr("Until I Resume", "Пока не включу"), nil) { [weak self] in self?.service.pause(for: nil) })
            pause.submenu = sub
            menu.addItem(pause)
        }
        menu.addItem(.separator())

        if !s.folders.isEmpty {
            menu.addItem(.sectionHeader(title: tr("Folders", "Папки")))
            for (i, f) in s.folders.enumerated() {
                let title = f.config.name
                let detail: String
                let color: NSColor
                if f.busy != nil {
                    detail = "…"; color = .secondaryLabelColor
                } else if f.config.enabled {
                    detail = "−" + Fmt.bytes(f.state.stats.saved); color = .secondaryLabelColor
                } else {
                    detail = tr("new", "новая"); color = NSColor(red: 1, green: 0.62, blue: 0.04, alpha: 1)
                }
                let it = action(f.config.enabled ? title : tr("\(title) — Estimate…", "\(title) — оценить…"), nil) { [weak self] in
                    self?.app?.showMain(page: .folder(f.id), estimate: !f.config.enabled ? f.id : nil)
                }
                it.attributedTitle = Self.row(it.title, detail, color)
                let img = NSImage(systemSymbolName: f.config.enabled ? "folder" : "folder.badge.questionmark", accessibilityDescription: nil)
                let hex = Palette.folderHex(i)
                let tint = f.config.enabled ? NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1) : .secondaryLabelColor
                it.image = img?.withSymbolConfiguration(.init(paletteColors: [tint]))
                menu.addItem(it)
            }
        }
        menu.addItem(action(tr("Add Folder…", "Добавить папку…"), "plus") { [weak self] in self?.app?.addFolder() })
        menu.addItem(.separator())
        menu.addItem(action(tr("Open Retamp", "Открыть Retamp"), "macwindow") { [weak self] in self?.app?.showMain() })
        menu.addItem(action(tr("Settings…", "Настройки…"), "gearshape", key: ",") { [weak self] in self?.app?.showSettings() })
        menu.addItem(.separator())
        menu.addItem(action(tr("Quit Retamp", "Выйти из Retamp"), "power", key: "q") { NSApp.terminate(nil) })
    }

    /// Название слева и число справа, как подписи в системных меню.
    static func row(_ title: String, _ detail: String, _ color: NSColor) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.tabStops = [NSTextTab(textAlignment: .right, location: 250)]
        let s = NSMutableAttributedString(string: title + "\t", attributes: [.font: NSFont.menuFont(ofSize: 0), .paragraphStyle: p])
        s.append(NSAttributedString(string: detail, attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: color, .paragraphStyle: p]))
        return s
    }

    private func action(_ title: String, _ symbol: String?, key: String = "", _ run: @escaping () -> Void) -> NSMenuItem {
        let it = ClosureMenuItem(title: title, run: run)
        it.keyEquivalent = key
        if let symbol { it.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return it
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}

/// Шапка меню: сколько сэкономлено и что Retamp делает сейчас.
final class HeaderView: NSView {
    private(set) var text = ""

    init(snapshot s: Snapshot) {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 10))
        let saved = label(tr("Saved", "Сэкономлено"), .secondaryLabelColor, 13)
        let value = label(Fmt.bytes(s.totalSaved), .labelColor, 15, bold: true)
        value.alignment = .right
        var status = tr("Everything is compressed", "Всё сжато")
        switch s.state {
        case .paused(let why): status = tr("Paused: \(why.text)", "Пауза: \(why.text)")
        case .working: status = s.activity ?? tr("Working", "Работает")
        case .idle: if s.pending > 0 { status = tr("Waiting after a change: \(s.pending)", "Ждут паузы после изменения: \(s.pending)") }
        }
        if s.folders.isEmpty { status = tr("Add a folder to get started", "Добавьте папку, чтобы начать") }
        text = [tr("Saved", "Сэкономлено") + " " + Fmt.bytes(s.totalSaved), status, s.total > 0 ? tr("\(s.done) of \(s.total)", "\(s.done) из \(s.total)") : nil].compactMap { $0 }.joined(separator: " | ")
        let st = label(status, .secondaryLabelColor, 12)
        st.lineBreakMode = .byTruncatingMiddle
        let count = label(s.total > 0 ? tr("\(s.done) of \(s.total)", "\(s.done) из \(s.total)") : "", .secondaryLabelColor, 12)
        count.alignment = .right
        let bar = NSProgressIndicator()
        bar.style = .bar
        bar.controlSize = .small
        bar.isIndeterminate = s.total == 0
        bar.minValue = 0
        bar.maxValue = Double(max(s.total, 1))
        bar.doubleValue = Double(s.done)
        bar.isHidden = s.state != .working
        if bar.isIndeterminate && !bar.isHidden { bar.startAnimation(nil) }

        let row1 = NSStackView(views: [saved, value]); row1.distribution = .fill
        let row2 = NSStackView(views: [st, count]); row2.distribution = .fill
        let stack = NSStackView(views: [row1, row2, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for r in [row1, row2, bar] { r.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: 300),
        ])
        frame.size = fittingSize
    }

    required init?(coder: NSCoder) { nil }

    private func label(_ s: String, _ c: NSColor, _ size: CGFloat, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? .systemFont(ofSize: size, weight: .semibold) : .systemFont(ofSize: size)
        l.textColor = c
        return l
    }
}
