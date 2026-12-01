// The lower part of the window: Chapters | Recent tabs over a list.

import AppKit

@MainActor
final class ListsView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private let controller: PlayerController
    private let tabs = NSSegmentedControl()
    /// Stands in for the tabs when there is only one list to show.
    private let header = label("Recent", style: .callout, weight: .semibold, color: .secondaryLabelColor)
    private let table = ListTable()
    private let scroll = NSScrollView()
    private let emptyLabel = label(
        "Files you play show up here, with where you left off.", style: .callout,
        color: .secondaryLabelColor, truncate: .byWordWrapping)
    private var belowTabs: NSLayoutConstraint!
    private var belowHeader: NSLayoutConstraint!

    /// The tabs on screen; Chapters is left out when the file has none.
    private var shownTabs: [Tab] = []
    private var tab = Tab.recent
    /// What the table was last loaded with: the list's name, then one key per row
    /// (a file's path, or the chapters' file). A change means rows came or went.
    private var loaded: [String] = []

    init(controller: PlayerController) {
        self.controller = controller
        super.init(frame: .zero)

        tabs.trackingMode = .selectOne
        tabs.segmentStyle = .automatic
        tabs.segmentCount = 2
        tabs.setLabel("Chapters", forSegment: 0)
        tabs.setLabel("Recent", forSegment: 1)
        tabs.target = self
        tabs.action = #selector(tabChanged)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.rowSizeStyle = .custom
        table.backgroundColor = .clear
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.allowsTypeSelect = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.doubleAction = #selector(rowDoubleClicked)
        table.onSpace = { [weak self] in self?.controller.toggle() }
        table.onActivate = { [weak self] in self?.activate(row: self?.table.selectedRow ?? -1) }
        table.onDelete = { [weak self] in self?.removeSelected() }
        table.setAccessibilityLabel("Chapters and recent files")
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        table.menu = menu

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        scroll.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        for view in [tabs, header, scroll, emptyLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        belowTabs = scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8)
        belowHeader = scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: topAnchor),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            belowTabs,
            // The inset list style pads its rows; this lines their text up with the
            // rest of the window.
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -Self.rowInset),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: Self.rowInset),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyLabel.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 8),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// How far the list reaches out of this view on each side.
    private static let rowInset: CGFloat = 10

    private var chapters: [Chapter] { controller.player?.track.chapters ?? [] }
    private var files: [FileEntry] { controller.state.files }

    func refresh() {
        guard !controller.isLoading else { return }
        let chapters = chapters
        let files = files
        // Without chapters there is nothing to show on the Chapters tab.
        tab = chapters.isEmpty ? .recent : controller.state.tab

        let shown: [Tab] = chapters.isEmpty ? [.recent] : [.chapters, .recent]
        if shown != shownTabs {
            shownTabs = shown
            // One list needs no switch: a plain heading names it.
            let single = shown.count == 1
            tabs.isHidden = single
            header.isHidden = !single
            belowTabs.isActive = !single
            belowHeader.isActive = single
        }
        tabs.selectedSegment = tab == .chapters ? 0 : 1
        emptyLabel.isHidden = !(tab == .recent && files.isEmpty)

        let rows =
            tab == .chapters
            ? ["chapters", controller.player?.track.path ?? ""] : ["recent"] + files.map(\.path)
        if rows != loaded {
            // Reloading drops the selection: keep it on the same file.
            let selected = selectedPath
            let sameList = rows.first == loaded.first
            loaded = rows
            table.reloadData()
            if tab == .recent, sameList, let selected, let row = files.firstIndex(where: { $0.path == selected }) {
                table.selectRowIndexes([row], byExtendingSelection: false)
            }
        } else {
            table.enumerateAvailableRowViews { rowView, row in
                self.configure(rowView, row: row)
            }
        }
    }

    /// The height at which every row shows without scrolling.
    var idealHeight: CGFloat {
        layoutSubtreeIfNeeded()
        let rows = table.numberOfRows
        // The inset style pads the rows at the top; the same again at the bottom.
        let list = rows > 0 ? table.rect(ofRow: rows - 1).maxY + table.rect(ofRow: 0).minY : 44
        // What is above the list (tabs or heading), then the rows.
        return bounds.height - scroll.frame.height + list
    }

    /// An arrow key pressed while nothing had the keyboard: the list takes it.
    func takeKey(_ event: NSEvent) {
        guard !isHiddenOrHasHiddenAncestor, table.numberOfRows > 0 else { return }
        window?.makeFirstResponder(table)
        if table.selectedRow < 0 {
            let current = tab == .chapters ? controller.chapter : files.firstIndex { isCurrent($0.path) }
            select(row: current ?? 0)
        } else {
            table.keyDown(with: event)
        }
    }

    /// The list is about to be hidden (mini player): it gives up the keyboard.
    func resignKeyboard(to view: NSView) {
        if window?.firstResponder === table {
            window?.makeFirstResponder(view)
        }
    }

    // MARK: Actions

    @objc private func tabChanged() {
        controller.setTab(tabs.selectedSegment == 0 ? .chapters : .recent)
    }

    /// A click plays a chapter. In Recent it only selects: switching files takes a
    /// double-click or Return.
    @objc private func rowClicked() {
        if tab == .chapters {
            activate(row: table.clickedRow)
        }
    }

    @objc private func rowDoubleClicked() {
        if tab == .recent {
            activate(row: table.clickedRow)
        }
    }

    private func activate(row: Int) {
        switch tab {
        case .chapters:
            if chapters.indices.contains(row) {
                controller.seek(to: chapters[row].start)
            }
        case .recent:
            if files.indices.contains(row) {
                play(path: files[row].path)
            }
        }
    }

    /// Opens the file, or starts it when it is the open one.
    private func play(path: String) {
        guard !controller.isLoading else { return }
        if isCurrent(path) {
            controller.play()
        } else {
            controller.openRecent(path: path)
        }
    }

    private func remove(path: String) {
        // While a file is being read the table is not refreshed, so its rows may
        // be out of date.
        guard !controller.isLoading, !isCurrent(path) else { return }
        let row = table.selectedRow
        let wasSelected = selectedPath == path
        controller.forgetRecent(path: path)
        if wasSelected, !files.isEmpty {
            select(row: min(row, files.count - 1))
        }
    }

    private func removeSelected() {
        if tab == .recent, let path = selectedPath {
            remove(path: path)
        }
    }

    private func select(row: Int) {
        guard row >= 0, row < table.numberOfRows else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    /// The selected file in Recent, by what the table was loaded with.
    private var selectedPath: String? {
        let row = table.selectedRow
        guard loaded.first == "recent", row >= 0, row + 1 < loaded.count else { return nil }
        return loaded[row + 1]
    }

    private func isCurrent(_ path: String) -> Bool {
        path == controller.player?.track.path
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard tab == .recent, files.indices.contains(row) else { return }
        let entry = files[row]
        let current = isCurrent(entry.path)
        let exists = current || entry.resolve() != nil
        func item(_ title: String, _ action: Selector, enabled: Bool) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = entry.path
            item.isEnabled = enabled
            menu.addItem(item)
        }
        item("Play", #selector(menuPlay), enabled: exists && !(current && controller.isPlaying))
        item("Show in Finder", #selector(menuShowInFinder), enabled: exists)
        menu.addItem(.separator())
        item("Remove from Recent", #selector(menuRemove), enabled: !current)
    }

    @objc private func menuPlay(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String {
            play(path: path)
        }
    }

    @objc private func menuShowInFinder(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String,
            let entry = controller.state.entry(for: path), let found = entry.resolve()
        else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: found)])
    }

    @objc private func menuRemove(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String {
            remove(path: path)
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        tab == .chapters ? chapters.count : files.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tab == .chapters ? 28 : 54
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch tab {
        case .chapters:
            let id = NSUserInterfaceItemIdentifier("chapter")
            return tableView.makeView(withIdentifier: id, owner: nil) ?? ChapterCell(identifier: id)
        case .recent:
            let id = NSUserInterfaceItemIdentifier("recent")
            return tableView.makeView(withIdentifier: id, owner: nil) ?? RecentCell(identifier: id)
        }
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        configure(rowView, row: row)
    }

    /// Swipe left on a Recent row to remove it.
    func tableView(_ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge)
        -> [NSTableViewRowAction]
    {
        guard edge == .trailing, tab == .recent, files.indices.contains(row), !isCurrent(files[row].path)
        else { return [] }
        let path = files[row].path
        return [
            NSTableViewRowAction(style: .destructive, title: "Remove") { [weak self] _, _ in
                self?.remove(path: path)
            }
        ]
    }

    private func configure(_ rowView: NSTableRowView, row: Int) {
        let cell = rowView.view(atColumn: 0)
        if let cell = cell as? ChapterCell, chapters.indices.contains(row) {
            cell.set(chapter: chapters[row], current: controller.chapter == row)
        } else if let cell = cell as? RecentCell, files.indices.contains(row) {
            let entry = files[row]
            let current = isCurrent(entry.path)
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
            cell.set(
                title: entry.title,
                fraction: entry.duration > 0 ? min(max(0, position / entry.duration), 1) : 0,
                detail: detail, current: current, available: available)
        }
    }
}

/// The list with the keyboard: ↑/↓ move the selection as in any list. Space stays
/// play/pause, Return plays the selected row, Delete removes it. ←/→ are not the
/// list's: they go on to the Playback menu.
private final class ListTable: NSTableView {
    var onSpace: () -> Void = {}
    var onActivate: () -> Void = {}
    var onDelete: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        switch (event.keyCode, plain) {
        case (49, true): onSpace()
        case (36, true), (76, true): onActivate()
        case (51, true), (117, true): onDelete()
        case (123, _), (124, _): nextResponder?.keyDown(with: event)
        default: super.keyDown(with: event)
        }
    }
}

/// The mark of the chapter or file that is playing.
@MainActor
private func playingMark() -> NSImageView {
    let view = symbolView("speaker.wave.2.fill", size: 11, color: nil)
    view.setAccessibilityElement(true)
    view.setAccessibilityRole(.image)
    view.setAccessibilityLabel("Playing")
    return view
}

private final class ChapterCell: NSTableCellView {
    private let time = label(style: .callout, digits: true, color: .secondaryLabelColor)
    private let title = label()
    private let mark = playingMark()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        for view in [time, title, mark] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            time.leadingAnchor.constraint(equalTo: leadingAnchor),
            time.widthAnchor.constraint(equalToConstant: 56),
            time.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            title.leadingAnchor.constraint(equalTo: time.trailingAnchor, constant: 8),
            title.trailingAnchor.constraint(lessThanOrEqualTo: mark.leadingAnchor, constant: -8),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            mark.trailingAnchor.constraint(equalTo: trailingAnchor),
            mark.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func set(chapter: Chapter, current: Bool) {
        time.stringValue = formatTime(chapter.start)
        title.stringValue = chapter.shortTitle
        title.font = .text(.body, weight: current ? .semibold : .regular)
        mark.isHidden = !current
    }
}

private final class RecentCell: NSTableCellView {
    private let title = label()
    private let bar = ProgressBar()
    private let detail = label(style: .callout, digits: true, color: .secondaryLabelColor)
    private let mark = playingMark()

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        for view in [title, bar, detail, mark] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            title.leadingAnchor.constraint(equalTo: leadingAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: mark.leadingAnchor, constant: -8),
            bar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 3),
            detail.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 4),
            detail.leadingAnchor.constraint(equalTo: leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor),
            mark.trailingAnchor.constraint(equalTo: trailingAnchor),
            mark.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// On a selected row in the focused list everything is drawn light.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { bar.isEmphasized = backgroundStyle == .emphasized }
    }

    func set(title: String, fraction: Double, detail: String, current: Bool, available: Bool) {
        self.title.stringValue = title
        self.title.font = .text(.body, weight: current ? .semibold : .regular)
        self.detail.stringValue = detail
        bar.fraction = fraction
        bar.isCurrent = current
        mark.isHidden = !current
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
    var isEmphasized = false {
        didSet { if isEmphasized != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        (isEmphasized ? NSColor.white.withAlphaComponent(0.3) : NSColor.tertiarySystemFill).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        var filled = bounds
        filled.size.width = bounds.width * CGFloat(fraction)
        let color: NSColor =
            isEmphasized ? .white : isCurrent ? .controlAccentColor : .secondaryLabelColor
        color.setFill()
        NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
    }
}
