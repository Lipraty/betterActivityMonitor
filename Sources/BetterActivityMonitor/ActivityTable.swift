import AppKit

/// AppKit handles the header, sort indicators, resizing, highlighting and accessibility.
/// Only add the resource total and match the caption's inset to the body cells.
private final class MonitorHeader: NSTableHeaderView {
    static let captionHeight: CGFloat = 27
    let summary: Bool
    let dense: Bool
    private let value = NSTextFieldCell(textCell: "")
    private var totals: [NSUserInterfaceItemIdentifier: String] = [:]

    init(width: CGFloat, summary: Bool, dense: Bool) {
        self.summary = summary
        self.dense = dense
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: summary ? 48 : Self.captionHeight))
        value.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        value.textColor = .labelColor
        value.alignment = .right
        value.lineBreakMode = .byTruncatingTail
        value.usesSingleLineMode = true
    }
    required init?(coder: NSCoder) { nil }

    // A tall two-line header otherwise starts a large graphics pool for a small strip of text.
    override var wantsUpdateLayer: Bool { summary }

    override func updateLayer() {
        guard let layer, !bounds.isEmpty else { return }
        let scale = window?.backingScaleFactor ?? layer.contentsScale
        guard let context = CGContext(data: nil, width: Int(ceil(bounds.width * scale)),
                                      height: Int(ceil(bounds.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        context.scaleBy(x: scale, y: scale)
        if isFlipped {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: isFlipped)
        super.draw(bounds)
        NSGraphicsContext.restoreGraphicsState()
        layer.contents = context.makeImage()
    }

    func update(_ text: String, column: NSTableColumn, index: Int) {
        guard totals[column.identifier] != text else { return }
        totals[column.identifier] = text
        setNeedsDisplay(headerRect(ofColumn: index))
    }

    func drawTotal(for column: NSTableColumn, in frame: NSRect) {
        guard let text = totals[column.identifier] else { return }
        value.stringValue = text
        value.drawInterior(withFrame: frame, in: self)
    }
}

// AppKit copies header cells to draw the padding outside inset columns; keep the data on the header.
private final class MonitorHeaderCell: NSTableHeaderCell {
    private var numericFrame: NSRect = .zero

    override func draw(withFrame frame: NSRect, in view: NSView) {
        // Move the entire native bezel, not just its text. A tall, single-line bezel
        // otherwise paints its bottom separator through the second line.
        let caption = frame.divided(atDistance: MonitorHeader.captionHeight, from: .maxYEdge).slice
        super.draw(withFrame: caption, in: view)
    }

    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        guard !stringValue.isEmpty, let header = view as? MonitorHeader, let columns = header.tableView?.tableColumns else { return }
        let index = header.column(at: NSPoint(x: frame.midX, y: frame.midY))
        guard columns.indices.contains(index) else { return }
        let column = columns[index]
        // AppKit already accounts for the leading inset, but includes the trailing
        // gutter in the last bezel. Keep its caption and total inside the body column.
        var body = frame
        if index != 0 { body.size.width = column.width }
        let name = column.identifier.rawValue == Column.name.rawValue
        let text = MonitorCell.textFrame(in: body, name: name, dense: header.dense)
        if header.summary {
            header.drawTotal(for: column, in: NSRect(x: text.minX, y: 5, width: text.width, height: 19))
        }
        let caption = NSRect(x: text.minX, y: frame.minY, width: text.width, height: frame.height)
        numericFrame = alignment == .right ? caption : .zero
        super.drawInterior(withFrame: caption, in: view)
        numericFrame = .zero
    }

    override func drawingRect(forBounds bounds: NSRect) -> NSRect {
        // Reserve the native arrow's space on the leading side of a right-aligned number.
        guard numericFrame.width > bounds.width else { return super.drawingRect(forBounds: bounds) }
        let room = min(numericFrame.width, sortIndicatorRect(forBounds: numericFrame).width + 5)
        return super.drawingRect(forBounds: numericFrame.divided(atDistance: room, from: .minXEdge).remainder)
    }

    override func drawSortIndicator(withFrame frame: NSRect, in view: NSView, ascending: Bool, priority: Int) {
        var bounds = frame
        if alignment == .right {
            let indicator = sortIndicatorRect(forBounds: frame)
            let leading = frame.maxX - ceil(attributedStringValue.size().width) - indicator.width - 6
            bounds.origin.x += max(frame.minX, leading) - indicator.minX
        }
        super.drawSortIndicator(withFrame: bounds, in: view, ascending: ascending, priority: priority)
    }
}

private extension Page {
    var interactiveNames: Bool { self == .processes || self == .users || self == .startup }
}

/// Draw the read-only columns in a single pass. Keep the interactive name cell native.
private final class ActivityRow: NSTableRowView, NSViewToolTipOwner {
    // Dense rows have no heat map. Keep their backing store just tall enough for the text,
    // and let AppKit draw the alternating background and selection across the full row.
    private final class TextBand: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            (superview as? ActivityRow)?.drawValues(in: self)
        }
    }

    private var band: TextBand?
    private var canvas: NSView { band ?? self }
    private weak var table: NSTableView?
    private var icon: RowIcon?
    private var cells: [NSUserInterfaceItemIdentifier: TableValue] = [:]

    func prepare(in list: NSTableView, page: Page) {
        table = list
        if page == .details || page == .services, band == nil {
            let text = TextBand()
            text.translatesAutoresizingMaskIntoConstraints = false
            addSubview(text)
            band = text
        }
        if page == .details || page == .history, icon == nil {
            let image = RowIcon()
            image.translatesAutoresizingMaskIntoConstraints = false
            icon = image
            addSubview(image)
        }
        let columns = list.tableColumns
        for (id, cell) in cells where !columns.contains(where: { $0.identifier == id }) {
            cell.view?.removeFromSuperview()
            cells.removeValue(forKey: id)
        }
        for column in columns {
            let id = column.identifier
            guard let field = Column(rawValue: id.rawValue), !page.interactiveNames || field != .name else { continue }
            if cells[id] == nil { cells[id] = TableValue(field) }
            cells[id]?.view?.setAccessibilityLabel(column.title)
        }
        needsLayout = true
    }

    func update(_ row: TableRow, page: Page, totalMemory: Metric<UInt64>, diskTotal: Double) {
        icon?.update(row)
        for cell in cells.values {
            let hadHint = cell.hint != nil
            if cell.configure(row, page: page, totalMemory: totalMemory, diskTotal: diskTotal) {
                canvas.setNeedsDisplay(cell.frame)
            }
            if hadHint != (cell.hint != nil) { needsLayout = true }
        }
    }

    override func layout() {
        super.layout()
        guard let table else { return }
        if let band {
            let inset = max(0, floor((bounds.height - 17) / 2))
            let rect = bounds.insetBy(dx: 0, dy: inset)
            if band.frame != rect {
                band.frame = rect
                band.bounds = rect
                band.needsDisplay = true
            }
        }
        removeAllToolTips()
        for (index, column) in table.tableColumns.enumerated() {
            guard let cell = cells[column.identifier] else { continue }
            let x = convert(table.rect(ofColumn: index), from: table).minX
            let frame = NSRect(x: x, y: 0, width: column.width, height: bounds.height)
            if let icon, cell.column == .name {
                let size: CGFloat = bounds.height <= 21 ? 14 : 17
                icon.frame = NSRect(x: x + 2, y: round(bounds.midY - size / 2), width: size, height: size)
            }
            if frame != cell.frame {
                cell.frame = frame
                cell.view?.frame = frame
                canvas.needsDisplay = true
            }
            if cell.hint != nil { addToolTip(frame, owner: self, userData: nil) }
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        cells.values.first { $0.frame.contains(point) }?.hint ?? ""
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if band == nil { drawValues(in: self) }
    }

    private func drawValues(in view: NSView) {
        for cell in cells.values where view.needsToDraw(cell.frame) { cell.draw(in: self, icon: icon != nil) }
    }

    override var isSelected: Bool { didSet { if oldValue != isSelected { canvas.needsDisplay = true } } }
    override var isEmphasized: Bool { didSet { if oldValue != isEmphasized { canvas.needsDisplay = true } } }

    func valueView(for column: NSTableColumn) -> NSView? {
        guard let cell = cells[column.identifier] else { return nil }
        if let view = cell.view { return view }
        // Only materialize a view if AppKit or an accessibility client asks for this column.
        let view = NSView(frame: cell.frame)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.staticText)
        view.setAccessibilityLabel(column.title)
        view.setAccessibilityValue(cell.string)
        view.toolTip = cell.hint
        addSubview(view)
        cell.view = view
        return view
    }

    override func accessibilityChildren() -> [Any]? {
        for column in table?.tableColumns ?? [] { _ = valueView(for: column) }
        return super.accessibilityChildren()
    }
}

private final class ActivityList: NSTableView {
    var contextualMenu: ((Int) -> NSMenu?)?
    var toggleDisclosure: ((Bool) -> Bool)?

    override func view(atColumn column: Int, row: Int, makeIfNecessary make: Bool) -> NSView? {
        if let view = super.view(atColumn: column, row: row, makeIfNecessary: make) { return view }
        guard tableColumns.indices.contains(column),
              let view = rowView(atRow: row, makeIfNecessary: make) as? ActivityRow else { return nil }
        return view.valueView(for: tableColumns[column])
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        guard clicked >= 0, delegate?.tableView?(self, shouldSelectRow: clicked) != false else { return nil }
        selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        return contextualMenu?(clicked)
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 123 || event.keyCode == 124), toggleDisclosure?(event.keyCode == 124) == true { return }
        super.keyDown(with: event)
    }
}

final class ActivityTable: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let list = ActivityList()
    private let scroll = NSScrollView()
    private let empty = NSTextField.label(size: 14, color: .secondaryLabelColor)
    private var page: Page = .processes
    private var projection = TableProjection()
    private var snapshot: Snapshot?
    private var records: [TableRow] = []
    private var diskTotal = 0.0
    private var compact = false
    private var chinese = false
    private var outline = false
    private var updating = false
    private(set) var rows = [TableRow]()
    var onSelection: (() -> Void)?
    var onOpen: ((TableRow) -> Void)?
    var onMenu: ((TableRow) -> NSMenu?)?

    var selected: TableRow? {
        guard !isHidden, !scroll.isHidden, rows.indices.contains(list.selectedRow) else { return nil }
        return rows[list.selectedRow]
    }
    var displayedProcesses: [ProcessSample] { snapshot?.processes ?? [] }
    var matchedCount: Int { projection.matchedCount }
    var totalCount: Int { projection.totalCount }
    var search: String {
        get { projection.query }
        set {
            projection.query = newValue
            if !scroll.isHidden { project() }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = list
        scroll.fill(self)
        list.style = .inset
        list.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        list.allowsMultipleSelection = false
        list.dataSource = self
        list.delegate = self
        list.target = self
        list.doubleAction = #selector(open)
        list.contextualMenu = { [weak self] index in
            guard let self, rows.indices.contains(index) else { return nil }
            return onMenu?(rows[index])
        }
        list.toggleDisclosure = { [weak self] expand in
            guard let self, let row = selected, row.expandable else { return false }
            if projection.expanded(row.id) != expand { toggle(row.id) }
            return true
        }
        empty.alignment = .center
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -36),
        ])
    }
    required init?(coder: NSCoder) { nil }

    // Keep reusable row views and their geometry, but release the source arrays when hidden.
    func releaseSource() {
        snapshot = nil
        records = []
    }

    func configure(_ page: Page) {
        updating = true
        defer { updating = false }
        projection = TableProjection()
        releaseSource()
        list.deselectAll(nil)
        // The sticky header covers the first row at document origin zero.
        let top = NSPoint(x: 0, y: -scroll.contentView.contentInsets.top)
        if scroll.contentView.bounds.origin != top { list.scroll(top) }
        empty.show(tr("Loading…", "正在载入…"))
        empty.isHidden = false
        // Keep materialized cells for the next projection, but never expose old rows while loading.
        scroll.isHidden = true
        let fields = Column.all(for: page)
        let preferences = Preferences.shared
        let descriptor = NSSortDescriptor(key: Column.name.rawValue, ascending: true)
        if self.page == page, compact == (preferences[.compact] == 1), chinese == preferences.chinese,
           list.tableColumns.elementsEqual(fields, by: { $0.identifier.rawValue == $1.rawValue }) {
            if list.sortDescriptors != [descriptor] { list.sortDescriptors = [descriptor] }
            return
        }
        self.page = page
        chinese = preferences.chinese
        rows = []
        list.reloadData()
        for column in list.tableColumns { list.removeTableColumn(column) }
        let summary = page == .processes || page == .users
        compact = preferences[.compact] == 1
        outline = false
        let dense = page == .details || page == .services
        list.usesAlternatingRowBackgroundColors = dense
        list.rowHeight = dense ? (compact ? 18 : 21) : (compact ? 22 : 28)
        list.intercellSpacing = .zero
        list.headerView = MonitorHeader(width: list.bounds.width, summary: summary, dense: dense)
        for field in fields {
            let column = NSTableColumn(identifier: .init(field.rawValue))
            column.headerCell = MonitorHeaderCell(textCell: "")
            if field == .name && page == .users { column.title = Column.user.title }
            else if field == .disk && page == .history { column.title = tr("Disk I/O", "磁盘读写") }
            else { column.title = field.title }
            column.minWidth = field == .name ? (page == .services ? 224 : 154) : (summary && field.numeric ? 72 : 44)
            column.width = field.width(page)
            column.headerCell.alignment = field.numeric ? .right : .left
            if field != .network && field != .gpu && field != .impact {
                column.sortDescriptorPrototype = NSSortDescriptor(key: field.rawValue, ascending: !field.numeric || field == .pid)
            }
            list.addTableColumn(column)
        }
        list.sortDescriptors = [descriptor]
        if let first = list.tableColumns.first, page != .details {
            let width = list.tableColumns.dropFirst().reduce(0) { $0 + $1.width }
            let inset = list.rect(ofColumn: 0).maxX - first.width
            first.width = max(first.minWidth, scroll.contentSize.width - width - 2 * inset)
        }
        list.setAccessibilityLabel(page.title)
        list.reloadData()
    }

    func update(_ snapshot: Snapshot) {
        self.snapshot = snapshot
        if page == .history {
            let all = Preferences.shared[.historyAll] == 1
            records = snapshot.history.compactMap { all || $0.isApp ? .history($0) : nil }
        } else if page == .processes || page == .users {
            updateHeaders(snapshot.system)
            if Preferences.shared[.diskPercent] == 1 {
                diskTotal = 0
                for row in snapshot.processes {
                    if let value = row.usage.diskRate.value { diskTotal += value }
                }
            }
        }
        project()
    }

    private func updateHeaders(_ sample: SystemSample) {
        guard let header = list.headerView as? MonitorHeader else { return }
        for (index, column) in list.tableColumns.enumerated() {
            let resource: Resource
            switch Column(rawValue: column.identifier.rawValue) {
            case .cpu: resource = .cpu
            case .memory: resource = .memory
            case .disk: resource = .disk
            case .network: resource = .network
            case .gpu: resource = .gpu
            default: continue
            }
            let metric = resource.headline(sample)
            let summary = metric.value.map { resource.isRate ? Format.rate($0) : String(format: "%.0f%%", $0) } ?? "—"
            let hint = metric.availability.explanation ?? (resource == .cpu ? tr("CPU normalized to all cores", "CPU 按所有核心归一化") : nil)
            if column.headerToolTip != hint { column.headerToolTip = hint }
            header.update(summary, column: column, index: index)
        }
    }

    func expandAll(_ expand: Bool) {
        projection.expandAll(expand)
        project()
    }

    func update(records: [TableRow]) {
        self.records = records
        project()
    }

    func select(_ id: RowID) {
        guard !scroll.isHidden, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        list.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        list.scrollRowToVisible(index)
    }

    private func toggle(_ id: RowID) {
        projection.toggle(id)
        project()
    }

    @objc private func open() {
        guard let selected else { return }
        if selected.expandable { toggle(selected.id) } else { onOpen?(selected) }
    }

    private func project() {
        guard !updating else { return }
        let selection = selected?.id
        let previous = rows
        let count = previous.count
        let wasOutline = outline
        if page.processList {
            guard let snapshot else { return }
            outline = page == .users || (page == .processes && Preferences.shared[.grouped] == 1)
            rows = projection.processes(snapshot.processes, page: page, grouped: outline, sessions: snapshot.sessions)
        } else {
            rows = projection.rows(records)
        }
        updating = true
        var resized = IndexSet()
        if outline || wasOutline {
            for index in 0..<min(rows.count, count) where previous[index].kind != rows[index].kind {
                resized.insert(index)
            }
        }
        if count != rows.count && (count == 0 || rows.isEmpty) {
            list.reloadData()
        } else if rows.count != count || !resized.isEmpty {
            // noteNumberOfRowsChanged animates even when only off-screen PIDs came or went.
            // Keep the visible rows in place and adjust the tail without a display-link animation.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                if rows.count > count {
                    list.insertRows(at: IndexSet(integersIn: count..<rows.count), withAnimation: [])
                } else if rows.count < count {
                    list.removeRows(at: IndexSet(integersIn: rows.count..<count), withAnimation: [])
                }
                if !resized.isEmpty { list.noteHeightOfRows(withIndexesChanged: resized) }
            }
        }
        // Update only cells AppKit has materialized. Keeping the row views avoids selection flicker
        // and rebuilding the accessibility tree every second when the data is re-sorted.
        list.enumerateAvailableRowViews { [self] rowView, index in
            guard rows.indices.contains(index), let view = rowView as? ActivityRow else { return }
            populate(view, with: rows[index])
        }
        if let selection, let index = rows.firstIndex(where: { $0.id == selection }) {
            if index != list.selectedRow { list.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        } else if list.selectedRow >= 0 { list.deselectAll(nil) }
        if empty.isHidden == rows.isEmpty { empty.isHidden = !rows.isEmpty }
        if scroll.isHidden {
            scroll.isHidden = false
            if !rows.isEmpty, list.visibleRect.minY + scroll.contentView.contentInsets.top > list.rect(ofRow: 0).minY {
                list.scrollRowToVisible(0)
            }
        }
        if rows.isEmpty {
            empty.show(!search.isEmpty ? tr("No matching results", "没有匹配的结果") :
                (page == .history ? tr("No usage recorded yet", "尚未记录用量") : tr("No items", "没有项目")))
        }
        updating = false
        onSelection?()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].kind != .section
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard outline else { return tableView.rowHeight }
        switch rows[row].kind {
        case .section: return compact ? 31 : 38
        case .child: return compact ? 20 : 23
        case .item: return tableView.rowHeight
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("ActivityRow")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? ActivityRow ?? ActivityRow()
        view.identifier = id
        return view
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        guard let view = rowView as? ActivityRow, rows.indices.contains(row) else { return }
        view.prepare(in: tableView, page: page)
        populate(view, with: rows[row])
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        list.enumerateAvailableRowViews { view, _ in view.needsLayout = true }
    }

    func tableViewColumnDidMove(_ notification: Notification) {
        list.enumerateAvailableRowViews { view, _ in view.needsLayout = true }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard page.interactiveNames,
              let identifier = tableColumn?.identifier, identifier.rawValue == Column.name.rawValue,
              rows.indices.contains(row) else { return nil }
        return tableView.makeView(withIdentifier: identifier, owner: nil) as? MonitorCell ?? MonitorCell(frame: .zero)
    }

    private func populate(_ view: ActivityRow, with row: TableRow) {
        let memory = snapshot?.system.memory.totalBytes ?? .unavailable(.temporarilyUnavailable)
        view.update(row, page: page, totalMemory: memory, diskTotal: diskTotal)
        guard page.interactiveNames else { return }
        let name = list.column(withIdentifier: .init(Column.name.rawValue))
        guard name >= 0, let cell = view.view(atColumn: name) as? MonitorCell else { return }
        cell.configure(row, page: page, expanded: row.expandable && projection.expanded(row.id), indent: outline)
        if row.expandable {
            cell.onToggle = { [weak self, id = row.id] in self?.toggle(id) }
        } else { cell.onToggle = nil }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !updating, let descriptor = tableView.sortDescriptors.first,
              let key = descriptor.key, let field = Column(rawValue: key) else { return }
        projection.column = field
        projection.ascending = descriptor.ascending
        list.headerView?.needsDisplay = true
        project()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !updating { onSelection?() }
    }
}
