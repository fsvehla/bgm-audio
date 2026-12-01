// The lower part of the window: Chapters | Recent tabs over a list.

import AppKit

@MainActor
final class ListsView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let controller: PlayerController
    private let tabs = NSSegmentedControl()
    private let table = ListTable()
    private let scroll = NSScrollView()
    private let emptyLabel = label(
        "Files you play show up here, with where you left off.", size: 12,
        color: .secondaryLabelColor, truncate: .byWordWrapping)

    /// The tabs on screen; Chapters is left out when the file has none.
    private var shownTabs: [Tab] = []
    private var tab = Tab.recent
    /// What the table was last loaded with; a change means rows came or went.
    private var loaded: [String] = []

    init(controller: PlayerController) {
        self.controller = controller
        super.init(frame: .zero)

        tabs.trackingMode = .selectOne
        tabs.segmentStyle = .automatic
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.refusesFirstResponder = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        for view in [tabs, scroll, emptyLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: topAnchor),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 12),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var chapters: [Chapter] { controller.player?.track.chapters ?? [] }

    func refresh() {
        guard !controller.isLoading else { return }
        let chapters = chapters
        let files = controller.state.files
        // Without chapters there is nothing to show on the Chapters tab.
        tab = chapters.isEmpty ? .recent : controller.state.tab

        let shown: [Tab] = chapters.isEmpty ? [.recent] : [.chapters, .recent]
        if shown != shownTabs {
            shownTabs = shown
            tabs.segmentCount = shown.count
        }
        for (i, item) in shown.enumerated() {
            let text = item == .chapters ? "Chapters  \(chapters.count)" : "Recent  \(files.count)"
            if tabs.label(forSegment: i) != text {
                tabs.setLabel(text, forSegment: i)
            }
        }
        tabs.selectedSegment = shown.firstIndex(of: tab) ?? 0
        emptyLabel.isHidden = !(tab == .recent && files.isEmpty)

        let rows =
            tab == .chapters
            ? ["chapters", controller.player?.track.path ?? ""] : ["recent"] + files.map(\.path)
        if rows != loaded {
            loaded = rows
            table.reloadData()
        } else {
            table.enumerateAvailableRowViews { rowView, row in
                self.configure(rowView, row: row)
            }
        }
    }

    @objc private func tabChanged() {
        if shownTabs.indices.contains(tabs.selectedSegment) {
            controller.setTab(shownTabs[tabs.selectedSegment])
        }
    }

    @objc private func rowClicked() {
        let row = table.clickedRow
        guard row >= 0 else { return }
        switch tab {
        case .chapters:
            if chapters.indices.contains(row) {
                controller.seek(to: chapters[row].start)
            }
        case .recent:
            if !controller.isLoading, !isCurrent(file: row) {
                controller.openRecent(row)
            }
        }
    }

    @objc private func forget(_ sender: NSButton) {
        // While a file is being read the table is not refreshed, so its rows and
        // their tags may be out of date.
        guard !controller.isLoading else { return }
        controller.forgetRecent(sender.tag)
    }

    private func isCurrent(file row: Int) -> Bool {
        let files = controller.state.files
        return files.indices.contains(row) && files[row].path == controller.player?.track.path
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        tab == .chapters ? chapters.count : controller.state.files.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tab == .chapters ? 28 : 54
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ListRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch tab {
        case .chapters:
            let id = NSUserInterfaceItemIdentifier("chapter")
            return tableView.makeView(withIdentifier: id, owner: nil) ?? ChapterCell(identifier: id)
        case .recent:
            let id = NSUserInterfaceItemIdentifier("recent")
            return tableView.makeView(withIdentifier: id, owner: nil)
                ?? RecentCell(identifier: id, target: self, action: #selector(forget))
        }
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        configure(rowView, row: row)
    }

    private func configure(_ rowView: NSTableRowView, row: Int) {
        guard let rowView = rowView as? ListRowView else { return }
        let cell = rowView.view(atColumn: 0)
        if let cell = cell as? ChapterCell, chapters.indices.contains(row) {
            let current = controller.chapter == row
            rowView.isCurrent = current
            cell.set(chapter: chapters[row], current: current)
        } else if let cell = cell as? RecentCell, controller.state.files.indices.contains(row) {
            let entry = controller.state.files[row]
            let current = isCurrent(file: row)
            let available = current || Files.isFile(entry.path) || entry.bookmark != nil
            let position = current ? controller.player?.position ?? entry.position : entry.position
            let progress = "\(formatTime(position)) / \(formatTime(entry.duration))"
            let detail: String
            if current {
                detail = "\(progress) · \(controller.isPlaying ? "Playing" : "Paused")"
            } else if !available {
                detail = "Missing"
            } else {
                let now = UInt64(max(0, Date().timeIntervalSince1970))
                detail = "\(progress) · \(ago(now > entry.lastPlayed ? now - entry.lastPlayed : 0))"
            }
            rowView.isCurrent = current
            cell.set(
                title: entry.title,
                fraction: entry.duration > 0 ? min(max(0, position / entry.duration), 1) : 0,
                detail: detail, current: current, available: available, row: row)
        }
    }
}

/// The keys belong to playback, so the list never takes keyboard focus.
private final class ListTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

/// A rounded background for the current row and the row under the pointer.
private final class ListRowView: NSTableRowView {
    var isCurrent = false {
        didSet { if isCurrent != oldValue { needsDisplay = true } }
    }
    private var hovered = false {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func drawBackground(in dirtyRect: NSRect) {
        guard isCurrent || hovered else { return }
        (hovered ? NSColor.tertiarySystemFill : NSColor.quaternarySystemFill).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

private final class ChapterCell: NSTableCellView {
    private let time = label(size: 12, color: .secondaryLabelColor)
    private let title = label()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        for view in [time, title] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            time.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            time.widthAnchor.constraint(equalToConstant: 56),
            time.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            title.leadingAnchor.constraint(equalTo: time.trailingAnchor, constant: 8),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func set(chapter: Chapter, current: Bool) {
        time.stringValue = formatTime(chapter.start)
        title.stringValue = chapter.shortTitle
        title.textColor = current ? .controlAccentColor : .labelColor
    }
}

private final class RecentCell: NSTableCellView {
    private let title = label()
    private let bar = ProgressBar()
    private let detail = label(size: 12, color: .secondaryLabelColor)
    private let forget: NSButton

    init(identifier: NSUserInterfaceItemIdentifier, target: AnyObject, action: Selector) {
        forget = NSButton(title: "×", target: target, action: action)
        super.init(frame: .zero)
        self.identifier = identifier
        forget.isBordered = false
        forget.font = .systemFont(ofSize: 15)
        forget.contentTintColor = .secondaryLabelColor
        forget.toolTip = "Remove from list"
        forget.refusesFirstResponder = true
        forget.setAccessibilityLabel("Remove from list")
        for view in [title, bar, detail, forget] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            title.trailingAnchor.constraint(equalTo: forget.leadingAnchor, constant: -8),
            bar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 3),
            detail.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            forget.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            forget.centerYAnchor.constraint(equalTo: centerYAnchor),
            forget.widthAnchor.constraint(equalToConstant: 20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func set(title: String, fraction: Double, detail: String, current: Bool, available: Bool, row: Int) {
        self.title.stringValue = title
        self.title.textColor = current ? .controlAccentColor : .labelColor
        self.detail.stringValue = detail
        bar.fraction = fraction
        bar.isCurrent = current
        // The playing file stays in the list.
        forget.isHidden = current
        forget.tag = row
        alphaValue = available ? 1 : 0.5
    }
}

/// The thin progress line of a Recent row.
private final class ProgressBar: NSView {
    var fraction = 0.0 {
        didSet { if fraction != oldValue { needsDisplay = true } }
    }
    var isCurrent = false {
        didSet { if isCurrent != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.tertiarySystemFill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        var filled = bounds
        filled.size.width = bounds.width * CGFloat(fraction)
        (isCurrent ? NSColor.controlAccentColor : NSColor.secondaryLabelColor).setFill()
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }
}
