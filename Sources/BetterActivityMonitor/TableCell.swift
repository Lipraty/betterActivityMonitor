import AppKit

/// Workspace can consult Launch Services and the filesystem. Request only visible bundle icons off-main.
private actor IconLoader {
    static let shared = IconLoader()
    func image(for path: String) -> CGImage? {
        var rect = NSRect(x: 0, y: 0, width: 32, height: 32)
        return NSWorkspace.shared.icon(forFile: path).cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}

final class RowIcon: NSImageView {
    private static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()
    private var iconPath: String?
    private var iconSymbol: String?

    func update(_ row: TableRow) {
        var symbol: String?
        var path: String?
        switch row {
        case .section, .service: break
        case .process(let item, _):
            symbol = item.metadata.tier == .system ? "gearshape" : "app.dashed"
            path = item.metadata.bundle
        case .group(let group):
            if case .user = group.id { symbol = "person.crop.circle" }
            else {
                path = group.children.first?.metadata.bundle
                symbol = path == nil ? "square.stack" : "app"
            }
        case .history(let item):
            symbol = "app"
            if item.isApp { path = item.path }
        case .startup(let app):
            symbol = "power"
            path = app.bundle?.path
        }
        if isHidden != (symbol == nil) { isHidden = symbol == nil }
        guard !isHidden, path != iconPath || symbol != iconSymbol || image == nil else { return }
        imageScaling = .scaleProportionallyUpOrDown
        contentTintColor = .secondaryLabelColor
        iconSymbol = symbol
        iconPath = path
        if let path, let cached = Self.icons.object(forKey: path as NSString) {
            image = cached
            return
        }
        image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        guard let path else { return }
        Task { [weak self] in
            guard let cgImage = await IconLoader.shared.image(for: path) else { return }
            let image = NSImage(cgImage: cgImage, size: NSSize(width: 16, height: 16))
            Self.icons.setObject(image, forKey: path as NSString)
            if self?.iconPath == path { self?.image = image }
        }
    }
}

final class MonitorCell: NSTableCellView {
    private var arrow: NSButton?
    private var count: NSTextField?
    private let icon = RowIcon()
    private var inset: CGFloat = 0
    private var displayedID: RowID?
    private var displayedPage: Page?
    private var kind = TableRow.Kind.item
    private var compact = false
    private var nameState: (expanded: Bool, count: Int, indent: Bool)?
    var onToggle: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = .init(Column.name.rawValue)
        let label = NSTextField.label()
        textField = label
        addSubview(label)
        imageView = icon
        addSubview(icon)
    }
    required init?(coder: NSCoder) { nil }

    @objc private func toggle() { onToggle?() }

    static func textFrame(in rect: NSRect, name: Bool, dense: Bool) -> NSRect {
        let padding: CGFloat = name ? 2 : dense ? 5 : 8
        return NSRect(x: rect.minX + padding, y: round(rect.midY - 8.5), width: max(1, rect.width - 2 * padding), height: 17)
    }

    override func layout() {
        super.layout()
        guard let label = textField else { return }
        var text = Self.textFrame(in: bounds, name: true, dense: false)
        var x = text.minX + inset
        if let arrow, !arrow.isHidden && kind != .section {
            arrow.frame = CGRect(x: x, y: round(bounds.midY - 8), width: 16, height: 16)
            x += 18
        }
        if !icon.isHidden {
            let size: CGFloat = 17
            icon.frame = CGRect(x: x, y: round(bounds.midY - size / 2), width: size, height: size)
            x += size + 6
        }
        text.size.width = max(1, text.maxX - x)
        text.origin.x = x
        if let count, !count.isHidden {
            // intrinsicContentSize describes the alignment rect; frames also need the cell's text insets.
            let end = text.maxX
            let naturalWidth = ceil(count.fittingSize.width)
            let available = displayedPage == .startup ? text.width : text.width - naturalWidth - (kind == .section ? 21 : 3)
            text.size.width = min(ceil(label.fittingSize.width), max(1, available))
            let width = min(naturalWidth, max(0, end - text.maxX - 2))
            count.frame = NSRect(x: text.maxX + 2, y: text.minY, width: width, height: text.height)
            if kind == .section {
                arrow?.frame = NSRect(x: count.frame.maxX + 2, y: round(bounds.midY - 8), width: 16, height: 16)
            }
        }
        label.frame = text
    }

    private func configureName(_ row: TableRow, expanded: Bool, indent: Bool) {
        if row.expandable && arrow == nil {
            let button = NSButton(frame: .zero)
            button.title = ""
            button.target = self
            button.action = #selector(toggle)
            button.bezelStyle = .disclosure
            button.setButtonType(.pushOnPushOff)
            button.controlSize = .small
            arrow = button
            addSubview(button)
        }
        arrow?.isHidden = !row.expandable
        arrow?.state = expanded ? .on : .off
        inset = indent && !row.expandable ? 18 : 0
        let title = row.name
        if count == nil && (row.expandable || displayedPage == .startup) {
            let field = NSTextField.label(size: 12, color: .secondaryLabelColor, numeric: true)
            count = field
            addSubview(field)
        }
        count?.isHidden = !row.expandable
        switch row {
        case .section(_, let total):
            count?.show(String(total), hint: tr("Processes in this section", "此分组的进程数"))
        case .process(_, let child):
            if child && indent { inset = 36 }
        case .group(let group):
            count?.show("(\(group.children.count))")
        case .startup(let app) where app.bundle != nil:
            count?.isHidden = false
            count?.show(app.label, hint: app.label)
        default: break
        }
        icon.update(row)
        textField?.show(title, hint: row.path ?? title)
        if row.expandable { arrow?.setAccessibilityLabel(title) }
        needsLayout = true
    }

    func configure(_ row: TableRow, page: Page, expanded: Bool, indent: Bool) {
        let isCompact = Preferences.shared[.compact] == 1
        let styleChanged = page != displayedPage || row.kind != kind || compact != isCompact
        if styleChanged {
            displayedPage = page
            kind = row.kind
            compact = isCompact
            let section = kind == .section
            let size: CGFloat = section ? 14 : (compact || kind == .child ? 12 : 13)
            textField?.font = .systemFont(ofSize: size, weight: section ? .semibold : .regular)
        }
        let count: Int = switch row {
        case .group(let group): group.children.count
        case .section(_, let count): count
        default: 1
        }
        if styleChanged || row.id != displayedID || nameState?.count != count || nameState?.expanded != expanded
            || nameState?.indent != indent || textField?.stringValue != row.name {
            displayedID = row.id
            configureName(row, expanded: expanded, indent: indent)
            nameState = (expanded, count, indent)
        }
    }
}

@MainActor final class TableValue {
    let column: Column
    var frame = NSRect.zero
    var view: NSView?
    private(set) var hint: String?
    private(set) var string = ""
    private var heat = 0
    private var muted = false
    private var dense = false
    private var font: NSFont?

    init(_ column: Column) { self.column = column }

    private func show(_ text: String, hint: String? = nil) {
        string = text
        self.hint = hint
    }

    private func show<T>(_ metric: Metric<T>, _ format: (T) -> String) {
        show(metric.value.map(format) ?? "—", hint: metric.availability.explanation)
    }

    func configure(_ row: TableRow, page: Page, totalMemory: Metric<UInt64>, diskTotal: Double) -> Bool {
        let preferences = Preferences.shared
        let section = row.kind == .section
        dense = page == .details || page == .services
        let size: CGFloat = section ? 14 : (dense || preferences[.compact] == 1 || row.kind == .child ? 12 : 13)
        let styleChanged = font?.pointSize != size
        if styleChanged {
            let weight: NSFont.Weight = section ? .semibold : .regular
            font = column.numeric ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        }
        let oldText = string
        let oldHeat = heat
        var intensity: Double?
        if column == .name {
            show(row.name, hint: page == .services ? row.name : row.path ?? row.name)
        } else if section {
            show("")
        } else if case .history(let item) = row {
            switch column {
            case .cpuTime:
                history(item.cpuSeconds, missing: item.cpuUnavailableCount, Format.duration)
                intensity = item.cpuSeconds.value.map { $0 / 60 }
            case .disk:
                history(item.diskBytes, missing: max(item.readUnavailableCount, item.writeUnavailableCount), Format.bytes)
                intensity = item.diskBytes.value.map { Double($0) / 1_048_576 }
            case .network: show("—", hint: MetricAvailability.unsupported.explanation)
            default: text(row)
            }
        } else if case .service(let job) = row, column == .pid {
            show(job.pid, String.init)
        } else if case .startup(let app) = row, column == .status {
            show(row.status, hint: app.enabled.availability.explanation)
        } else if column == .impact {
            show("—", hint: tr("macOS does not rate LaunchAgent startup impact.", "macOS 不提供启动代理的启动影响评级。"))
        } else if let usage = row.usage {
            switch column {
            case .cpu:
                show(usage.cpu, Format.percent)
                intensity = usage.cpu.value
            case .memory:
                let share = usage.memory.flatMap { used in totalMemory.map { Double(used) / Double($0) * 100 } }
                if preferences[.memoryPercent] == 1 { show(share, Format.percent) }
                else { show(usage.memory, Format.bytes) }
                intensity = share.value
            case .disk:
                if preferences[.diskPercent] == 1 {
                    let share = usage.diskRate.flatMap { rate -> Metric<Double> in
                        diskTotal > 0 ? .available(min(100, rate / diskTotal * 100)) : .unavailable(.notApplicable)
                    }
                    show(share, Format.percent)
                } else { show(usage.diskRate, Format.rate) }
                intensity = usage.diskRate.value.map { $0 / 1_048_576 }
            case .gpu:
                show("—", hint: tr("No GPU usage counter per process in libproc.", "libproc 不提供单个进程的 GPU 使用率。"))
            case .network:
                show("—", hint: tr("macOS does not provide per-process network rates through libproc.", "macOS 的 libproc 不提供单个进程的网络速率。"))
            case .power: show(usage.power) { String(format: "%.3f W", $0) }
            case .read: show(usage.readRate, Format.rate)
            case .write: show(usage.writeRate, Format.rate)
            default:
                if let item = row.process {
                    switch column {
                    case .pid: show(String(item.id.pid))
                    case .parent: show(String(item.parent))
                    case .nice: show(String(item.nice))
                    case .cpuTime: show(item.cpuTime, Format.duration)
                    case .threads: show(item.threads, String.init)
                    case .files: show(item.files, String.init)
                    case .path: show(item.metadata.path) { $0 }
                    default: text(row)
                    }
                } else { text(row) }
            }
        } else { text(row) }
        muted = column != .name && string == "—" || column == .path || (column == .status && page.processList)
        heat = section || preferences[.heatmap] == 2 ? 0 : heatLevel(intensity, page: page)
        if let view {
            if oldText != string { view.setAccessibilityValue(string) }
            if view.toolTip != hint { view.toolTip = hint }
        }
        return string != oldText || heat != oldHeat || styleChanged
    }

    func draw(in row: NSTableRowView, icon: Bool) {
        let style = row.interiorBackgroundStyle
        if heat > 0 && style != .emphasized {
            let accent = Preferences.shared[.heatmap] == 1 ? NSColor.systemOrange : NSColor.controlAccentColor
            accent.withAlphaComponent(0.065 + CGFloat(heat - 1) * 0.077).setFill()
            frame.fill()
            NSColor.separatorColor.withAlphaComponent(0.075).setFill()
            NSRect(x: frame.minX, y: 0, width: 1 / (row.window?.backingScaleFactor ?? 1), height: frame.height).fill()
        }
        guard !string.isEmpty, let font else { return }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let color: NSColor = style == .emphasized ? .alternateSelectedControlTextColor :
            (muted ? .secondaryLabelColor : .labelColor)
        var rect = MonitorCell.textFrame(in: frame, name: column == .name, dense: dense)
        if column == .name && icon {
            rect = rect.divided(atDistance: dense ? 20 : 23, from: .minXEdge).remainder
        }
        rect = rect.insetBy(dx: 2, dy: 0)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        if CTLineGetTypographicBounds(line, nil, nil, nil) > rect.width {
            let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            guard let clipped = CTLineCreateTruncatedLine(line, rect.width, column == .path ? .middle : .end, token) else { return }
            line = clipped
        }
        let x = rect.minX + (column.numeric ? CTLineGetPenOffsetForFlush(line, 1, rect.width) : 0)
        let matrix = context.textMatrix
        defer { context.textMatrix = matrix }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: rect.minY + 2 + ceil(font.ascender))
        CTLineDraw(line, context)
    }

    private func heatLevel(_ value: Double?, page: Page) -> Int {
        guard (page == .processes || page == .users || page == .history), column.numeric else { return 0 }
        // The base tint marks resource columns, including unavailable cells, not a measured zero.
        guard let value else { return 1 }
        if page == .history {
            if column == .cpuTime { return value < 1 ? 1 : value < 10 ? 2 : value < 60 ? 3 : value < 360 ? 4 : 5 }
            return value < 10 ? 1 : value < 100 ? 2 : value < 1024 ? 3 : value < 10240 ? 4 : 5
        }
        if column == .disk { return value < 1 ? 1 : value < 10 ? 2 : value < 50 ? 3 : value < 150 ? 4 : 5 }
        return value < 0.1 ? 1 : value < 1 ? 2 : value < 3 ? 3 : value < 8 ? 4 : 5
    }

    private func history<T>(_ metric: Metric<T>, missing: UInt64, _ format: (T) -> String) {
        show(metric, format)
        if missing > 0 && metric.value != nil {
            self.hint = tr("Total of observed values. Missing samples: ", "仅合计有效值，缺失样本数：") + String(missing)
        }
    }

    private func text(_ row: TableRow) {
        let value = row.text(column)
        show(value ?? "—", hint: value ?? MetricAvailability.notApplicable.explanation)
    }
}
