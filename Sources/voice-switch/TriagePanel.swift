#if os(macOS)
import AppKit
import VoiceSwitchCore

private extension TriageKind {
    var title: String {
        switch self {
        case .selfTask: return "自分の作業"
        case .lookUp: return "調べもの"
        case .writeText: return "下書き"
        case .computerChange: return "PC への変更"
        case .delegate: return "作業依頼"
        }
    }
}

// Why: Instead of rebuilding a single NSStackView of all rows on every change (which caused
// quadratic Auto Layout cost as review/sent items grew), virtualize rows with NSTableView
// and cache app icons and wrapped text heights so digit keypresses stay responsive.
@MainActor
final class TriagePanel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let service: TriageService
    private var panel: NSPanel?
    private var scrollView: NSScrollView?
    private var tableView: NSTableView?
    private var rows: [Row] = []
    private var countdownTimer: Timer?
    private var lastDay = Calendar.current.startOfDay(for: Date())
    private var showsSent = false
    // 一番上の「確認が要るもの」の番号付きボタンを数字キーで押す
    private var digitAction: ((Int) -> Void)?
    private var appIcons: [String: NSImage?] = [:]
    private var textHeightCache: [String: CGFloat] = [:]

    private let contentWidth: CGFloat = 620
    private let labelWidth: CGFloat = 590
    private let cellSpacing: CGFloat = 8
    private let cellInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
    private let sectionInsets = NSEdgeInsets(top: 10, left: 12, bottom: 4, right: 12)

    private lazy var bodyMeasureCell: NSTextFieldCell? = {
        let field = NSTextField(wrappingLabelWithString: "")
        return field.cell as? NSTextFieldCell
    }()

    private lazy var boldMeasureCell: NSTextFieldCell? = {
        let field = NSTextField(wrappingLabelWithString: "")
        field.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        return field.cell as? NSTextFieldCell
    }()

    private lazy var buttonHeight: CGFloat = {
        let sample = NSButton(title: "1 下書き", target: nil, action: nil)
        let icon = NSImage(size: NSSize(width: 16, height: 16))
        sample.image = icon
        sample.imagePosition = .imageRight
        return ceil(sample.fittingSize.height)
    }()

    private lazy var popupHeight: CGFloat = {
        let sample = NSPopUpButton(frame: .zero, pullsDown: true)
        sample.addItem(withTitle: "送り先を変更")
        return ceil(sample.fittingSize.height)
    }()

    private var controlRowHeight: CGFloat { max(buttonHeight, popupHeight) }

    private struct SendChoice {
        let kind: TriageKind
        let route: Int
        let name: String
        let icon: NSImage?
    }

    private enum Row {
        case header(paused: Bool, storeError: Bool)
        case section(title: String, count: Int)
        case failedReview(proposal: TriageProposal, warning: String, canRetry: Bool)
        case review(proposal: TriageProposal, subtitle: String, choices: [SendChoice], numbered: Bool, buttonRowCount: Int)
        case pending(proposal: TriageProposal, routeName: String?, alternatives: [(offset: Int, name: String)])
        case sentToggle(count: Int, expanded: Bool)
        case sent(proposal: TriageProposal)
    }

    init(service: TriageService) {
        self.service = service
        super.init()
    }

    func show() {
        let window: NSPanel
        if let existing = panel {
            window = existing
        } else {
            let created = TriageWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 460),
                                       styleMask: [.titled, .closable], backing: .buffered, defer: false)
            created.onDigit = { [weak self] digit in self?.digitAction?(digit) }
            created.title = "voice-switch 依頼"
            created.isReleasedWhenClosed = false

            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 460))
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false

            let table = TriageTableView(frame: NSRect(x: 0, y: 0, width: contentWidth, height: 460))
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
            column.width = contentWidth
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
            table.headerView = nil
            table.intercellSpacing = .zero
            table.backgroundColor = .clear
            table.selectionHighlightStyle = .none
            table.allowsTypeSelect = false
            table.usesAutomaticRowHeights = false
            table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            table.dataSource = self
            table.delegate = self

            scroll.documentView = table
            created.contentView = scroll

            panel = created
            scrollView = scroll
            tableView = table
            window = created
        }
        render(window)
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if countdownTimer == nil {
            countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self, let panel = self.panel, panel.isVisible else {
                        timer.invalidate()
                        self?.countdownTimer = nil
                        return
                    }
                    let day = Calendar.current.startOfDay(for: Date())
                    if self.lastDay != day {
                        self.lastDay = day
                        self.render(panel)
                    }
                    self.tick()
                }
            }
        }
    }

    func refresh() {
        if let panel, panel.isVisible { render(panel) }
    }

    private func render(_ window: NSPanel) {
        let previousOffset = scrollView?.contentView.bounds.origin ?? .zero
        digitAction = nil

        var newRows: [Row] = [.header(paused: service.paused, storeError: service.storeError)]

        let review = service.review
        newRows.append(.section(title: "確認が要るもの", count: review.count))
        for proposal in review {
            let stage = service.stage(of: proposal.id)
            if stage == .unknown || stage == .failed {
                let reason = proposal.failureReason.map { "送信に失敗（\($0)）" } ?? "送信に失敗"
                let status = stage == .unknown ? "送信結果が不明" : reason
                let heading = [service.routeName(proposal), status].compactMap { $0 }.joined(separator: " · ")
                let warning = heading + "。二重送信を防ぐため、先に送信先で受信を確認してください。"
                newRows.append(.failedReview(proposal: proposal, warning: warning, canRetry: service.canRetry(proposal)))
                continue
            }
            let subtitle = (proposal.reasons + [service.routeName(proposal)].compactMap { $0 }).joined(separator: " · ")
            let choices = sendChoices(for: proposal)
            let numbered = digitAction == nil && !service.storeError
            let grouped = groupChoices(choices)
            if numbered {
                var keys: [Int: () -> Void] = [:]
                for (offset, choice) in choices.enumerated() {
                    let digit = offset + 1
                    if digit <= 9 {
                        keys[digit] = { [weak service] in
                            service?.send(proposal.id, as: choice.kind, routeIndex: choice.route)
                        }
                    }
                }
                keys[0] = { [weak service] in service?.dismiss(proposal.id) }
                digitAction = { keys[$0]?() }
            }
            newRows.append(.review(proposal: proposal, subtitle: subtitle, choices: choices,
                                   numbered: numbered, buttonRowCount: grouped.count))
        }

        let pending = service.pending
        newRows.append(.section(title: "まもなく送る", count: pending.count))
        for proposal in pending {
            let alternatives: [(offset: Int, name: String)]
            if let kind = proposal.kind {
                alternatives = service.routeNames(kind).enumerated()
                    .filter { $0.offset != (proposal.routeIndex ?? 0) }
                    .map { (offset: $0.offset, name: $0.element) }
            } else {
                alternatives = []
            }
            newRows.append(.pending(proposal: proposal, routeName: service.routeName(proposal), alternatives: alternatives))
        }

        let today = service.today
        newRows.append(.sentToggle(count: today.count, expanded: showsSent))
        if showsSent {
            for proposal in today {
                newRows.append(.sent(proposal: proposal))
            }
        }

        rows = newRows
        tableView?.reloadData()
        if let clip = scrollView?.contentView {
            let target = clip.constrainBoundsRect(NSRect(origin: previousOffset, size: clip.bounds.size)).origin
            clip.scroll(to: target)
            scrollView?.reflectScrolledClipView(clip)
        }
        tick()
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] {
        case .header(_, let storeError):
            let extra = storeError ? cellSpacing + textHeight("依頼ファイルを読み書きできません。") : 0
            return cellInsets.top + buttonHeight + extra + cellInsets.bottom + 2
        case .section(let title, let count):
            return sectionInsets.top + textHeight("\(title) (\(count))", bold: true) + sectionInsets.bottom + 2
        case .failedReview(let proposal, let warning, _):
            return cellInsets.top
                + textHeight(proposal.text) + cellSpacing
                + textHeight(warning) + cellSpacing
                + buttonHeight + cellInsets.bottom + 4
        case .review(let proposal, let subtitle, _, _, let buttonRowCount):
            let buttonsHeight = CGFloat(buttonRowCount) * buttonHeight + CGFloat(max(0, buttonRowCount - 1)) * cellSpacing
            return cellInsets.top
                + textHeight(proposal.text) + cellSpacing
                + textHeight(subtitle) + cellSpacing
                + buttonsHeight + cellInsets.bottom + 4
        case .pending(let proposal, let routeName, _):
            let routeHeight = routeName.map { textHeight($0) + cellSpacing } ?? 0
            return cellInsets.top
                + textHeight(proposal.text) + cellSpacing
                + routeHeight
                + controlRowHeight + cellInsets.bottom + 4
        case .sentToggle:
            return cellInsets.top + buttonHeight + cellInsets.bottom + 2
        case .sent(let proposal):
            return cellInsets.top
                + textHeight(proposal.text) + cellSpacing
                + controlRowHeight + cellInsets.bottom + 4
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let paused, let storeError):
            let stack = makeStack(insets: cellInsets)
            stack.addArrangedSubview(button(paused ? "自動送信を再開" : "自動送信を一時停止") { [weak service] in
                service?.togglePause()
            })
            if storeError {
                stack.addArrangedSubview(label("依頼ファイルを読み書きできません。", secondary: true))
            }
            return wrap(stack, in: NSView())

        case .section(let title, let count):
            let stack = makeStack(insets: sectionInsets)
            let heading = label("\(title) (\(count))")
            heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            stack.addArrangedSubview(heading)
            return wrap(stack, in: NSView())

        case .failedReview(let proposal, let warning, let canRetry):
            let stack = makeStack(insets: cellInsets)
            stack.addArrangedSubview(label(proposal.text))
            stack.addArrangedSubview(label(warning, secondary: true))
            let buttons = [
                button("送信済みにする") { [weak service] in service?.confirmDone(proposal.id) },
                button("未着のため再送", enabled: canRetry) { [weak service] in service?.retry(proposal.id) },
                button("送らない") { [weak service] in service?.dismiss(proposal.id) },
            ]
            stack.addArrangedSubview(NSStackView(views: buttons))
            return wrap(stack, in: NSView())

        case .review(let proposal, let subtitle, let choices, let numbered, _):
            let stack = makeStack(insets: cellInsets)
            stack.addArrangedSubview(label(proposal.text))
            stack.addArrangedSubview(label(subtitle, secondary: true))
            var offset = 0
            for buttonRow in groupChoices(choices) {
                var views: [NSView] = []
                for entry in buttonRow {
                    if let choice = entry {
                        let digit = offset + 1
                        offset += 1
                        let title = numbered && digit <= 9 ? "\(digit) \(choice.kind.title)" : choice.kind.title
                        let view = button(title) { [weak service] in
                            service?.send(proposal.id, as: choice.kind, routeIndex: choice.route)
                        }
                        if let icon = choice.icon {
                            view.image = icon
                            view.imagePosition = .imageRight
                        }
                        view.toolTip = choice.name
                        views.append(view)
                    } else {
                        let title = numbered ? "0 送らない" : "送らない"
                        views.append(button(title) { [weak service] in service?.dismiss(proposal.id) })
                    }
                }
                stack.addArrangedSubview(NSStackView(views: views))
            }
            return wrap(stack, in: NSView())

        case .pending(let proposal, let routeName, let alternatives):
            let stack = makeStack(insets: cellInsets)
            stack.addArrangedSubview(label(proposal.text))
            if let routeName {
                stack.addArrangedSubview(label(routeName, secondary: true))
            }
            let countdown = label("", secondary: true)
            updateCountdown(countdown, deadline: proposal.deadline)
            var controls: [NSView] = [
                countdown,
                button("取消") { [weak service] in service?.dismiss(proposal.id) },
                button("すぐ送る") { [weak service] in service?.send(proposal.id) },
            ]
            if !alternatives.isEmpty {
                controls.append(menu("送り先を変更", options: alternatives.map(\.name)) { [weak service] index in
                    service?.switchDestination(proposal.id, to: alternatives[index].offset)
                })
            }
            stack.addArrangedSubview(NSStackView(views: controls))
            let cell = TriagePendingCellView(countdownLabel: countdown, deadline: proposal.deadline)
            return wrap(stack, in: cell)

        case .sentToggle(let count, let expanded):
            let stack = makeStack(insets: cellInsets)
            let sentToggle = button("送った（今日 \(count)）\(expanded ? " ▾" : " ▸")") { [weak self] in
                guard let self else { return }
                self.showsSent.toggle()
                self.refresh()
            }
            sentToggle.isEnabled = true
            stack.addArrangedSubview(sentToggle)
            return wrap(stack, in: NSView())

        case .sent(let proposal):
            let stack = makeStack(insets: cellInsets)
            stack.addArrangedSubview(label(proposal.text))
            let result = proposal.kind?.title ?? "送信済み"
            let correction = NSPopUpButton()
            correction.isEnabled = !service.storeError
            correction.addItem(withTitle: "種類を直す")
            for kind in TriageKind.allCases {
                correction.addItem(withTitle: kind.title)
                let item = correction.lastItem
                let action = TriageButtonAction { [weak service, weak correction] in
                    service?.correct(proposal.id, to: kind)
                    correction?.selectItem(at: 0)
                }
                item?.target = action
                item?.action = #selector(TriageButtonAction.press)
                item?.representedObject = action
            }
            stack.addArrangedSubview(NSStackView(views: [label(result, secondary: true), correction]))
            return wrap(stack, in: NSView())
        }
    }

    // MARK: - Helpers

    // 同じ種類のボタンは行をまたがせない（1 行 3 つまで、種類ごとまとめて折り返す）。nil は末尾の「送らない」。
    private func groupChoices(_ choices: [SendChoice]) -> [[SendChoice?]] {
        var groups: [[SendChoice?]] = []
        for (offset, choice) in choices.enumerated() {
            if offset > 0, choices[offset - 1].kind == choice.kind {
                groups[groups.count - 1].append(choice)
            } else {
                groups.append([choice])
            }
        }
        groups.append([nil])
        var rows: [[SendChoice?]] = [[]]
        for group in groups {
            if !rows[rows.count - 1].isEmpty, rows[rows.count - 1].count + group.count > 3 {
                rows.append([])
            }
            rows[rows.count - 1] += group
        }
        return rows
    }

    private func sendChoices(for proposal: TriageProposal) -> [SendChoice] {
        service.sendChoices(for: proposal).map { choice in
            let name = choice.name
            let app = name.split(whereSeparator: { $0 == "（" || $0 == "(" }).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? name
            return SendChoice(kind: choice.kind, route: choice.route, name: name, icon: cachedIcon(forApp: app))
        }
    }

    private func cachedIcon(forApp app: String) -> NSImage? {
        if let index = appIcons.index(forKey: app) {
            return appIcons[index].value
        }
        let path = "/Applications/\(app).app"
        let icon: NSImage?
        if FileManager.default.fileExists(atPath: path) {
            let loaded = NSWorkspace.shared.icon(forFile: path)
            loaded.size = NSSize(width: 16, height: 16)
            icon = loaded
        } else {
            icon = nil
        }
        appIcons[app] = icon
        return icon
    }

    private func textHeight(_ text: String, bold: Bool = false) -> CGFloat {
        let key = (bold ? "b:" : "n:") + text
        if let cached = textHeightCache[key] { return cached }
        if textHeightCache.count > 2000 { textHeightCache.removeAll(keepingCapacity: true) }
        let height: CGFloat
        if let cell = bold ? boldMeasureCell : bodyMeasureCell {
            cell.stringValue = text
            height = ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: labelWidth, height: .greatestFiniteMagnitude)).height) + 2
        } else {
            height = 20
        }
        textHeightCache[key] = height
        return height
    }

    private func makeStack(insets: NSEdgeInsets) -> NSStackView {
        let stack = NSStackView(views: [])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = cellSpacing
        stack.edgeInsets = insets
        return stack
    }

    private func wrap(_ stack: NSStackView, in container: NSView) -> NSView {
        container.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
        ])
        return container
    }

    private func label(_ text: String, secondary: Bool = false) -> NSTextField {
        let view = NSTextField(wrappingLabelWithString: text)
        view.preferredMaxLayoutWidth = labelWidth
        view.isSelectable = !secondary
        if secondary { view.textColor = .secondaryLabelColor }
        return view
    }

    private func button(_ title: String, enabled: Bool = true, action: @escaping () -> Void) -> NSButton {
        let button = TriageButton(title: title, target: nil, action: #selector(TriageButtonAction.press))
        button.handler = TriageButtonAction(action)
        button.target = button.handler
        button.isEnabled = enabled && !service.storeError
        return button
    }

    private func menu(_ title: String, options: [String], action: @escaping (Int) -> Void) -> NSPopUpButton {
        let menu = NSPopUpButton(frame: .zero, pullsDown: true)
        menu.isEnabled = !options.isEmpty && !service.storeError
        menu.addItem(withTitle: title)
        for (index, option) in options.enumerated() {
            let item = NSMenuItem(title: option, action: #selector(TriageButtonAction.press), keyEquivalent: "")
            let handler = TriageButtonAction { action(index) }
            item.target = handler
            item.representedObject = handler
            menu.menu?.addItem(item)
        }
        return menu
    }

    private func updateCountdown(_ label: NSTextField, deadline: Date?) {
        guard let deadline else {
            label.stringValue = ""
            return
        }
        let seconds = max(0, min(359999, Int(min(359999, ceil(deadline.timeIntervalSinceNow)))))
        label.stringValue = service.paused ? "一時停止中" : String(format: "残り %d:%02d", seconds / 60, seconds % 60)
    }

    private func tick() {
        tableView?.enumerateAvailableRowViews { rowView, _ in
            guard let cell = rowView.view(atColumn: 0) as? TriagePendingCellView else { return }
            self.updateCountdown(cell.countdownLabel, deadline: cell.deadline)
        }
    }
}

private final class TriageTableView: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

private final class TriagePendingCellView: NSView {
    let countdownLabel: NSTextField
    let deadline: Date?

    init(countdownLabel: NSTextField, deadline: Date?) {
        self.countdownLabel = countdownLabel
        self.deadline = deadline
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class TriageWindow: NSPanel {
    var onDigit: ((Int) -> Void)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        if mods.isEmpty, let chars = event.charactersIgnoringModifiers, chars.count == 1, let digit = Int(chars) {
            onDigit?(digit)
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class TriageButton: NSButton {
    var handler: TriageButtonAction?
}

private final class TriageButtonAction: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func press() { action() }
}
#endif
