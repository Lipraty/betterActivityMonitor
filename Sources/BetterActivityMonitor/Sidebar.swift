import AppKit

/// On macOS 27 the default sidebar glass runs to the window edges. Use one inset glass
/// surface instead, retaining NSSplitView's standard resizing and collapse animation.
final class NavigationSplit: NSSplitView {
    override var dividerColor: NSColor { .clear }
}

/// The split view owns sizing, not the glass. Place the sidebar above the entire
/// split view, since AppKit clips individual split items at the divider.
final class MonitorContent: NSViewController {
    init(split: NSSplitViewController, sidebar: Sidebar, detail: DetailPane) {
        super.init(nibName: nil, bundle: nil)
        view = NSView(frame: NSRect(origin: .zero, size: MonitorWindow.initialSize))
        addChild(split)
        addChild(sidebar)
        split.view.fill(view)
        let panel = sidebar.view
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(panel, positioned: .above, relativeTo: split.view)
        let align = panel.leadingAnchor.constraint(equalTo: view.leadingAnchor)
        align.priority = .defaultLow
        NSLayoutConstraint.activate([
            align,
            panel.leadingAnchor.constraint(lessThanOrEqualTo: view.leadingAnchor),
            panel.widthAnchor.constraint(greaterThanOrEqualToConstant: Sidebar.minimumWidth),
            panel.trailingAnchor.constraint(equalTo: detail.view.leadingAnchor),
            panel.topAnchor.constraint(equalTo: view.topAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { nil }
}

/// Keep the system glass and rim inside the rounded surface. Its parent casts
/// a single low-opacity shadow across both panes using a cached outline.
private final class SidebarSurface: NSView {
    static let radius: CGFloat = 17

    init(content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        layer?.cornerRadius = Self.radius
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = Self.radius
        glass.contentView = content
        glass.fill(self)
    }
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

private final class SidebarBackdrop: NSView {
    private let surface: SidebarSurface

    init(content: NSView) {
        surface = SidebarSurface(content: content)
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.055
        layer?.shadowRadius = 11
        layer?.shadowOffset = CGSize(width: 3, height: -1)
        surface.fill(self, insets: .init(top: 8, left: 8, bottom: 8, right: 8))
    }
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Pass the margin through to the split view's native resize handle.
        guard surface.frame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        if layer?.shadowPath?.boundingBoxOfPath != surface.frame {
            layer?.shadowPath = CGPath(roundedRect: surface.frame, cornerWidth: SidebarSurface.radius,
                                       cornerHeight: SidebarSurface.radius, transform: nil)
        }
    }
}

/// Navigation highlights must not recolor the sidebar symbols or conceal a
/// sparkline in the same color as the system accent. Reserve the accent for focus.
final class NavigationRow: NSTableRowView {
    static let selectionInset: CGFloat = 10

    static func reuse(in table: NSTableView) -> NavigationRow {
        let id = NSUserInterfaceItemIdentifier("NavigationRow")
        if let view = table.makeView(withIdentifier: id, owner: nil) as? NavigationRow { return view }
        let view = NavigationRow()
        view.identifier = id
        return view
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: Self.selectionInset, dy: 1), xRadius: 9, yRadius: 9)
        NSColor.quaternaryLabelColor.setFill()
        path.fill()
        if isEmphasized, NSApp.isFullKeyboardAccessEnabled,
           let list = enclosingScrollView?.documentView, window?.firstResponder === list {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            path.stroke()
        }
    }
}

final class NavigationToggle: NSView {
    private static let sidebarInset: CGFloat = 12
    private let button = NSButton()
    private lazy var trailing = trailingAnchor.constraint(equalTo: button.trailingAnchor)

    var alignsToSidebar = false {
        didSet { trailing.constant = alignsToSidebar ? Self.sidebarInset : 0 }
    }

    init() {
        super.init(frame: .zero)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: 15, weight: .medium, scale: .large)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.widthAnchor.constraint(equalToConstant: 29),
            button.heightAnchor.constraint(equalToConstant: 28),
            trailing,
        ])
    }
    required init?(coder: NSCoder) { nil }

    func configure(title: String, image: NSImage, target: AnyObject, action: Selector) {
        button.image = image
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.target = target
        button.action = action
    }
}

final class Sidebar: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    static let minimumWidth: CGFloat = 211
    private let list = NSTableView()
    private let scroll = NSScrollView()
    private let entries: [Page?] = [.processes, .performance, .history, .startup, .users, .details, .services, nil, .settings]
    private let rowHeight: CGFloat = 36
    private var spacerHeight: CGFloat = 12
    var onChoose: ((Page) -> Void)?

    override func loadView() {
        let body = NSView()
        view = SidebarBackdrop(content: body)
        scroll.automaticallyAdjustsContentInsets = false
        scroll.fill(body, insets: .init(top: 40, left: 2, bottom: 2, right: 2))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        list.style = .inset
        list.headerView = nil
        list.backgroundColor = .clear
        list.allowsEmptySelection = false
        list.allowsMultipleSelection = false
        list.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        list.addTableColumn(NSTableColumn(identifier: .init("Navigation")))
        list.dataSource = self
        list.delegate = self
        list.intercellSpacing = NSSize(width: 0, height: 4)
        scroll.documentView = list
        scroll.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(resizeSpacer),
                                               name: NSView.frameDidChangeNotification, object: scroll)
    }

    @objc private func resizeSpacer() {
        let rowStep = rowHeight + list.intercellSpacing.height
        let height = max(12, scroll.contentSize.height - CGFloat(Page.allCases.count) * rowStep - 24)
        if height != spacerHeight {
            spacerHeight = height
            list.noteHeightOfRows(withIndexesChanged: IndexSet(integer: 7))
        }
    }

    func select(_ page: Page, reload: Bool = false) {
        // Relocalizing titles must not trigger a transient selection of Processes.
        if reload {
            list.reloadData(forRowIndexes: IndexSet(integersIn: entries.indices), columnIndexes: IndexSet(integer: 0))
        }
        if let row = entries.firstIndex(of: page), list.selectedRow != row {
            list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { entries[row] != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { entries[row] == nil ? spacerHeight : rowHeight }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        NavigationRow.reuse(in: tableView)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let page = entries[row] else { return nil }
        let cell = NSTableCellView()
        let title = NSTextField.label(page.title, size: 13, weight: row == list.selectedRow ? .semibold : .regular)
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)
        image.contentTintColor = row == list.selectedRow ? .controlAccentColor : .secondaryLabelColor
        image.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        cell.imageView = image
        cell.addSubview(image)
        image.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(title)
        cell.textField = title
        title.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            image.widthAnchor.constraint(equalToConstant: 23),
            image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 40),
            title.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -5),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        list.enumerateAvailableRowViews { [self] view, index in
            if let cell = view.view(atColumn: 0) as? NSTableCellView {
                cell.imageView?.contentTintColor = index == list.selectedRow ? .controlAccentColor : .secondaryLabelColor
                cell.textField?.font = .systemFont(ofSize: 13, weight: index == list.selectedRow ? .semibold : .regular)
            }
        }
        if entries.indices.contains(list.selectedRow), let page = entries[list.selectedRow] { onChoose?(page) }
    }
}

final class DetailPane: NSViewController {
    let table = ActivityTable()
    let timeline = Timeline()
    lazy var performance = PerformanceSplit(timeline: timeline)
    let toolbarTitle = NSStackView()
    private let heading = NSTextField.label(size: 19, weight: .semibold)
    let matchCount = NSTextField.label(size: 13, color: .secondaryLabelColor, numeric: true)
    let state = NSTextField.label(size: 12, weight: .medium, color: .secondaryLabelColor)
    let banner = NSTextField.label(size: 12, color: .secondaryLabelColor)
    let clear = NSButton()
    private let notice = NSStackView()
    private let container = NSView()
    private let line = NSBox()
    private let message = NSTextField.label(size: 12, color: .systemRed)
    private let warning = NSStackView()
    private var current: NSView?
    var settings: SettingsView? { current as? SettingsView }

    override func loadView() {
        view = NSView()
        line.boxType = .separator
        toolbarTitle.spacing = 7
        toolbarTitle.alignment = .centerY
        for label in [heading, matchCount, state] {
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            toolbarTitle.addArrangedSubview(label)
        }
        clear.bezelStyle = .push
        clear.controlSize = .small
        clear.setContentCompressionResistancePriority(.required, for: .horizontal)
        notice.distribution = .fill
        notice.edgeInsets = .init(top: 10, left: 20, bottom: 10, right: 20)
        banner.setContentHuggingPriority(.defaultLow, for: .horizontal)
        notice.addArrangedSubview(banner)
        notice.addArrangedSubview(clear)
        warning.edgeInsets = .init(top: 6, left: 20, bottom: 6, right: 20)
        warning.addArrangedSubview(message)
        warning.isHidden = true
        // Use the full content height unless there's actual context or an error to display.
        let stack = NSStackView(views: [line, notice, container, warning])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            notice.widthAnchor.constraint(equalTo: stack.widthAnchor),
            warning.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        container.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    func showError(_ text: String?) {
        message.show(text ?? "", hint: text)
        warning.isHidden = text == nil
    }

    func present(_ page: Page, settings: SettingsView? = nil) {
        let settingsPage = page == .settings
        toolbarTitle.edgeInsets = .init(top: 0, left: settingsPage ? 17 : 11, bottom: 0, right: 0)
        heading.show(page.title, hint: page.processList ? tr("Hold Control to freeze the list", "按住 Control 冻结列表") : nil)
        matchCount.show("")
        state.show("")
        line.isHidden = settingsPage
        notice.isHidden = page != .history && page != .startup
        clear.isHidden = page != .history
        clear.title = tr("Clear History…", "清除历史记录…")
        banner.alignment = page == .startup ? .right : .left
        banner.show("")
        showError(nil)
        let next: NSView
        if let settings { next = settings }
        else if page == .performance { next = performance }
        else { next = table; table.configure(page) }
        if next !== current {
            let previousSettings = current as? SettingsView
            current?.removeFromSuperview()
            next.fill(container)
            current = next
            if let settings, let previousSettings {
                view.layoutSubtreeIfNeeded()
                settings.restorePosition(from: previousSettings)
            }
        }
    }
}
