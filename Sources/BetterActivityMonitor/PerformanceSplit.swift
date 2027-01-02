import AppKit
import os

enum ResourceTarget: Equatable {
    case cpu, memory, disk(UInt64?), network(String?), gpu

    var resource: Resource {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .disk: .disk
        case .network: .network
        case .gpu: .gpu
        }
    }
    var diskID: UInt64? { if case .disk(let id) = self { id } else { nil } }
    var interfaceID: String? { if case .network(let id) = self { id } else { nil } }

    @MainActor func title(in sample: SystemSample) -> String {
        if let diskID, let index = sample.disks.firstIndex(where: { $0.id == diskID }) {
            return resource.title + " \(index)"
        }
        if let interfaceID {
            let name = interfaceName(in: sample) ?? resource.title
            return name.contains(interfaceID) ? name : "\(name) (\(interfaceID))"
        }
        return resource.title
    }

    @MainActor func interfaceName(in sample: SystemSample) -> String? {
        guard let interfaceID else { return nil }
        if let name = sample.interfaces.first(where: { $0.id == interfaceID })?.name { return name }
        return switch interfaceID.prefix(while: { !$0.isNumber }) {
        case "utun", "ipsec", "ppp": tr("Tunnel", "隧道")
        case "awdl": "AirDrop"
        case "llw": tr("Low-Latency Wi-Fi", "低延迟 Wi-Fi")
        case "nan": tr("Wi-Fi Aware", "Wi-Fi 感知")
        case "ap": tr("Wi-Fi Hotspot", "Wi-Fi 热点")
        case "bridge": tr("Virtual Bridge", "虚拟网桥")
        case "vmenet": tr("Virtual Machine", "虚拟机")
        case "anri": tr("System Internal", "系统内部接口")
        default: nil
        }
    }

    func reading(_ sample: SystemSample) -> Metric<Double> {
        if let diskID, let disk = sample.disks.first(where: { $0.id == diskID }) {
            return disk.readBytesPerSecond.flatMap { r in disk.writeBytesPerSecond.map { r + $0 } }
        }
        if let interfaceID, let interface = sample.interfaces.first(where: { $0.id == interfaceID }) {
            return interface.receiveBytesPerSecond.flatMap { r in interface.sendBytesPerSecond.map { r + $0 } }
        }
        return resource.headline(sample)
    }
}

private extension SystemSample {
    // Prefer the first configured physical interface, not virtual tunnels or the busiest adapter.
    var featuredInterface: String? {
        (interfaces.first { $0.isPhysical && $0.addresses.value?.isEmpty == false }
            ?? interfaces.first { $0.addresses.value?.isEmpty == false }
            ?? interfaces.first)?.id
    }

    func hasSameResources(as other: SystemSample) -> Bool {
        cpu.model.value == other.cpu.model.value && gpu.model.value == other.gpu.model.value
            && gpu.isUnified == other.gpu.isUnified && featuredInterface == other.featuredInterface
            && interfaces.elementsEqual(other.interfaces) { $0.id == $1.id }
            && disks.elementsEqual(other.disks) {
                $0.id == $1.id && $0.model.value == $1.model.value && $0.medium.value == $1.medium.value
                    && $0.connection.value == $1.connection.value
            }
    }
}

final class PerformanceSplit: NSSplitView, NSSplitViewDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let logger = Logger(subsystem: "app.betteractivitymonitor", category: "performance")
    private let timeline: Timeline
    private let list = NSTableView()
    private let chart: PerformanceView
    private let detail = NSView()
    private let empty = NSTextField.label(size: 14, color: .secondaryLabelColor)
    // The disclosure row is not a resource and must never replace the selection.
    private var targets: [ResourceTarget?] = []
    private var reloading = false
    private let disclosure = NSButton()
    private let interfaceLabel = NSButton()
    private let interfaceRow = NSStackView()
    private(set) var selection: ResourceTarget?
    private var unfilteredSelection: ResourceTarget = .cpu
    private var snapshot: Snapshot?
    var search = "" {
        didSet {
            search = search.filter { !$0.isWhitespace }.lowercased()
            guard search != oldValue, let snapshot else { return }
            render(snapshot)
        }
    }

    init(timeline: Timeline) {
        self.timeline = timeline
        chart = PerformanceView(timeline: timeline)
        super.init(frame: NSRect(x: 0, y: 0, width: 940, height: 600))
        isVertical = true
        dividerStyle = .thin
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 222, height: 600))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        list.style = .inset
        list.autoresizingMask = .width
        list.backgroundColor = .clear
        list.headerView = nil
        list.rowHeight = 64
        list.intercellSpacing = .init(width: 0, height: 2)
        list.allowsEmptySelection = false
        list.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("Resource"))
        column.width = scroll.contentSize.width
        list.addTableColumn(column)
        list.dataSource = self
        list.delegate = self
        scroll.documentView = list
        disclosure.title = ""
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.target = self
        disclosure.action = #selector(toggleInterfaces)
        interfaceRow.edgeInsets = .init(top: 0, left: 6, bottom: 0, right: 6)
        interfaceRow.spacing = 5
        interfaceRow.addArrangedSubview(disclosure)
        interfaceRow.addArrangedSubview(interfaceLabel)
        // A table intercepts clicks on nonselectable row text, but tracks native buttons.
        interfaceLabel.isBordered = false
        interfaceLabel.alignment = .left
        interfaceLabel.font = .systemFont(ofSize: 12, weight: .medium)
        interfaceLabel.target = disclosure
        interfaceLabel.action = #selector(NSButton.performClick(_:))
        interfaceLabel.setAccessibilityElement(false)
        interfaceLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detail.frame = NSRect(x: scroll.frame.width + dividerThickness, y: 0,
                              width: frame.width - scroll.frame.width - dividerThickness, height: frame.height)
        chart.fill(detail)
        empty.isHidden = true
        empty.translatesAutoresizingMaskIntoConstraints = false
        detail.addSubview(empty)
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: detail.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: detail.centerYAnchor),
        ])
        addArrangedSubview(scroll)
        addArrangedSubview(detail)
        setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        delegate = self
        chart.onMenu = { [weak self] in self?.graphMenu() }
    }
    required init?(coder: NSCoder) { nil }

    func graphMenu() -> NSMenu? {
        guard selection == .cpu else { return nil }
        let perCore = Preferences.shared[.logicalCores] == 1
        let kernel = Preferences.shared[.showKernel] == 1
        let graphs = NSMenu()
        graphs.autoenablesItems = false
        for (title, value) in [(tr("Overall Utilization", "总体利用率"), 0), (tr("Logical Processors", "逻辑核心"), 1)] {
            let item = CommandItem(title) { [weak self] in self?.setGraph(.logicalCores, value) }
            item.state = perCore == (value == 1) ? .on : .off
            graphs.addItem(item)
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let change = NSMenuItem(title: tr("Change Graph To", "将图形更改为"), action: nil, keyEquivalent: "")
        change.submenu = graphs
        menu.addItem(change)
        let showKernel = CommandItem(tr("Show Kernel Time", "显示内核时间"), enabled: !perCore) { [weak self] in
            self?.setGraph(.showKernel, kernel ? 0 : 1)
        }
        showKernel.state = kernel ? .on : .off
        menu.addItem(showKernel)
        return menu
    }

    private func setGraph(_ key: Preferences.Key, _ value: Int) {
        Preferences.shared[key] = value
        Self.logger.info("cpu_graph_changed key=\(key.rawValue, privacy: .public) value=\(value, privacy: .public)")
        if let snapshot { update(snapshot) }
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        view === detail
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat { 196 }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(340, bounds.width - 480)
    }

    @objc private func toggleInterfaces() {
        guard let snapshot else { return }
        disclosure.setAccessibilityExpanded(disclosure.state == .on)
        update(snapshot)
    }

    private func resources(in system: SystemSample) -> [ResourceTarget?] {
        func matches(_ label: String?) -> Bool {
            label?.filter { !$0.isWhitespace }.lowercased().contains(search) == true
        }

        let all = search.isEmpty
        var current: [ResourceTarget?] = []
        if all || matches("CPU") || matches(system.cpu.model.value) { current.append(.cpu) }
        if all || matches("Memory") || matches("内存") || (system.gpu.isUnified && (matches("Unified Memory") || matches("统一内存"))) {
            current.append(.memory)
        }
        for (index, disk) in system.disks.enumerated() {
            if all || matches("Disk \(index)") || matches("磁盘 \(index)") || matches(String(disk.id))
                || matches(disk.model.value) || matches(disk.medium.value) || matches(disk.connection.value)
                || (disk.medium.value == "Solid State" && matches("SSD")) {
                current.append(.disk(disk.id))
            }
        }
        if system.disks.isEmpty, all || matches("Disk") || matches("磁盘") { current.append(.disk(nil)) }

        let featured = system.featuredInterface
        let allNetworks = all || matches("Network") || matches("网络")
        func addInterface(_ id: String?) {
            if allNetworks || matches(id) || matches(ResourceTarget.network(id).title(in: system)) {
                current.append(.network(id))
            }
        }
        addInterface(featured)
        if all || matches("GPU") || matches(system.gpu.model.value) { current.append(.gpu) }
        if system.interfaces.count > 1 {
            if all {
                current.append(nil)
                let title = tr("Other interfaces", "其他网络接口") + " (\(system.interfaces.count - 1))"
                if interfaceLabel.title != title {
                    interfaceLabel.title = title
                    disclosure.setAccessibilityLabel(title)
                }
            }
            if !all || disclosure.state == .on {
                for interface in system.interfaces where interface.id != featured { addInterface(interface.id) }
            }
        }
        return current
    }

    func update(_ snapshot: Snapshot) {
        let previous = search.isEmpty ? nil : self.snapshot?.system
        self.snapshot = snapshot
        render(snapshot, previous: previous)
    }

    private func render(_ snapshot: Snapshot, previous: SystemSample? = nil) {
        let system = snapshot.system
        // Metric-only ticks need fresh readings, not another search through device labels.
        let current = previous?.hasSameResources(as: system) == true ? targets : resources(in: system)
        let reload = current != targets
        if reload || (search.isEmpty && selection != unfilteredSelection) {
            // NSTableView can select row zero during reload when it loses the selected
            // interface. Restore by device identity before processing selection events.
            reloading = true
            if reload {
                targets = current
                list.reloadData()
            }
            let wanted = search.isEmpty ? unfilteredSelection : selection ?? unfilteredSelection
            let row = targets.firstIndex(of: wanted)
                ?? (wanted.resource == .network ? targets.firstIndex { $0?.resource == .network } : nil)
                ?? targets.indices.first
            selection = row.flatMap { targets[$0] }
            if let row, let selection {
                if search.isEmpty { unfilteredSelection = selection }
                list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                list.scrollRowToVisible(row)
            }
            reloading = false
        } else {
            list.enumerateAvailableRowViews { [self] row, index in
                if let cell = row.view(atColumn: 0) as? ResourceTile, targets.indices.contains(index), let target = targets[index] {
                    cell.update(target, system)
                }
            }
        }
        chart.isHidden = selection == nil
        empty.isHidden = selection != nil
        if let selection { chart.update(snapshot, target: selection) }
        else { empty.show(tr("No matching resources", "没有匹配的资源")) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { targets.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { targets[row] != nil }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch targets[row] {
        case nil: 34
        case .cpu, .memory: 60
        default: 68
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        NavigationRow.reuse(in: tableView)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let snapshot, targets.indices.contains(row) else { return nil }
        guard let target = targets[row] else { return interfaceRow }
        let cell = list.makeView(withIdentifier: .init("Tile"), owner: nil) as? ResourceTile ?? ResourceTile(timeline)
        cell.update(target, snapshot.system)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !reloading, let snapshot, targets.indices.contains(list.selectedRow), let target = targets[list.selectedRow] else { return }
        selection = target
        // A search-only interface can't remain selected behind a closed disclosure.
        if search.isEmpty || disclosure.state == .on || target.interfaceID == nil || target.interfaceID == snapshot.system.featuredInterface {
            unfilteredSelection = target
        }
        chart.update(snapshot, target: target)
    }
}

private final class ResourceTile: NSTableCellView {
    private let title = NSTextField.label(size: 15, weight: .medium)
    private let value = NSTextField.label(size: 11.5, color: .secondaryLabelColor, numeric: true)
    private let detail = NSTextField.label(size: 11.5, color: .secondaryLabelColor, numeric: true)
    private let dot = NSTextField.label("●", size: 11)
    private let spark = HistoryChart()

    init(_ timeline: Timeline) {
        super.init(frame: .zero)
        identifier = .init("Tile")
        spark.timeline = timeline
        spark.miniature = true
        textField = title
        addSubview(spark)
        addSubview(title)
        addSubview(value)
        addSubview(detail)
        addSubview(dot)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let width: CGFloat = spark.isHidden ? 10 : min(60, max(38, bounds.width - 126))
        let x = width + 12
        let textWidth = max(0, bounds.width - x - 1)
        let top = floor(bounds.midY + (detail.isHidden ? 20 : 26))
        dot.frame = CGRect(x: 2, y: bounds.midY - 8, width: 12, height: 16)
        spark.frame = CGRect(x: 2, y: bounds.midY - 21, width: width, height: 42)
        title.frame = CGRect(x: x, y: top - 19, width: textWidth, height: 20)
        value.frame = CGRect(x: x, y: top - 36, width: textWidth, height: 16)
        detail.frame = CGRect(x: x, y: top - 52, width: textWidth, height: 16)
    }

    func update(_ target: ResourceTarget, _ sample: SystemSample) {
        let name = target.title(in: sample)
        title.show(name, hint: name)
        let previousDetail = detail.isHidden
        detail.isHidden = target.resource == .cpu || target.resource == .memory
        switch target.resource {
        case .cpu:
            value.show(sample.cpu.percent, Format.percent)
        case .memory:
            let m = sample.memory
            let summary = m.usedBytes.flatMap { used in m.totalBytes.flatMap { total in m.percent.map { percent in
                String(format: "%.1f/%.0f GiB (%.0f%%)", Double(used) / 1_073_741_824, Double(total) / 1_073_741_824, percent)
            } } }
            value.show(summary.value ?? "—", hint: summary.availability.explanation ?? summary.value)
        case .disk:
            if let disk = sample.disks.first(where: { $0.id == target.diskID }) {
                let type = disk.medium.value == "Solid State" ? "SSD" : disk.medium.value
                let description = [type, disk.connection.value].compactMap { $0 }.joined(separator: " · ")
                value.show(description.isEmpty ? "—" : description,
                           hint: disk.medium.availability.explanation ?? disk.connection.availability.explanation ?? description)
                detail.show(target.reading(sample), Format.rate)
            } else {
                value.show(target.reading(sample), Format.rate)
                detail.isHidden = true
            }
        case .network:
            let adapter = sample.interfaces.first { $0.id == target.interfaceID }
            let sent = adapter?.sendBytesPerSecond ?? sample.networkSendBytesPerSecond
            let received = adapter?.receiveBytesPerSecond ?? sample.networkReceiveBytesPerSecond
            value.show(tr("S: ", "发送 ") + (sent.value.map(Resource.throughput) ?? "—"), hint: sent.availability.explanation)
            detail.show(tr("R: ", "接收 ") + (received.value.map(Resource.throughput) ?? "—"), hint: received.availability.explanation)
        case .gpu:
            value.show(sample.gpu.model.value ?? "—", hint: sample.gpu.model.availability.explanation ?? sample.gpu.model.value)
            detail.show(sample.gpu.percent, Format.percent)
        }
        let hide = Preferences.shared[.hideGraphs] == 1
        if previousDetail != detail.isHidden || spark.isHidden != hide { needsLayout = true }
        spark.isHidden = hide
        dot.isHidden = !hide
        if hide { dot.textColor = target.resource.color }
        if !hide {
            spark.resource = target.resource
            spark.diskID = target.diskID
            spark.interfaceID = target.interfaceID
            spark.refresh()
        }
    }
}
