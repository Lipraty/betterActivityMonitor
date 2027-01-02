import AppKit

enum Resource: Int, CaseIterable {
    case cpu, memory, disk, network, gpu

    @MainActor var title: String {
        switch self {
        case .cpu: "CPU"
        case .memory: tr("Memory", "内存")
        case .disk: tr("Disk", "磁盘")
        case .network: tr("Network", "网络")
        case .gpu: "GPU"
        }
    }

    var color: NSColor {
        switch self {
        case .cpu: .systemTeal
        case .memory: .systemBlue
        case .disk: .systemGreen
        case .network: .systemPink
        case .gpu: .systemPurple
        }
    }

    var isRate: Bool { self == .disk || self == .network }

    static func throughput(_ bytesPerSecond: Double) -> String {
        let bits = bytesPerSecond * 8
        switch bits {
        case ..<1_000: return "\(Int(bits.rounded())) bps"
        case ..<1_000_000: return Format.decimal(bits / 1_000) + " Kbps"
        case ..<1_000_000_000: return Format.decimal(bits / 1_000_000) + " Mbps"
        default: return Format.decimal(bits / 1_000_000_000) + " Gbps"
        }
    }

    func headline(_ sample: SystemSample) -> Metric<Double> {
        switch self {
        case .cpu: sample.cpu.percent
        case .memory: sample.memory.percent
        case .disk: sample.diskReadBytesPerSecond.flatMap { r in sample.diskWriteBytesPerSecond.map { r + $0 } }
        case .network: sample.networkReceiveBytesPerSecond.flatMap { r in sample.networkSendBytesPerSecond.map { r + $0 } }
        case .gpu: sample.gpu.percent
        }
    }
}

extension CoreTier {
    @MainActor var title: String {
        switch name {
        case "Super": tr("Super cores", "超级核心")
        case "Performance": tr("Performance cores", "性能核心")
        case "Efficiency": tr("Efficiency cores", "能效核心")
        default: name
        }
    }

    @MainActor var shortTitle: String {
        switch name {
        case "Super": tr("Super", "超级")
        case "Performance": tr("Performance", "性能")
        case "Efficiency": tr("Efficiency", "能效")
        default: name
        }
    }

    var color: NSColor {
        switch name {
        case "Super": .systemIndigo
        case "Efficiency": .systemGreen
        default: .systemTeal
        }
    }
}

/// One canvas for a full grid of logical processors. No timers, point arrays or view trees per core.
final class HistoryChart: NSView {
    var timeline: Timeline?
    var resource: Resource = .cpu
    var miniature = false
    enum Series { case main, response, engines, videoMemory }
    var series: Series = .main
    var logicalCores = false
    var showKernel = true
    var diskID: UInt64?
    var interfaceID: String?
    private static let dash: [CGFloat] = [5, 4]
    private static let tierHeading: CGFloat = 22
    // A single set of paths serves every core. Rebuild only when the layout changes.
    private struct Grid {
        let size: CGSize
        let miniature: Bool
        let perCore: Bool
        let border: CGPath
        let lines: CGPath?

        init(size: CGSize, miniature: Bool, perCore: Bool) {
            self.size = size
            self.miniature = miniature
            self.perCore = perCore
            let rect = CGRect(origin: .zero, size: size)
            let radius: CGFloat = miniature || perCore ? 4 : 6
            border = CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil)
            guard !miniature else { lines = nil; return }
            let path = CGMutablePath()
            let columns = perCore ? 4 : 20
            let rows = !perCore && size.height >= 160 ? 10 : 4
            for index in 1..<columns {
                let x = floor(size.width * CGFloat(index) / CGFloat(columns)) + 0.5
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
            }
            for index in 1..<rows {
                let y = floor(size.height * CGFloat(index) / CGFloat(rows)) + 0.5
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
            lines = path
        }
    }
    private var grid: Grid?
    private var overlay: Bool {
        if series != .main { return series == .engines }
        return resource.isRate || (!miniature && resource == .cpu && showKernel && !logicalCores)
    }
    private(set) var ceiling: Double = 100
    private(set) var hasRateSamples = false

    override func hitTest(_ point: NSPoint) -> NSView? { miniature ? nil : super.hitTest(point) }

    private func value(_ sample: SystemSample, second: Bool, core: Int? = nil) -> Double? {
        switch resource {
        case .cpu:
            if let core {
                return sample.cpu.corePercents.indices.contains(core) ? sample.cpu.corePercents[core].value : nil
            }
            return (second ? sample.cpu.kernelPercent : sample.cpu.percent).value
        case .memory: return sample.memory.percent.value
        case .gpu:
            if series == .engines { return (second ? sample.gpu.tilerPercent : sample.gpu.rendererPercent).value }
            if series == .videoMemory { return sample.gpu.usedBytes.value.map(Double.init) }
            return sample.gpu.percent.value
        case .disk:
            if let diskID {
                guard let disk = sample.disks.first(where: { $0.id == diskID }) else { return nil }
                if series == .response { return disk.latencyMilliseconds.value }
                return (second ? disk.writeBytesPerSecond : disk.readBytesPerSecond).value
            }
            return (second ? sample.diskWriteBytesPerSecond : sample.diskReadBytesPerSecond).value
        case .network:
            if let interfaceID {
                guard let interface = sample.interfaces.first(where: { $0.id == interfaceID }) else { return nil }
                return (second ? interface.sendBytesPerSecond : interface.receiveBytesPerSecond).value
            }
            return (second ? sample.networkSendBytesPerSecond : sample.networkReceiveBytesPerSecond).value
        }
    }

    func refresh() {
        if series == .videoMemory, let timeline, timeline.count > 0,
           let total = timeline[timeline.count - 1].sample.gpu.totalBytes.value, total > 0 {
            ceiling = Double(total)
        } else if let timeline, resource.isRate {
            hasRateSamples = false
            var peak = 0.0
            for i in 0..<timeline.count {
                let stats = timeline[i].sample
                if let primary = value(stats, second: false) {
                    hasRateSamples = true
                    peak = max(peak, primary)
                }
                if overlay, let secondary = value(stats, second: true) {
                    hasRateSamples = true
                    peak = max(peak, secondary)
                }
            }
            let minimum = series == .response ? 1.0 : 1024.0
            ceiling = pow(2, ceil(log2(max(minimum, peak))))
        } else {
            ceiling = 100
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let timeline, timeline.count > 0 else { return }
        let rect = bounds
        guard rect.width > 0, rect.height > 0 else { return }
        let cpu = timeline[timeline.count - 1].sample.cpu
        if resource == .cpu && logicalCores && !cpu.corePercents.isEmpty {
            drawCores(context, timeline, rect, cpu)
        } else {
            plot(context, timeline, rect, core: nil, color: resource.color)
        }
    }

    private func drawCores(_ context: CGContext, _ timeline: Timeline, _ rect: CGRect, _ cpu: CPUSample) {
        let tiers = cpu.coreTiers.reduce(0) { $0 + $1.cores.count } == cpu.corePercents.count ? cpu.coreTiers : []
        let groups = tiers.isEmpty ? [Array(cpu.corePercents.indices)] : tiers.map(\.cores)
        let area = CGSize(width: rect.width, height: max(1, rect.height - CGFloat(tiers.count) * Self.tierHeading))
        let columns = CoreTier.columns(for: groups.map(\.count), in: area)
        let rows = groups.map { ($0.count + columns - 1) / columns }
        let width = area.width / CGFloat(columns), height = area.height / CGFloat(rows.reduce(0, +))
        var top = rect.maxY
        for (index, cores) in groups.enumerated() {
            let tier = tiers.isEmpty ? nil : tiers[index]
            if let tier {
                drawHeading(tier, cpu, CGRect(x: rect.minX + 3, y: top - Self.tierHeading, width: rect.width - 6, height: Self.tierHeading))
                top -= Self.tierHeading
            }
            for (position, core) in cores.enumerated() {
                let cell = CGRect(x: rect.minX + CGFloat(position % columns) * width,
                                  y: top - CGFloat(position / columns + 1) * height, width: width, height: height)
                plot(context, timeline, cell.insetBy(dx: 3, dy: 3), core: core, color: tier?.color ?? resource.color)
            }
            top -= CGFloat(rows[index]) * height
        }
    }

    private func drawHeading(_ tier: CoreTier, _ cpu: CPUSample, _ rect: CGRect) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let name = NSAttributedString(string: "\(tier.title) (\(tier.cores.count))", attributes: [.font: font, .foregroundColor: tier.color])
        name.draw(at: CGPoint(x: rect.minX, y: rect.minY + 3))
        let loads = tier.cores.compactMap { cpu.corePercents[$0].value }
        guard loads.count == tier.cores.count else { return }
        let load = NSAttributedString(string: Format.percent(loads.reduce(0, +) / Double(loads.count)),
                                      attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        load.draw(at: CGPoint(x: rect.maxX - load.size().width, y: rect.minY + 3))
    }

    private func plot(_ context: CGContext, _ timeline: Timeline, _ frame: CGRect, core: Int?, color: NSColor) {
        guard frame.width > 1, frame.height > 1 else { return }
        if grid?.size != frame.size || grid?.perCore != (core != nil) || grid?.miniature != miniature {
            grid = Grid(size: frame.size, miniature: miniature, perCore: core != nil)
        }
        guard let grid else { return }
        let rect = CGRect(origin: .zero, size: frame.size)
        context.saveGState()
        context.translateBy(x: frame.minX, y: frame.minY)
        context.saveGState()
        context.addPath(grid.border)
        context.clip()
        if let lines = grid.lines {
            context.setStrokeColor(NSColor.labelColor.cgColor)
            context.setAlpha(0.085)
            context.setLineWidth(1)
            context.addPath(lines)
            context.strokePath()
        }
        context.setLineJoin(.round)
        context.setLineWidth(miniature || core != nil ? 1 : 1.45)
        let plotRect = rect.insetBy(dx: 0, dy: 1.25)
        drawSeries(context, timeline, plotRect, core: core, second: false, color: color.cgColor)
        if overlay {
            context.setLineDash(phase: 0, lengths: Self.dash)
            drawSeries(context, timeline, plotRect, core: nil, second: true, color: color.cgColor)
        }
        context.restoreGState()
        context.addPath(grid.border)
        context.setLineWidth(1)
        context.setStrokeColor(NSColor.separatorColor.cgColor)
        context.strokePath()
        context.restoreGState()
    }

    private func drawSeries(_ context: CGContext, _ timeline: Timeline, _ rect: CGRect, core: Int?, second: Bool, color: CGColor) {
        context.setStrokeColor(color)
        if !second { context.setFillColor(color) }
        // A fill closes each contiguous run against its own baseline. Never connect across a pause.
        for pass in (second ? 1 : 0)...1 {
            context.setAlpha(pass == 0 ? 0.19 : 1)
            var firstX: CGFloat?
            var last = CGPoint.zero
            func finish() {
                guard let firstX else { return }
                if pass == 0 {
                    context.addLine(to: CGPoint(x: last.x, y: rect.minY))
                    context.addLine(to: CGPoint(x: firstX, y: rect.minY))
                    context.fillPath()
                } else {
                    if last.x == firstX { context.addLine(to: CGPoint(x: last.x - 1, y: last.y)) }
                    context.strokePath()
                }
            }
            for i in 0..<timeline.count {
                let frame = timeline[i]
                let reading = value(frame.sample, second: second, core: core)
                if frame.gap || reading == nil { finish(); firstX = nil }
                guard let reading else { continue }
                let x = rect.maxX - (timeline.now - frame.time) / 60 * rect.width
                let y = rect.minY + min(1, max(0, reading / ceiling)) * rect.height
                last = CGPoint(x: x, y: y)
                if firstX == nil { firstX = x; context.move(to: last) } else { context.addLine(to: last) }
            }
            finish()
        }
    }
}
