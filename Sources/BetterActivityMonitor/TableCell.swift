import AppKit

/// Workspace can consult Launch Services and the filesystem. Request only visible bundle icons off-main.
private actor IconLoader {
    static let shared = IconLoader()
    func image(for path: String) -> CGImage? {
        var rect = NSRect(x: 0, y: 0, width: 32, height: 32)
        return NSWorkspace.shared.icon(forFile: path).cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
}

final class MonitorCell: NSTableCellView {
    private static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()
    private let label = NSTextField.label()
    private var arrow: NSButton?
    private var count: NSTextField?
    private var icon: NSImageView?
    private var iconPath: String?
    private var iconSymbol: String?
    private var inset: CGFloat = 0
    private var heat = 0
    private let column: Column
    private var displayedID: RowID?
    private var displayedPage: Page?
    private var kind = TableRow.Kind.item
    private var compact = false
    private var dense: Bool { displayedPage == .details || displayedPage == .services }
    private var nameState: (expanded: Bool, count: Int, indent: Bool)?
    var onToggle: (() -> Void)?

    init(_ column: Column) {
        self.column = column
        super.init(frame: .zero)
        identifier = .init(column.rawValue)
        label.alignment = column.numeric ? .right : .left
        textField = label
        addSubview(label)
        if column == .path { label.lineBreakMode = .byTruncatingMiddle }
        if column == .name {
            let count = NSTextField.label(size: 12, color: .secondaryLabelColor, numeric: true)
            self.count = count
            addSubview(count)
            let icon = NSImageView()
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.contentTintColor = .secondaryLabelColor
            self.icon = icon
            imageView = icon
            addSubview(icon)
            let arrow = NSButton(title: "", target: self, action: #selector(toggle))
            arrow.bezelStyle = .disclosure
            arrow.setButtonType(.pushOnPushOff)
            arrow.controlSize = .small
            self.arrow = arrow
            addSubview(arrow)
        }
    }
    required init?(coder: NSCoder) { nil }

    @objc private func toggle() { onToggle?() }

    static func textFrame(in rect: NSRect, name: Bool, dense: Bool) -> NSRect {
        let padding: CGFloat = name ? 2 : dense ? 5 : 8
        return NSRect(x: rect.minX + padding, y: round(rect.midY - 8.5), width: max(1, rect.width - 2 * padding), height: 17)
    }

    override func layout() {
        super.layout()
        var text = Self.textFrame(in: bounds, name: column == .name, dense: dense)
        guard let arrow, let icon, let count else {
            label.frame = text
            return
        }
        var x = text.minX + inset
        if !arrow.isHidden && kind != .section {
            arrow.frame = CGRect(x: x, y: round(bounds.midY - 8), width: 16, height: 16)
            x += 18
        }
        if !icon.isHidden {
            let size: CGFloat = dense ? 14 : 17
            icon.frame = CGRect(x: x, y: round(bounds.midY - size / 2), width: size, height: size)
            x += size + 6
        }
        text.size.width = max(1, text.maxX - x)
        text.origin.x = x
        if !count.isHidden {
            // intrinsicContentSize describes the alignment rect; frames also need the cell's text insets.
            let end = text.maxX
            let naturalWidth = ceil(count.fittingSize.width)
            let available = displayedPage == .startup ? text.width : text.width - naturalWidth - (kind == .section ? 21 : 3)
            text.size.width = min(ceil(label.fittingSize.width), max(1, available))
            let width = min(naturalWidth, max(0, end - text.maxX - 2))
            count.frame = NSRect(x: text.maxX + 2, y: text.minY, width: width, height: text.height)
            if kind == .section {
                arrow.frame = NSRect(x: count.frame.maxX + 2, y: round(bounds.midY - 8), width: 16, height: 16)
            }
        }
        label.frame = text
    }

    override func draw(_ dirtyRect: NSRect) {
        if heat > 0 && backgroundStyle != .emphasized {
            let accent = Preferences.shared[.heatmap] == 1 ? NSColor.systemOrange : NSColor.controlAccentColor
            // A contiguous column tint conveys relative load; individual rounded cells look tappable.
            accent.withAlphaComponent(0.065 + CGFloat(heat - 1) * 0.077).setFill()
            bounds.fill()
            NSColor.separatorColor.withAlphaComponent(0.075).setFill()
            NSRect(x: 0, y: 0, width: 1 / (window?.backingScaleFactor ?? 1), height: bounds.height).fill()
        }
        super.draw(dirtyRect)
    }

    private func setIcon(symbol: String?, path: String?) {
        guard let icon, path != iconPath || symbol != iconSymbol || icon.image == nil else { return }
        iconSymbol = symbol
        iconPath = path
        icon.isHidden = symbol == nil && path == nil
        if let path, let cached = Self.icons.object(forKey: path as NSString) {
            icon.image = cached
            return
        }
        icon.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        guard let path else { return }
        Task { [weak self] in
            guard let cgImage = await IconLoader.shared.image(for: path) else { return }
            let image = NSImage(cgImage: cgImage, size: NSSize(width: 16, height: 16))
            Self.icons.setObject(image, forKey: path as NSString)
            if self?.iconPath == path { self?.icon?.image = image }
        }
    }

    private func configureName(_ row: TableRow, expanded: Bool, indent: Bool) {
        arrow?.isHidden = !row.expandable
        arrow?.state = expanded ? .on : .off
        inset = indent && !row.expandable ? 18 : 0
        let title = row.name
        var symbol: String?
        var iconPath: String?
        count?.isHidden = !row.expandable
        switch row {
        case .section(_, let total):
            count?.show(String(total), hint: tr("Processes in this section", "此分组的进程数"))
        case .process(let item, let child):
            if child && indent { inset = 36 }
            symbol = item.metadata.tier == .system ? "gearshape" : "app.dashed"
            iconPath = item.metadata.bundle
        case .group(let group):
            count?.show("(\(group.children.count))")
            if case .user = group.id { symbol = "person.crop.circle" }
            else {
                iconPath = group.children.first?.metadata.bundle
                symbol = iconPath == nil ? "square.stack" : "app"
            }
        case .history(let item):
            symbol = "app"
            if item.isApp { iconPath = item.path }
        case .startup(let app):
            symbol = "power"
            iconPath = app.bundle?.path
            if app.bundle != nil {
                count?.isHidden = false
                count?.show(app.label, hint: app.label)
            }
        case .service: break
        }
        setIcon(symbol: symbol, path: iconPath)
        label.show(title, hint: displayedPage == .services ? title : row.path ?? title)
        if row.expandable { arrow?.setAccessibilityLabel(title) }
        needsLayout = true
    }

    func configure(_ row: TableRow, page: Page, expanded: Bool, indent: Bool, totalMemory: Metric<UInt64>, diskTotal: Double, logicalCores: Int) {
        let preferences = Preferences.shared
        let isCompact = preferences[.compact] == 1
        let section = row.kind == .section
        let changed = row.id != displayedID || page != displayedPage || row.kind != kind || compact != isCompact
        if changed {
            displayedID = row.id
            displayedPage = page
            kind = row.kind
            compact = isCompact
            let size: CGFloat = section ? 14 : (dense || compact || kind == .child ? 12 : 13)
            let weight: NSFont.Weight = section ? .semibold : .regular
            label.font = column.numeric ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
            if column == .name { label.textColor = .labelColor }
        }
        if column == .name {
            let count: Int = switch row {
            case .group(let group): group.children.count
            case .section(_, let count): count
            default: 1
            }
            if changed || nameState?.count != count || nameState?.expanded != expanded || nameState?.indent != indent {
                configureName(row, expanded: expanded, indent: indent)
                nameState = (expanded, count, indent)
            }
            return
        }
        var intensity: Double?
        if section {
            label.show("")
        } else if case .history(let item) = row {
            switch column {
            case .cpuTime:
                history(item.cpuSeconds, missing: item.cpuUnavailableCount, Format.duration)
                intensity = item.cpuSeconds.value.map { $0 / 60 }
            case .disk:
                history(item.diskBytes, missing: max(item.readUnavailableCount, item.writeUnavailableCount), Format.bytes)
                intensity = item.diskBytes.value.map { Double($0) / 1_048_576 }
            case .network: label.show("—", hint: MetricAvailability.unsupported.explanation)
            default: text(row)
            }
        } else if case .service(let job) = row, column == .pid {
            label.show(job.pid, String.init)
        } else if case .startup(let app) = row, column == .status {
            label.show(row.status, hint: app.enabled.availability.explanation)
        } else if column == .impact {
            label.show("—", hint: tr("macOS does not rate LaunchAgent startup impact.", "macOS 不提供启动代理的启动影响评级。"))
        } else if let usage = row.usage {
            switch column {
            case .cpu:
                label.show(usage.cpu) { Format.processCPU($0, cores: logicalCores) }
                intensity = usage.cpu.value
            case .memory:
                let share = usage.memory.flatMap { used in totalMemory.map { Double(used) / Double($0) * 100 } }
                if preferences[.memoryPercent] == 1 { label.show(share, Format.percent) }
                else { label.show(usage.memory, Format.bytes) }
                intensity = share.value
            case .disk:
                if preferences[.diskPercent] == 1 {
                    let share = usage.diskRate.flatMap { rate -> Metric<Double> in
                        diskTotal > 0 ? .available(min(100, rate / diskTotal * 100)) : .unavailable(.notApplicable)
                    }
                    label.show(share, Format.percent)
                } else { label.show(usage.diskRate, Format.rate) }
                intensity = usage.diskRate.value.map { $0 / 1_048_576 }
            case .gpu:
                label.show("—", hint: tr("No GPU usage counter per process in libproc.", "libproc 不提供单个进程的 GPU 使用率。"))
            case .network:
                label.show("—", hint: tr("macOS does not provide per-process network rates through libproc.", "macOS 的 libproc 不提供单个进程的网络速率。"))
            case .power: label.show(usage.power) { String(format: "%.3f W", $0) }
            case .read: label.show(usage.readRate, Format.rate)
            case .write: label.show(usage.writeRate, Format.rate)
            default:
                if let item = row.process {
                    switch column {
                    case .pid: label.show(String(item.id.pid))
                    case .parent: label.show(String(item.parent))
                    case .nice: label.show(String(item.nice))
                    case .cpuTime: label.show(item.cpuTime, Format.duration)
                    case .threads: label.show(item.threads, String.init)
                    case .files: label.show(item.files, String.init)
                    case .path: label.show(item.metadata.path) { $0 }
                    default: text(row)
                    }
                } else { text(row) }
            }
        } else { text(row) }
        let muted = label.stringValue == "—" || column == .path || (column == .status && page.processList)
        let color: NSColor = muted ? .secondaryLabelColor : .labelColor
        if label.textColor != color { label.textColor = color }
        let level = section || preferences[.heatmap] == 2 ? 0 : heatLevel(intensity, page: page)
        if heat != level { heat = level; needsDisplay = true }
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
        label.show(metric, format)
        if missing > 0 && metric.value != nil {
            label.toolTip = tr("Total of observed values. Missing samples: ", "仅合计有效值，缺失样本数：") + String(missing)
        }
    }

    private func text(_ row: TableRow) {
        let value = row.text(column)
        label.show(value ?? "—", hint: value ?? MetricAvailability.notApplicable.explanation)
    }
}
