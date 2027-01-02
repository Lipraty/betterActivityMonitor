import Darwin
import Foundation

struct SystemSample: Sendable {
    let cpu: CPUSample
    let memory: MemorySample
    let disks: [DiskSample]
    let interfaces: [InterfaceSample]
    let gpu: GPUSample
    let diskReadBytesPerSecond: Metric<Double>
    let diskWriteBytesPerSecond: Metric<Double>
    let networkReceiveBytesPerSecond: Metric<Double>
    let networkSendBytesPerSecond: Metric<Double>
    let wifiTemperature: Metric<ThermalReading>

    init(cpu: CPUSample, memory: MemorySample, disks: [DiskSample], interfaces: [InterfaceSample],
         gpu: GPUSample, diskReadBytesPerSecond: Metric<Double>, diskWriteBytesPerSecond: Metric<Double>,
         networkReceiveBytesPerSecond: Metric<Double>, networkSendBytesPerSecond: Metric<Double>,
         wifiTemperature: Metric<ThermalReading> = .unavailable(.unsupported)) {
        self.cpu = cpu
        self.memory = memory
        self.disks = disks
        self.interfaces = interfaces
        self.gpu = gpu
        self.diskReadBytesPerSecond = diskReadBytesPerSecond
        self.diskWriteBytesPerSecond = diskWriteBytesPerSecond
        self.networkReceiveBytesPerSecond = networkReceiveBytesPerSecond
        self.networkSendBytesPerSecond = networkSendBytesPerSecond
        self.wifiTemperature = wifiTemperature
    }
}

struct CPUSample: Sendable {
    let percent: Metric<Double>
    let kernelPercent: Metric<Double>
    let corePercents: [Metric<Double>]
    let coreTiers: [CoreTier]
    let model: Metric<String>
    let physicalCores: Metric<Int>
    let logicalCores: Metric<Int>
    let l1Bytes: Metric<UInt64>
    let l2Bytes: Metric<UInt64>
    let l3Bytes: Metric<UInt64>
    let virtualizationSupported: Metric<Bool>
    let threads: Metric<Int32>
    let openFiles: Metric<UInt64>
    let uptimeSeconds: Metric<Double>
    /// One, five and fifteen minute averages, in that order.
    let loadAverage: Metric<[Double]>
    let temperature: Metric<ThermalReading>
}

enum MemoryPressure: Sendable {
    case normal, warning, critical
}

struct MemorySample: Sendable {
    let type: Metric<String>
    let manufacturer: Metric<String>
    let totalBytes: Metric<UInt64>
    let usedBytes: Metric<UInt64>
    let appBytes: Metric<UInt64>
    let wiredBytes: Metric<UInt64>
    let compressedBytes: Metric<UInt64>
    let cachedBytes: Metric<UInt64>
    let freeBytes: Metric<UInt64>
    let availableBytes: Metric<UInt64>
    let activeBytes: Metric<UInt64>
    let purgeableBytes: Metric<UInt64>
    let swapUsedBytes: Metric<UInt64>
    let swapTotalBytes: Metric<UInt64>
    let percent: Metric<Double>
    let pressurePercent: Metric<Double>
    let pressure: Metric<MemoryPressure>
    let temperature: Metric<ThermalReading>
}

struct DiskSample: Identifiable, Sendable {
    let id: UInt64
    let model: Metric<String>
    let medium: Metric<String>
    let connection: Metric<String>
    let readBytesPerSecond: Metric<Double>
    let writeBytesPerSecond: Metric<Double>
    let readIOPS: Metric<Double>
    let writeIOPS: Metric<Double>
    let latencyMilliseconds: Metric<Double>
    let temperature: Metric<ThermalReading>
}

struct InterfaceSample: Identifiable, Sendable {
    let id: String
    let name: String?
    let hardwareModel: String?
    let hardwareDetail: String?
    let macAddress: String?
    let mtu: UInt32?
    let linkSpeedBitsPerSecond: UInt64?
    let mediaSubType: String?
    let mediaOptions: [String]
    let gateway: String?
    let dnsServers: [String]
    let addresses: Metric<[String]>
    let receiveBytesPerSecond: Metric<Double>
    let sendBytesPerSecond: Metric<Double>
    let totalReceivedBytes: Metric<UInt64>
    let totalSentBytes: Metric<UInt64>
    let receiveErrors: UInt64?
    let sendErrors: UInt64?
    let drops: UInt64?
    let wifi: WiFiLink?
    let isPhysical: Bool
    let isWiFi: Bool

    init(id: String, name: String?, addresses: Metric<[String]>,
         receiveBytesPerSecond: Metric<Double>, sendBytesPerSecond: Metric<Double>,
         wifi: WiFiLink?, isPhysical: Bool? = nil, isWiFi: Bool? = nil,
         hardwareModel: String? = nil, hardwareDetail: String? = nil, macAddress: String? = nil, mtu: UInt32? = nil,
         linkSpeedBitsPerSecond: UInt64? = nil, mediaSubType: String? = nil, mediaOptions: [String] = [],
         gateway: String? = nil, dnsServers: [String] = [],
         totalReceivedBytes: Metric<UInt64> = .unavailable(.temporarilyUnavailable),
         totalSentBytes: Metric<UInt64> = .unavailable(.temporarilyUnavailable),
         receiveErrors: UInt64? = nil, sendErrors: UInt64? = nil, drops: UInt64? = nil) {
        self.id = id
        self.name = name
        self.hardwareModel = hardwareModel
        self.hardwareDetail = hardwareDetail
        self.macAddress = macAddress
        self.mtu = mtu
        self.linkSpeedBitsPerSecond = linkSpeedBitsPerSecond
        self.mediaSubType = mediaSubType
        self.mediaOptions = mediaOptions
        self.gateway = gateway
        self.dnsServers = dnsServers
        self.addresses = addresses
        self.receiveBytesPerSecond = receiveBytesPerSecond
        self.sendBytesPerSecond = sendBytesPerSecond
        self.totalReceivedBytes = totalReceivedBytes
        self.totalSentBytes = totalSentBytes
        self.receiveErrors = receiveErrors
        self.sendErrors = sendErrors
        self.drops = drops
        self.wifi = wifi
        self.isPhysical = isPhysical ?? !Self.isVirtualName(id)
        self.isWiFi = isWiFi ?? (wifi != nil)
    }

    static func isVirtualName(_ id: String) -> Bool {
        let prefix = id.prefix(while: { !$0.isNumber })
        return ["utun", "ipsec", "ppp", "awdl", "llw", "anpi", "anri", "nan", "ap",
                "bridge", "vmenet", "gif", "stf", "lo", "feth", "pktap", "iptap"].contains(prefix)
    }

    static func formatLinkSpeed(_ bitsPerSecond: UInt64) -> String {
        switch bitsPerSecond {
        case 1_000_000_000...:
            let gbps = Double(bitsPerSecond) / 1_000_000_000
            return gbps.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(gbps)) Gbps" : String(format: "%.1f Gbps", gbps)
        case 1_000_000...:
            return "\(bitsPerSecond / 1_000_000) Mbps"
        case 1_000...:
            return "\(bitsPerSecond / 1_000) Kbps"
        default:
            return "\(bitsPerSecond) bps"
        }
    }

    static func linkDescription(speedBps: UInt64?, mediaSubType: String?, mediaOptions: [String], chinese: Bool) -> String? {
        let speed = speedBps.flatMap { $0 > 0 ? formatLinkSpeed($0) : nil }
        let subType = mediaSubType.flatMap { raw -> String? in
            let lowered = raw.lowercased()
            return (lowered.isEmpty || lowered == "autoselect" || lowered == "none") ? nil : raw
        }
        let duplex: String? = if mediaOptions.contains("full-duplex") {
            chinese ? "全双工" : "Full Duplex"
        } else if mediaOptions.contains("half-duplex") {
            chinese ? "半双工" : "Half Duplex"
        } else { nil }
        let parts = [subType, duplex].compactMap { $0 }
        let detail = parts.joined(separator: chinese ? "，" : ", ")
        switch (speed, detail.isEmpty ? nil : detail) {
        case (let s?, let d?): return chinese ? "\(s)（\(d)）" : "\(s) (\(d))"
        case (let s?, nil): return s
        case (nil, let d?): return d
        case (nil, nil): return nil
        }
    }

    static func resolveHardwareIdentity(
        vendor: String?, model: String?, wifiHardwareVersion: String?,
        pciVendorID: UInt16?, pciDeviceID: UInt16?, pciName: String?
    ) -> (model: String?, detail: String?) {
        if vendor != nil || model != nil {
            let combined: String? = switch (vendor, model) {
            case (let v?, let m?): m.localizedCaseInsensitiveContains(v) ? m : "\(v) \(m)"
            case (nil, let m?): m
            case (let v?, nil): v
            case (nil, nil): nil
            }
            return (combined, nil)
        }

        let vendorName: String? = switch pciVendorID {
        case 0x106B: "Apple"
        case 0x14E4: "Broadcom"
        case 0x8086: "Intel"
        case 0x10EC: "Realtek"
        case 0x17CB: "Qualcomm"
        case 0x14C3: "MediaTek"
        default: nil
        }

        var chip: String?
        if let hw = wifiHardwareVersion {
            if let range = hw.range(of: #"core80211\s*\[[^\]]*\b(N\d+)[_\s\]]"#, options: .regularExpression) {
                let slice = hw[range]
                if let tokenRange = slice.range(of: #"\bN\d+"#, options: .regularExpression) {
                    chip = String(slice[tokenRange])
                }
            } else if let range = hw.range(of: #"\bBCM[0-9A-Za-z]+\b"#, options: .regularExpression) {
                chip = String(hw[range])
            }
        }

        let resolvedModel: String?
        if let vendorName, let chip {
            resolvedModel = vendorName == "Apple" ? "\(vendorName) \(chip) Wireless" : "\(vendorName) \(chip)"
        } else if let chip {
            resolvedModel = chip
        } else if let vendorName {
            if let pciName, !pciName.isEmpty {
                resolvedModel = "\(vendorName) (\(pciName))"
            } else if let pciDeviceID {
                resolvedModel = String(format: "%@ (0x%04X)", vendorName, pciDeviceID)
            } else {
                resolvedModel = vendorName
            }
        } else {
            resolvedModel = nil
        }

        let detailParts = [wifiHardwareVersion, pciName].compactMap { value -> String? in
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
            return trimmed
        }
        return (resolvedModel, detailParts.isEmpty ? nil : detailParts.joined(separator: " · "))
    }
}

struct GPUSample: Sendable {
    let model: Metric<String>
    let coreCount: Metric<Int>
    let percent: Metric<Double>
    let rendererPercent: Metric<Double>
    let tilerPercent: Metric<Double>
    let usedBytes: Metric<UInt64>
    /// Reserved unified memory allocation on Apple silicon; not applicable to discrete VRAM.
    let allocatedBytes: Metric<UInt64>
    /// Dedicated memory capacity; not applicable to a unified memory GPU.
    let totalBytes: Metric<UInt64>
    let isUnified: Bool
    let temperature: Metric<ThermalReading>

    init(model: Metric<String>, coreCount: Metric<Int> = .unavailable(.unsupported),
         percent: Metric<Double>, rendererPercent: Metric<Double>, tilerPercent: Metric<Double>,
         usedBytes: Metric<UInt64>, allocatedBytes: Metric<UInt64> = .unavailable(.notApplicable),
         totalBytes: Metric<UInt64>, isUnified: Bool,
         temperature: Metric<ThermalReading> = .unavailable(.unsupported)) {
        self.model = model
        self.coreCount = coreCount
        self.percent = percent
        self.rendererPercent = rendererPercent
        self.tilerPercent = tilerPercent
        self.usedBytes = usedBytes
        self.allocatedBytes = allocatedBytes
        self.totalBytes = totalBytes
        self.isUnified = isUnified
        self.temperature = temperature
    }
}

/// The sampling actor owns this instance and the baselines for its previous frame.
final class SystemSampler {
    private let host = mach_host_self()
    private let processorSet: processor_set_name_t
    private let model = string("machdep.cpu.brand_string")
    private let coreTiers = CoreTier.resolve(clusters: coreClusters(), levels: performanceLevels())
    private let physicalCores = number("hw.physicalcpu").map(Int.init)
    private let logicalCores = number("hw.logicalcpu").map(Int.init)
    private let virtualizationSupported = number("kern.hv_support").map { $0 != 0 }
    private let caches = cacheSizes()
    private let memoryHardware = installedMemory()
    private let totalMemory = ProcessInfo.processInfo.physicalMemory
    private let pageSize = UInt64(getpagesize())
    private var ticks: [CPUTicks] = []
    private let hardware = HardwareSampler()

    init() {
        var name: processor_set_name_t = 0
        processorSet = processor_set_default(host, &name) == KERN_SUCCESS ? name : 0
    }

    deinit {
        if processorSet != 0 { mach_port_deallocate(mach_task_self_, processorSet) }
        mach_port_deallocate(mach_task_self_, host)
    }

    func sample(elapsed: Double?, refreshWiFi: Bool = false, refreshThermals: Bool = false) -> SystemSample {
        let interval = elapsed.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let thermals = hardware.sampleThermals(refresh: refreshThermals)
        let cpu = sampleCPU(reset: interval == nil, temperature: thermals.cpu)
        let memory = sampleMemory(temperature: thermals.memory)
        let disks = hardware.disks(elapsed: interval, refreshThermals: refreshThermals, internalFallback: thermals.internalSSD)
        let interfaces = hardware.interfaces(elapsed: interval, refreshWiFi: refreshWiFi)

        return SystemSample(
            cpu: cpu, memory: memory,
            disks: disks.value ?? [], interfaces: interfaces.value ?? [], gpu: hardware.gpu(temperature: thermals.gpu),
            diskReadBytesPerSecond: disks.flatMap { Self.sum($0, \.readBytesPerSecond) },
            diskWriteBytesPerSecond: disks.flatMap { Self.sum($0, \.writeBytesPerSecond) },
            networkReceiveBytesPerSecond: interfaces.flatMap { Self.aggregateNetworkRate($0, \.receiveBytesPerSecond) },
            networkSendBytesPerSecond: interfaces.flatMap { Self.aggregateNetworkRate($0, \.sendBytesPerSecond) },
            wifiTemperature: thermals.wifi
        )
    }

    /// Exclude virtual/tunnel interfaces when physical adapters exist so VPN traffic isn't double-counted.
    static func aggregateNetworkRate(_ interfaces: [InterfaceSample], _ key: KeyPath<InterfaceSample, Metric<Double>>) -> Metric<Double> {
        let physical = interfaces.filter(\.isPhysical)
        return sum(physical.isEmpty ? interfaces : physical, key)
    }

    private static func sum<T>(_ rows: [T], _ key: KeyPath<T, Metric<Double>>) -> Metric<Double> {
        guard !rows.isEmpty else { return .unavailable(.notApplicable) }
        var total = 0.0
        for row in rows {
            let rate = row[keyPath: key]
            guard let value = rate.value else { return .unavailable(rate.availability) }
            total += value
        }
        return .available(total)
    }

    private func sampleCPU(reset: Bool, temperature: Metric<ThermalReading>) -> CPUSample {
        var corePercents: [Metric<Double>] = []
        let utilization = readTicks(reset: reset, corePercents: &corePercents)
        var loads = [Double](repeating: 0, count: 3)
        let received = getloadavg(&loads, 3)
        return CPUSample(
            percent: utilization.flatMap(\.percent),
            kernelPercent: utilization.flatMap(\.kernelPercent),
            corePercents: corePercents, coreTiers: coreTiers, model: model, physicalCores: physicalCores, logicalCores: logicalCores,
            l1Bytes: caches.l1, l2Bytes: caches.l2, l3Bytes: caches.l3,
            virtualizationSupported: virtualizationSupported,
            threads: threadCount(), openFiles: number("kern.num_files"),
            uptimeSeconds: .available(Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9),
            loadAverage: received == 3 ? .available(loads) : .unavailable(.collectionFailed),
            temperature: temperature
        )
    }

    // kern.num_threads is thread_max, not the live count. Mach exposes the latter in
    // one load-info call without inspecting any individual task or requiring root.
    private func threadCount() -> Metric<Int32> {
        guard processorSet != 0 else { return .unavailable(.collectionFailed) }
        var stats = processor_set_load_info_data_t()
        let capacity = MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                processor_set_statistics(processorSet, PROCESSOR_SET_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, count == capacity else { return .unavailable(.collectionFailed) }
        return .available(stats.thread_count)
    }

    private func readTicks(reset: Bool, corePercents: inout [Metric<Double>]) -> Metric<CPUTicks> {
        var processors: natural_t = 0
        var data: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        let result = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &processors, &data, &count)
        guard result == KERN_SUCCESS, let data else {
            ticks.removeAll(keepingCapacity: true)
            return .unavailable(.collectionFailed)
        }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: data),
                          vm_size_t(Int(count) * MemoryLayout<integer_t>.stride))
        }
        guard processors > 0, Int(count) == Int(processors) * Int(CPU_STATE_MAX) else {
            ticks.removeAll(keepingCapacity: true)
            return .unavailable(.collectionFailed)
        }
        let hasBaseline = !reset && ticks.count == Int(processors)
        if !hasBaseline {
            ticks.removeAll(keepingCapacity: true)
            ticks.reserveCapacity(Int(processors))
        }
        corePercents.reserveCapacity(Int(processors))
        var total = CPUTicks()
        for core in 0..<Int(processors) {
            let current = CPUTicks(data.advanced(by: core * Int(CPU_STATE_MAX)))
            if hasBaseline {
                let delta = current.delta(from: ticks[core])
                ticks[core] = current
                corePercents.append(delta.percent)
                total.busy += delta.busy
                total.kernel += delta.kernel
                total.idle += delta.idle
            } else {
                ticks.append(current)
                corePercents.append(.unavailable(.temporarilyUnavailable))
            }
        }
        return .available(total)
    }

    private func sampleMemory(temperature: Metric<ThermalReading>) -> MemorySample {
        let pages = readPages()
        let app = pages.flatMap { stats -> Metric<UInt64> in
            guard stats.internal_page_count >= stats.purgeable_count else {
                return .unavailable(.temporarilyUnavailable)
            }
            return pageBytes(UInt64(stats.internal_page_count - stats.purgeable_count))
        }
        let wired = pages.flatMap { pageBytes(UInt64($0.wire_count)) }
        let compressed = pages.flatMap { pageBytes(UInt64($0.compressor_page_count)) }
        let used = app.flatMap { apps in
            wired.flatMap { wire in
                compressed.map { comp in
                    let (a, o1) = apps.addingReportingOverflow(wire)
                    let (b, o2) = a.addingReportingOverflow(comp)
                    return (o1 || o2) ? totalMemory : min(totalMemory, b)
                }
            }
        }
        let swap = swapUsage()
        let pressure = number("kern.memorystatus_vm_pressure_level").flatMap { raw -> Metric<MemoryPressure> in
            switch raw {
            case 1: .available(.normal)
            case 2: .available(.warning)
            case 4: .available(.critical)
            default: .unavailable(.unsupported)
            }
        }
        return MemorySample(
            type: memoryHardware.type, manufacturer: memoryHardware.manufacturer,
            totalBytes: .available(totalMemory), usedBytes: used,
            appBytes: app, wiredBytes: wired, compressedBytes: compressed,
            cachedBytes: pages.flatMap { stats in
                let (count, overflow) = UInt64(stats.external_page_count).addingReportingOverflow(UInt64(stats.purgeable_count))
                return overflow ? .unavailable(.collectionFailed) : pageBytes(count)
            },
            freeBytes: pages.flatMap { pageBytes(UInt64($0.free_count)) },
            availableBytes: used.map { totalMemory - $0 },
            activeBytes: pages.flatMap { pageBytes(UInt64($0.active_count)) },
            purgeableBytes: pages.flatMap { pageBytes(UInt64($0.purgeable_count)) },
            swapUsedBytes: swap.map(\.xsu_used), swapTotalBytes: swap.map(\.xsu_total),
            percent: used.map { Double($0) * 100 / Double(totalMemory) },
            pressurePercent: number("kern.memorystatus_level").flatMap {
                $0 <= 100 ? .available(100 - Double($0)) : .unavailable(.collectionFailed)
            },
            pressure: pressure,
            temperature: temperature
        )
    }

    private func pageBytes(_ pages: UInt64) -> Metric<UInt64> {
        let (bytes, overflow) = pages.multipliedReportingOverflow(by: pageSize)
        return overflow ? .unavailable(.collectionFailed) : .available(bytes)
    }

    private func readPages() -> Metric<vm_statistics64> {
        var pages = vm_statistics64()
        let capacity = MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &pages) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, count == capacity else { return .unavailable(.collectionFailed) }
        return .available(pages)
    }
}

private struct CPUTicks {
    var busy: UInt64 = 0
    var kernel: UInt64 = 0
    var idle: UInt64 = 0

    init() {}

    init(_ states: UnsafePointer<integer_t>) {
        func ticks(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: states[Int(state)])) }
        kernel = ticks(CPU_STATE_SYSTEM)
        busy = ticks(CPU_STATE_USER) + ticks(CPU_STATE_NICE) + kernel
        idle = ticks(CPU_STATE_IDLE)
    }

    func delta(from last: Self) -> Self {
        // Mach exposes 32-bit counters. A sum of them has the same modular delta.
        var result = Self()
        result.busy = (busy &- last.busy) & UInt64(UInt32.max)
        result.kernel = (kernel &- last.kernel) & UInt64(UInt32.max)
        result.idle = (idle &- last.idle) & UInt64(UInt32.max)
        return result
    }

    var percent: Metric<Double> { fraction(busy) }
    var kernelPercent: Metric<Double> { fraction(kernel) }

    private func fraction(_ ticks: UInt64) -> Metric<Double> {
        let elapsed = busy + idle
        guard elapsed > 0 else { return .unavailable(.temporarilyUnavailable) }
        return .available(Double(ticks) * 100 / Double(elapsed))
    }
}

private func swapUsage() -> Metric<xsw_usage> {
    var usage = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else {
        return .unavailable(.failure(errno))
    }
    guard size == MemoryLayout<xsw_usage>.size else { return .unavailable(.collectionFailed) }
    return .available(usage)
}

private func performanceLevels() -> [(name: String, count: Int)] {
    (0..<(number("hw.nperflevels").value ?? 0)).compactMap { level in
        guard let name = string("hw.perflevel\(level).name").value,
              let count = number("hw.perflevel\(level).logicalcpu").value else { return nil }
        return (name, Int(count))
    }
}

private func string(_ name: String) -> Metric<String> {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0 else { return .unavailable(.failure(errno)) }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return .unavailable(.failure(errno)) }
    let text = String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        .trimmingCharacters(in: .whitespaces)
    return text.isEmpty ? .unavailable(.unsupported) : .available(text)
}

private func number(_ name: String) -> Metric<UInt64> {
    // hw.* reports both 32- and 64-bit quantities on little-endian Macs.
    var value: UInt64 = 0
    var size = MemoryLayout<UInt64>.size
    guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return .unavailable(.failure(errno)) }
    guard size == 4 || size == 8 else { return .unavailable(.collectionFailed) }
    return .available(value)
}

private func cacheSizes() -> (l1: Metric<UInt64>, l2: Metric<UInt64>, l3: Metric<UInt64>) {
    // Each performance tier can have different per-core L1 and per-cluster L2 sizes.
    let levels = number("hw.nperflevels").value ?? 0
    let prefixes = levels == 0 ? ["hw"] : (0..<levels).map { "hw.perflevel\($0)" }
    var l1 = Metric<UInt64>.available(0)
    var l2 = Metric<UInt64>.available(0)
    for prefix in prefixes {
        let cores = number("\(prefix).physicalcpu")
        let instructions = number("\(prefix).l1icachesize")
        let data = number("\(prefix).l1dcachesize")
        let shared = number("\(prefix).cpusperl2")
        let size = number("\(prefix).l2cachesize")
        l1 = l1.flatMap { total in
            cores.flatMap { n in instructions.flatMap { i in data.map { total + ($0 + i) * n } } }
        }
        l2 = l2.flatMap { total in
            guard levels > 0 else { return size }
            return shared.flatMap { group in
                guard group > 0 else { return .unavailable(.collectionFailed) }
                return cores.flatMap { n in size.map { total + $0 * ((n + group - 1) / group) } }
            }
        }
    }
    let l3 = number("hw.l3cachesize").flatMap { size -> Metric<UInt64> in
        size == 0 ? .unavailable(.notApplicable) : .available(size)
    }
    return (l1, l2, l3)
}
