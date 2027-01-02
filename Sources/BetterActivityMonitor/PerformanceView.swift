import AppKit

final class PerformanceView: NSView {
    private let heading = NSTextField.label(size: 28, weight: .semibold)
    private let model = NSTextField.label(size: 15, weight: .medium)
    private let primary: LabeledPlot
    private let secondary: LabeledPlot
    private let compositionTitle = NSTextField.label(size: 11.5, color: .secondaryLabelColor)
    private let composition = CompositionBar()
    private let highlights = (0..<8).map { _ in Fact(large: true) }
    private let details = (0..<20).map { _ in Fact(large: false) }
    private var detailCount = 0
    private var highlightRows = 0
    private var lastUsedPositions = 0
    var onMenu: (() -> NSMenu?)?
    override var isFlipped: Bool { true }

    init(timeline: Timeline) {
        primary = LabeledPlot(timeline)
        secondary = LabeledPlot(timeline)
        super.init(frame: .zero)
        model.alignment = .right
        for view in [heading, model, primary, secondary, compositionTitle, composition] { addSubview(view) }
        for fact in highlights + details { addSubview(fact) }
    }

    required init?(coder: NSCoder) { nil }

    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }

    override func layout() {
        super.layout()
        let x: CGFloat = bounds.width < 570 ? 14 : 22
        let width = max(0, bounds.width - 2 * x)
        let nameWidth = min(ceil(heading.fittingSize.width), width * 0.62)
        heading.frame = CGRect(x: x, y: 11, width: nameWidth, height: 35)
        model.frame = CGRect(x: x + nameWidth + 16, y: 23, width: max(0, width - nameWidth - 16), height: 21)

        let resource = primary.chart.resource
        let gap: CGFloat = width < 560 ? 16 : (resource == .network ? 24 : 34)
        let leftWidth: CGFloat = switch resource {
        case .network: min(248, floor(width * 0.36))
        case .cpu: min(290, floor(width * 0.48))
        case .memory: min(356, floor(width * 0.53))
        default: min(330, floor(width * 0.48))
        }
        let rightWidth = max(0, width - leftWidth - gap)
        let detailColumns = (resource == .network && detailCount > 8 && rightWidth >= 400) ? 2 : 1
        let detailRows = (detailCount + detailColumns - 1) / detailColumns

        // Keep the hardware rows on a common baseline. Only the plot stretches vertically.
        let compact = bounds.height < 530
        let rowStep: CGFloat = compact ? 47 : 54
        let detailStep: CGFloat = compact ? 19 : 21
        let statsHeight = max(CGFloat(highlightRows) * rowStep - 8, CGFloat(detailRows) * detailStep)
        let statsY = bounds.height - statsHeight - (compact ? 12 : 18)
        var bottom = statsY - (compact ? 8 : 14)
        if !composition.isHidden {
            let height: CGFloat = compact ? 34 : 50
            composition.frame = CGRect(x: x, y: bottom - height, width: width, height: height)
            compositionTitle.frame = CGRect(x: x, y: bottom - height - 21, width: width, height: 17)
            bottom -= height + 28
        }
        if !secondary.isHidden {
            let height: CGFloat = compact ? 96 : 119
            secondary.frame = CGRect(x: x, y: bottom - height, width: width, height: height)
            bottom -= height + 5
        }
        primary.frame = CGRect(x: x, y: 51, width: width, height: max(1, bottom - 51))

        let columns = resource == .cpu ? 3 : 2
        let step = floor(resource == .memory ? leftWidth * 0.65 : leftWidth / CGFloat(columns))
        for (index, fact) in highlights.enumerated() where !fact.isHidden {
            let column = index % columns
            let offset = CGFloat(column) * step
            let paired = column + 1 < columns && index + 1 < highlights.count && !highlights[index + 1].isHidden
            fact.frame = CGRect(x: x + offset, y: statsY + CGFloat(index / columns) * rowStep,
                                width: max(0, paired ? step - 5 : leftWidth - offset), height: 46)
        }
        let detailX = x + leftWidth + gap
        if detailColumns == 2 {
            let colGap: CGFloat = 14
            let leftCount = detailRows
            let leftColWidth = floor((rightWidth - colGap) / 2)
            let rightColWidth = max(0, rightWidth - leftColWidth - colGap)
            let keyWidth0 = details.prefix(leftCount).reduce(CGFloat.zero) { max($0, $1.titleWidth) }
            let keyWidth1 = details[leftCount..<detailCount].reduce(CGFloat.zero) { max($0, $1.titleWidth) }
            for index in 0..<leftCount {
                let fact = details[index]
                fact.keyWidth = min(keyWidth0 + 12, floor(leftColWidth * 0.45))
                fact.frame = CGRect(x: detailX, y: statsY + CGFloat(index) * detailStep,
                                    width: leftColWidth, height: detailStep)
            }
            for index in leftCount..<detailCount {
                let fact = details[index]
                fact.keyWidth = min(keyWidth1 + 12, floor(rightColWidth * 0.45))
                fact.frame = CGRect(x: detailX + leftColWidth + colGap, y: statsY + CGFloat(index - leftCount) * detailStep,
                                    width: rightColWidth, height: detailStep)
            }
        } else {
            let keyWidth = details.prefix(detailCount).reduce(CGFloat.zero) { max($0, $1.titleWidth) }
            for (index, fact) in details.prefix(detailCount).enumerated() {
                fact.keyWidth = min(keyWidth + 15, floor(rightWidth * 0.55))
                fact.frame = CGRect(x: detailX, y: statsY + CGFloat(index) * detailStep,
                                    width: rightWidth, height: detailStep)
            }
        }
    }

    func update(_ snapshot: Snapshot, target: ResourceTarget) {
        let sample = snapshot.system
        let resource = target.resource
        let name = target.title(in: sample)
        let title = target.interfaceName(in: sample) ?? (resource == .network ? resource.title : name)
        let changedTitle = heading.stringValue != title
        let previousDetails = detailCount
        let previousRows = highlightRows
        heading.show(title, hint: name)
        composition.isHidden = resource != .memory
        compositionTitle.isHidden = composition.isHidden
        var hasSecondary = false
        detailCount = 0
        highlightRows = 0
        var usedPositions = 0
        func key<T>(_ position: Int, _ title: String, _ value: Metric<T>, _ format: (T) -> String, hint: String? = nil) {
            highlights[position].show(title, value, format, hint: hint)
            usedPositions |= 1 << position
            highlightRows = max(highlightRows, position / (resource == .cpu ? 3 : 2) + 1)
        }
        func detail<T>(_ title: String, _ value: Metric<T>, hint: String? = nil,
                       badge: (String, NSColor)? = nil, _ format: (T) -> String) {
            guard detailCount < details.count else { return }
            details[detailCount].show(title, value, format, hint: hint, badge: badge)
            detailCount += 1
        }
        func thermalHint(_ metric: Metric<ThermalReading>) -> String? {
            metric.value.map { reading in
                if reading.sensorCount > 1 {
                    return tr("Average of \(reading.sensorCount) sensors (\(Format.temperature(reading.minCelsius)) – \(Format.temperature(reading.maxCelsius)))",
                              "\(reading.sensorCount) 路传感器均值（\(Format.temperature(reading.minCelsius)) – \(Format.temperature(reading.maxCelsius))）")
                }
                if let label = reading.sensorLabel {
                    return tr("Sensor: ", "传感器：") + label
                }
                return Format.temperature(reading.celsius)
            }
        }
        func temperatureKey(_ position: Int, _ metric: Metric<ThermalReading>) {
            key(position, tr("Temperature", "温度"), metric, { Format.temperature($0.celsius) }, hint: thermalHint(metric))
        }
        func hardware(_ value: Metric<String>) {
            model.show(value.value ?? "—", hint: value.availability.explanation ?? value.value)
        }
        switch resource {
        case .cpu:
            let c = sample.cpu
            hardware(c.model)
            let cores = Preferences.shared[.logicalCores] == 1
            let kernel = Preferences.shared[.showKernel] == 1
            primary.chart.logicalCores = cores
            primary.chart.showKernel = kernel
            let title = cores ? tr("Utilization by logical processor", "各逻辑处理器使用率") :
                (kernel ? tr("Utilization  ·  Dashed: kernel time", "使用率  ·  虚线：内核时间") : tr("Utilization", "使用率"))
            primary.show(target, title, c.percent.map(Format.percent))
            key(0, tr("Utilization", "使用率"), c.percent, Format.percent)
            key(1, tr("Kernel time", "内核时间"), c.kernelPercent, Format.percent)
            temperatureKey(2, c.temperature)
            key(3, tr("Processes", "进程数"), .available(snapshot.processes.count), String.init)
            key(4, tr("Threads", "线程数"), c.threads, String.init)
            key(5, tr("Open files", "打开的文件"), c.openFiles, String.init,
                hint: tr("System-wide open file objects, not the sum of per-process file descriptors.",
                         "系统范围内打开的文件对象数，不等于各进程文件描述符数的总和。"))
            key(6, tr("Up time", "运行时间"), c.uptimeSeconds) { seconds in
                let total = Int(seconds)
                return String(format: "%d:%02d:%02d:%02d", total / 86400, total / 3600 % 24, total / 60 % 60, total % 60)
            }
            detail(tr("Physical cores", "物理核心"), c.physicalCores, String.init)
            detail(tr("Logical processors", "逻辑处理器"), c.logicalCores, String.init)
            if !c.coreTiers.isEmpty {
                let layout = c.coreTiers.map { "\($0.cores.count) \($0.shortTitle)" }.joined(separator: " + ")
                detail(tr("Core layout", "核心组成"), .available(layout)) { $0 }
            }
            detail(tr("Virtualization", "虚拟化"), c.virtualizationSupported) { $0 ? tr("Supported", "支持") : tr("Unsupported", "不支持") }
            detail(tr("L1 cache", "一级缓存"), c.l1Bytes, Format.bytes)
            detail(tr("L2 cache", "二级缓存"), c.l2Bytes, Format.bytes)
            if c.l3Bytes.availability != .unsupported { detail(tr("L3 cache", "三级缓存"), c.l3Bytes, Format.bytes) }
            detail(tr("Load average", "平均负载"), c.loadAverage) { $0.map { String(format: "%.2f", $0) }.joined(separator: ", ") }
            detail(tr("Sampling time", "采样耗时"), .available(snapshot.sampleMilliseconds)) { Format.decimal($0) + " ms" }
        case .memory:
            let m = sample.memory
            hardware(m.totalBytes.map { Format.bytes($0) + (sample.gpu.isUnified ? tr(" Unified Memory", " 统一内存") : "") })
            primary.show(target, tr("Memory usage", "内存使用量"), m.usedBytes.map(Format.bytes), limit: m.totalBytes.map(Format.bytes))
            compositionTitle.show(tr("Memory composition", "内存组成"))
            composition.update(m)
            let used = m.usedBytes.flatMap { used in m.compressedBytes.map { Format.bytes(used) + " (" + Format.bytes($0) + ")" } }
            let swap = m.swapUsedBytes.flatMap { used in m.swapTotalBytes.map { Format.bytes(used) + " / " + Format.bytes($0) } }
            key(0, tr("In use (Compressed)", "使用中（已压缩）"), used) { $0 }
            key(1, tr("Available", "可用"), m.availableBytes, Format.bytes)
            key(2, tr("Swap used", "已用交换空间"), swap) { $0 }
            key(3, tr("Cached", "已缓存"), m.cachedBytes, Format.bytes)
            key(4, tr("Wired memory", "联动内存"), m.wiredBytes, Format.bytes)
            key(5, tr("App memory", "App 内存"), m.appBytes, Format.bytes)
            temperatureKey(6, m.temperature)
            let pressure = m.pressure.map { level in
                switch level {
                case .normal: tr("Normal", "正常")
                case .warning: tr("Elevated", "较高")
                case .critical: tr("Critical", "严重")
                }
            }
            if m.manufacturer.value != nil { detail(tr("Manufacturer", "制造商"), m.manufacturer) { $0 } }
            if m.type.value != nil { detail(tr("Type", "类型"), m.type) { $0 } }
            detail(tr("Memory pressure", "内存压力"), pressure) { $0 }
            detail(tr("Pressure level", "压力水平"), m.pressurePercent, Format.percent)
            detail(tr("Active", "活跃内存"), m.activeBytes, Format.bytes)
            detail(tr("Purgeable", "可清除"), m.purgeableBytes, Format.bytes)
            detail(tr("Free", "空闲"), m.freeBytes, Format.bytes)
        case .disk:
            let disk = sample.disks.first { $0.id == target.diskID }
            let read = disk?.readBytesPerSecond ?? sample.diskReadBytesPerSecond
            let write = disk?.writeBytesPerSecond ?? sample.diskWriteBytesPerSecond
            hardware(disk?.model ?? .unavailable(.notApplicable))
            primary.show(target, tr("Read  ·  Dashed: write", "读取  ·  虚线：写入"), target.reading(sample).map(Format.rate))
            key(0, tr("Read speed", "读取速度"), read, Format.rate)
            key(1, tr("Write speed", "写入速度"), write, Format.rate)
            if let disk {
                let title = tr("Average response time", "平均响应时间")
                let latency = disk.latencyMilliseconds.map { String(format: "%.2f ms", $0) }
                secondary.show(target, title, latency, series: .response)
                hasSecondary = secondary.chart.hasRateSamples
                key(2, title, latency) { $0 }
                temperatureKey(3, disk.temperature)
                detail(tr("Medium", "介质"), disk.medium) { $0 }
                detail(tr("Connection", "连接方式"), disk.connection) { $0 }
                detail(tr("Reads per second", "每秒读取次数"), disk.readIOPS, Format.decimal)
                detail(tr("Writes per second", "每秒写入次数"), disk.writeIOPS, Format.decimal)
            }
        case .network:
            let adapter = sample.interfaces.first { $0.id == target.interfaceID }
            let received = adapter?.receiveBytesPerSecond ?? sample.networkReceiveBytesPerSecond
            let sent = adapter?.sendBytesPerSecond ?? sample.networkSendBytesPerSecond
            let adapterSubtitle = [adapter?.hardwareModel, adapter?.id].compactMap { $0 }.joined(separator: " · ")
            let adapterHint = [adapterSubtitle, adapter?.hardwareDetail]
                .compactMap { value -> String? in guard let value, !value.isEmpty else { return nil }; return value }
                .joined(separator: "\n")
            model.show(adapterSubtitle, hint: adapterHint.isEmpty ? nil : adapterHint)
            primary.show(target, tr("Receive  ·  Dashed: send", "接收  ·  虚线：发送"), target.reading(sample).map(Resource.throughput))
            key(0, tr("Send", "发送"), sent, Resource.throughput)
            if let adapter, adapter.totalSentBytes.value != nil {
                key(1, tr("Total sent", "累计发送"), adapter.totalSentBytes, Format.bytes)
            }
            key(2, tr("Receive", "接收"), received, Resource.throughput)
            if let adapter, adapter.totalReceivedBytes.value != nil {
                key(3, tr("Total received", "累计接收"), adapter.totalReceivedBytes, Format.bytes)
            }
            if let adapter {
                let isWiFi = adapter.isWiFi || adapter.wifi != nil
                if isWiFi {
                    temperatureKey(4, sample.wifiTemperature)
                    if let tx = adapter.wifi?.transmitRate, tx > 0 {
                        key(5, tr("Tx rate", "传输速率"), .available(tx)) { String(format: "%.0f Mbps", $0) }
                    }
                } else if let speed = adapter.linkSpeedBitsPerSecond, speed > 0 {
                    let linkHint = InterfaceSample.linkDescription(
                        speedBps: speed, mediaSubType: adapter.mediaSubType,
                        mediaOptions: adapter.mediaOptions, chinese: Preferences.shared.chinese
                    )
                    key(4, tr("Link speed", "链路速率"), .available(speed), InterfaceSample.formatLinkSpeed, hint: linkHint)
                }
                if !isWiFi, let media = InterfaceSample.linkDescription(
                    speedBps: nil, mediaSubType: adapter.mediaSubType,
                    mediaOptions: adapter.mediaOptions, chinese: Preferences.shared.chinese
                ) {
                    detail(tr("Link mode", "连接模式"), .available(media)) { $0 }
                }
                if let wifi = adapter.wifi {
                    if let mode = wifi.phyMode { detail(tr("PHY mode", "PHY 模式"), .available(mode)) { $0 } }
                    if let channel = wifi.channel { detail(tr("Channel", "信道"), .available(channel)) { $0 } }
                    if wifi.signal < 0 {
                        let signalGrade = wifi.signalQuality
                        let signalHint = tr(
                            "Signal \(wifi.signal) dBm (\(signalGrade?.title ?? "") · ≥ -50 Excellent, -60 Very Good, -70 Good, -80 Fair) · Noise \(wifi.noise) dBm",
                            "信号强度 \(wifi.signal) dBm（\(signalGrade?.title ?? "") · ≥ -50 极佳，-60 优秀，-70 良好，-80 一般）· 背景噪声 \(wifi.noise) dBm"
                        )
                        detail(tr("Signal / Noise", "信号 / 噪声"), .available("\(wifi.signal) / \(wifi.noise) dBm"),
                               hint: signalHint, badge: signalGrade.map { ($0.title, $0.color) }) { $0 }
                        if let snr = wifi.snr {
                            let snrGrade = wifi.snrQuality
                            let snrHint = tr(
                                "SNR \(snr) dB (\(snrGrade?.title ?? "") · ≥ 40 Excellent, ≥ 25 Very Good, ≥ 15 Good, < 10 Poor)",
                                "信噪比 \(snr) dB（\(snrGrade?.title ?? "") · ≥ 40 极佳，≥ 25 优秀，≥ 15 良好，< 10 差）"
                            )
                            detail(tr("SNR", "信噪比"), .available(snr), hint: snrHint,
                                   badge: snrGrade.map { ($0.title, $0.color) }) { "\($0) dB" }
                        }
                    }
                    if wifi.transmitPower > 0 {
                        detail(tr("Tx power", "发射功率"), .available(wifi.transmitPower)) { "\($0) mW" }
                    }
                    if let security = wifi.security {
                        let warning: (String, NSColor)? = switch security {
                        case "Open": (tr("Unencrypted", "未加密"), .systemRed)
                        case "WEP": (tr("Weak", "较弱"), .systemOrange)
                        default: nil
                        }
                        detail(tr("Security", "安全性"), .available(security), badge: warning) { $0 }
                    }
                }
                if let mtu = adapter.mtu {
                    detail("MTU", .available(mtu), String.init)
                }
                if let rxErr = adapter.receiveErrors, let txErr = adapter.sendErrors, let drops = adapter.drops {
                    let errorHint = tr("RX errors: \(rxErr) · TX errors: \(txErr) · Drops: \(drops)",
                                       "接收错误：\(rxErr) · 发送错误：\(txErr) · 丢包：\(drops)")
                    let issue: (String, NSColor)? = (rxErr + txErr > 0 || drops > 0)
                        ? (tr("Issues", "有异常"), .systemOrange) : nil
                    detail(tr("Errors / Drops", "错误 / 丢包"), .available("\(rxErr + txErr) / \(drops)"),
                           hint: errorHint, badge: issue) { $0 }
                }
                if let gateway = adapter.gateway, adapter.dnsServers == [gateway] {
                    detail(tr("Gateway / DNS", "网关 / DNS"), .available(gateway)) { $0 }
                } else {
                    if let gateway = adapter.gateway {
                        detail(tr("Gateway", "网关"), .available(gateway)) { $0 }
                    }
                    if !adapter.dnsServers.isEmpty {
                        detail("DNS", .available(adapter.dnsServers.joined(separator: ", "))) { $0 }
                    }
                }
                if let mac = adapter.macAddress {
                    detail(tr("MAC address", "MAC 地址"), .available(mac)) { $0 }
                }
                for isIPv6 in [false, true] {
                    let title = isIPv6 ? tr("IPv6 address", "IPv6 地址") : tr("IPv4 address", "IPv4 地址")
                    let matches = adapter.addresses.value?.filter { $0.contains(":") == isIPv6 } ?? []
                    guard !matches.isEmpty else {
                        let reason = adapter.addresses.value == nil ? adapter.addresses.availability : .notApplicable
                        detail(title, Metric<String>.unavailable(reason)) { $0 }
                        continue
                    }
                    // Leave room for both address families; overflow remains available in the tooltip.
                    for (index, address) in matches.prefix(4).enumerated() {
                        let text = index == 3 ? matches.dropFirst(3).joined(separator: ", ") : address
                        detail(index == 0 ? title : "", .available(text)) { $0 }
                    }
                }
            }
        case .gpu:
            let gpu = sample.gpu
            hardware(gpu.model)
            primary.show(target, tr("Utilization", "使用率"), gpu.percent.map(Format.percent))
            let memory = gpu.isUnified ? tr("Unified memory in use", "已用统一内存") : tr("GPU memory in use", "已用显存")
            if let total = gpu.totalBytes.value, total > 0, gpu.usedBytes.value != nil {
                secondary.show(target, memory, gpu.usedBytes.map(Format.bytes), series: .videoMemory, limit: .available(Format.bytes(total)))
                hasSecondary = true
            } else if let renderer = gpu.rendererPercent.value, let tiler = gpu.tilerPercent.value {
                secondary.show(target, tr("Renderer  ·  Dashed: tiler", "渲染器  ·  虚线：分块器"),
                               .available(Format.percent(renderer) + " / " + Format.percent(tiler)), series: .engines)
                hasSecondary = true
            }
            key(0, tr("Utilization", "使用率"), gpu.percent, Format.percent)
            temperatureKey(1, gpu.temperature)
            key(2, memory, gpu.usedBytes, Format.bytes)
            if gpu.isUnified, gpu.allocatedBytes.value != nil {
                key(3, tr("Allocated memory", "已分配统一内存"), gpu.allocatedBytes, Format.bytes,
                    hint: tr("Unified memory reserved by the GPU driver, including active and cached allocations.",
                             "GPU 驱动已预留分配的统一内存总量（含活跃与缓存分配）。"))
            }
            if gpu.coreCount.value != nil { detail(tr("GPU cores", "GPU 核心"), gpu.coreCount, String.init) }
            detail(tr("Renderer", "渲染器"), gpu.rendererPercent, Format.percent)
            detail(tr("Tiler", "分块器"), gpu.tilerPercent, Format.percent)
            if !gpu.isUnified { detail(tr("Video memory", "显存"), gpu.totalBytes, Format.bytes) }
        }
        if changedTitle || previousDetails != detailCount || previousRows != highlightRows
            || lastUsedPositions != usedPositions || secondary.isHidden == hasSecondary {
            needsLayout = true
        }
        lastUsedPositions = usedPositions
        secondary.isHidden = !hasSecondary
        for (position, fact) in highlights.enumerated() where usedPositions & (1 << position) == 0 { fact.isHidden = true }
        for fact in details.dropFirst(detailCount) { fact.isHidden = true }
    }
}

private final class LabeledPlot: NSView {
    let chart = HistoryChart()
    private let legend = NSTextField.label(size: 11.5, color: .secondaryLabelColor)
    private let scale = NSTextField.label(size: 11.5, color: .secondaryLabelColor, numeric: true)
    private let time = NSTextField.label(size: 11.5, color: .secondaryLabelColor)
    private let now = NSTextField.label("0", size: 11.5, color: .secondaryLabelColor)
    private let empty = NSTextField.label(size: 12, color: .secondaryLabelColor)
    override var isFlipped: Bool { true }

    init(_ timeline: Timeline) {
        super.init(frame: .zero)
        chart.timeline = timeline
        chart.setAccessibilityElement(true)
        chart.setAccessibilityRole(.image)
        for child in [legend, scale, chart, time, now, empty] { addSubview(child) }
        scale.alignment = .right
        now.alignment = .right
        empty.alignment = .center
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        legend.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - 114), height: 17)
        scale.frame = CGRect(x: bounds.width - 110, y: 0, width: 110, height: 17)
        chart.frame = CGRect(x: 0, y: 20, width: bounds.width, height: max(1, bounds.height - 40))
        time.frame = CGRect(x: 0, y: chart.frame.maxY + 3, width: 130, height: 17)
        now.frame = CGRect(x: bounds.width - 44, y: time.frame.minY, width: 44, height: 17)
        empty.frame = CGRect(x: 0, y: bounds.midY - 9, width: bounds.width, height: 18)
    }

    func show(_ target: ResourceTarget, _ title: String, _ value: Metric<String>,
              series: HistoryChart.Series = .main, limit: Metric<String>? = nil) {
        chart.resource = target.resource
        chart.diskID = target.diskID
        chart.interfaceID = target.interfaceID
        chart.series = series
        chart.refresh()
        legend.show(title)
        time.show(tr("60 seconds", "60 秒"), hint: tr("Gaps indicate missing samples.", "曲线中断表示缺少样本。"))
        if let limit { scale.show(limit) { $0 } }
        else if series == .response { scale.show(Format.decimal(chart.ceiling) + " ms") }
        else if target.resource == .disk { scale.show(Format.rate(chart.ceiling)) }
        else if target.resource == .network { scale.show(Resource.throughput(chart.ceiling)) }
        else { scale.show("100%") }
        empty.isHidden = value.value != nil || (target.resource.isRate && chart.hasRateSamples)
        empty.show(value.availability.explanation ?? "")
        chart.setAccessibilityLabel(title)
        chart.setAccessibilityValue(value.value ?? empty.stringValue)
        chart.toolTip = value.availability.explanation
    }
}

private final class Fact: NSView {
    private let title = NSTextField.label(size: 12, color: .secondaryLabelColor)
    private let value: NSTextField
    private let large: Bool
    var keyWidth: CGFloat = 0 { didSet { if oldValue != keyWidth { needsLayout = true } } }
    var titleWidth: CGFloat { ceil(title.intrinsicContentSize.width) }
    override var isFlipped: Bool { true }

    init(large: Bool) {
        self.large = large
        value = NSTextField.label(size: large ? 21 : 12, weight: large ? .regular : .medium, numeric: true)
        super.init(frame: .zero)
        addSubview(title)
        addSubview(value)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        title.frame = CGRect(x: 0, y: 0, width: large ? bounds.width : keyWidth, height: 17)
        if large {
            // Fit combined quantities (used + compressed, swap used / total) on narrow splits.
            let size = min(21, max(13, floor(bounds.width * 21 / max(1, naturalWidth))))
            if value.font?.pointSize != size { value.font = .monospacedDigitSystemFont(ofSize: size, weight: .regular) }
            value.frame = CGRect(x: 0, y: 18, width: bounds.width, height: 28)
        } else {
            value.frame = CGRect(x: keyWidth, y: 0, width: max(0, bounds.width - keyWidth), height: 17)
        }
    }

    private var naturalWidth: CGFloat = 0
    private var lastBadgeText: String?
    private var lastBadgeColor: NSColor?
    private var lastBaseText: String?

    func show<T>(_ name: String, _ metric: Metric<T>, _ format: (T) -> String,
                 hint: String? = nil, badge: (String, NSColor)? = nil) {
        isHidden = false
        title.show(name, hint: hint ?? name)
        let text = metric.value.map(format) ?? "—"
        let tooltip = metric.availability.explanation ?? hint ?? text
        if large {
            if value.stringValue != text {
                naturalWidth = ceil((text as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 21, weight: .regular)]).width) + 5
                needsLayout = true
            }
            lastBadgeText = nil
            lastBadgeColor = nil
            lastBaseText = text
            value.show(text, hint: tooltip)
            return
        }
        if let badge, metric.value != nil {
            if lastBaseText != text || lastBadgeText != badge.0 || lastBadgeColor != badge.1 {
                let font = value.font ?? .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                let attributed = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
                attributed.append(NSAttributedString(string: " · " + badge.0, attributes: [.font: font, .foregroundColor: badge.1]))
                value.attributedStringValue = attributed
                lastBaseText = text
                lastBadgeText = badge.0
                lastBadgeColor = badge.1
            }
            if value.toolTip != tooltip { value.toolTip = tooltip }
        } else {
            if lastBadgeText != nil {
                lastBadgeText = nil
                lastBadgeColor = nil
                lastBaseText = nil
                value.textColor = .labelColor
                value.stringValue = ""
            }
            lastBaseText = text
            value.show(text, hint: tooltip)
        }
    }
}

private extension WiFiLink.Quality {
    @MainActor var title: String {
        switch self {
        case .excellent: tr("Excellent", "极佳")
        case .veryGood: tr("Very Good", "优秀")
        case .good: tr("Good", "良好")
        case .fair: tr("Fair", "一般")
        case .poor: tr("Poor", "差")
        }
    }

    var color: NSColor {
        switch self {
        case .excellent, .veryGood: .systemGreen
        case .good: .systemTeal
        case .fair: .systemOrange
        case .poor: .systemRed
        }
    }
}

private final class CompositionBar: NSView {
    private var parts: [CGFloat] = []
    private var edge: CGPath?
    override func layout() {
        super.layout()
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        if rect.width > 0, rect.height > 0, edge?.boundingBoxOfPath != rect {
            edge = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        }
    }

    func update(_ m: MemorySample) {
        parts.removeAll(keepingCapacity: true)
        defer { needsDisplay = true }
        guard let size = m.totalBytes.value, size > 0, let app = m.appBytes.value, let wired = m.wiredBytes.value,
              let compressed = m.compressedBytes.value, let available = m.availableBytes.value else {
            toolTip = m.totalBytes.availability.explanation ?? m.appBytes.availability.explanation
                ?? m.wiredBytes.availability.explanation ?? m.compressedBytes.availability.explanation
                ?? m.availableBytes.availability.explanation ?? MetricAvailability.collectionFailed.explanation
            return
        }
        for bytes in [app, wired, compressed] { parts.append(CGFloat(bytes) / CGFloat(size)) }
        toolTip = [tr("App memory", "App 内存") + ": " + Format.bytes(app), tr("Wired memory", "联动内存") + ": " + Format.bytes(wired),
                   tr("Compressed", "已压缩") + ": " + Format.bytes(compressed), tr("Available", "可用") + ": " + Format.bytes(available)]
            .joined(separator: "\n")
    }

    override func draw(_ dirtyRect: NSRect) {
        if parts.isEmpty {
            let text = "—" as NSString
            text.draw(at: CGPoint(x: bounds.midX - 6, y: bounds.midY - 8), withAttributes: [.foregroundColor: NSColor.secondaryLabelColor])
            return
        }
        guard let edge, let context = NSGraphicsContext.current?.cgContext else { return }
        let color = Resource.memory.color.cgColor
        context.saveGState()
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setAlpha(0.65)
        context.addPath(edge)
        context.strokePath()
        context.addPath(edge)
        context.clip()
        var x: CGFloat = 0
        for (index, part) in parts.enumerated() {
            let width = part * bounds.width
            context.setAlpha(0.19 + CGFloat(index) * 0.08)
            context.fill(CGRect(x: x, y: 0, width: width, height: bounds.height))
            x += width
            context.setAlpha(0.65)
            context.fill(CGRect(x: round(x), y: 0, width: 1, height: bounds.height))
        }
        context.restoreGState()
    }
}
