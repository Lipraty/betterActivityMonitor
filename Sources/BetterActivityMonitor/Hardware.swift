import Darwin
import Foundation
import IOKit
import SystemConfiguration
import os

/// Holds I/O counter baselines and stable device metadata, not historical samples.
final class HardwareSampler {
    private var disksByID: [UInt64: DiskState] = [:]
    private var accelerator: io_service_t = 0
    private var gpuName: Metric<String> = .unavailable(.unsupported)
    private var gpuCores: Metric<Int> = .unavailable(.unsupported)
    private var interfaceBuffer = [ifmibdata](repeating: ifmibdata(), count: 32)
    private var interfaceCounters: [String: (received: UInt64, sent: UInt64)] = [:]
    private let configuration = NetworkConfiguration()
    private let wifi = WiFiSampler()
    private let thermals = ThermalSampler()

    deinit {
        if accelerator != 0 { IOObjectRelease(accelerator) }
    }

    func sampleThermals(refresh: Bool) -> ThermalSnapshot {
        thermals.sample(refresh: refresh)
    }

    func disks(elapsed: Double?, refreshThermals: Bool = false, internalFallback: Metric<ThermalReading> = .unavailable(.unsupported)) -> Metric<[DiskSample]> {
        var iterator: io_iterator_t = 0
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator)
        guard result == KERN_SUCCESS else {
            disksByID.removeAll(keepingCapacity: true)
            return .unavailable(.collectionFailed)
        }
        defer { IOObjectRelease(iterator) }

        var next: [UInt64: DiskState] = [:]
        var rows: [DiskSample] = []
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            defer { IOObjectRelease(service) }
            // Iterator position changes on hot plug; the registry ID lasts for this attachment.
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS,
                  var disk = disksByID[id] ?? DiskState.read(driver: service) else {
                // Do not publish an incomplete physical-disk aggregate during a detach.
                disksByID.removeAll(keepingCapacity: true)
                return .unavailable(.temporarilyUnavailable)
            }
            if !disk.virtual {
                if hasAttachedMedia(driver: service) {
                    let stats = property(service, "Statistics") as? NSDictionary
                    if refreshThermals {
                        disk.refreshTemperature(driver: service, internalFallback: internalFallback)
                    }
                    rows.append(disk.sample(id: id, stats: stats, elapsed: elapsed))
                } else {
                    disk.reset()
                }
            }
            next[id] = disk
        }
        guard IOIteratorIsValid(iterator) != 0 else {
            disksByID.removeAll(keepingCapacity: true)
            return .unavailable(.temporarilyUnavailable)
        }
        disksByID = next
        rows.sort { $0.id < $1.id }
        return .available(rows)
    }

    func gpu(temperature: Metric<ThermalReading> = .unavailable(.unsupported)) -> GPUSample {
        if accelerator == 0 {
            accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
            if accelerator != 0 {
                gpuName = text(property(accelerator, "model"))
                gpuCores = (property(accelerator, "gpu-core-count") as? NSNumber).flatMap {
                    $0.intValue > 0 ? .available($0.intValue) : nil
                } ?? .unavailable(.unsupported)
            }
        }
        let model: Metric<String> = accelerator == 0 ? .unavailable(.unsupported) : gpuName
        let cores: Metric<Int> = accelerator == 0 ? .unavailable(.unsupported) : gpuCores
        let stats = accelerator == 0 ? nil : property(accelerator, "PerformanceStatistics") as? NSDictionary
        let reason: MetricAvailability = accelerator == 0 ? .unsupported : .temporarilyUnavailable
        if stats == nil && accelerator != 0 {
            IOObjectRelease(accelerator)
            accelerator = 0
        }
        func percent(_ key: String) -> Metric<Double> {
            guard let stats else { return .unavailable(reason) }
            guard let value = (stats[key] as? NSNumber)?.doubleValue else { return .unavailable(.unsupported) }
            return (0...100).contains(value) ? .available(value) : .unavailable(.collectionFailed)
        }
        func memory(_ key: String) -> Metric<UInt64> {
            guard let stats else { return .unavailable(reason) }
            return counter(stats, key)
        }
        #if arch(arm64)
        // Alloc system memory is a reservation, not the GPU's capacity or in-use bytes.
        let unified = true
        let used = memory("In use system memory")
        let allocated = memory("Alloc system memory")
        let total = Metric<UInt64>.unavailable(.notApplicable)
        #else
        let unified = false
        let used = memory("vramUsedBytes")
        let allocated = Metric<UInt64>.unavailable(.notApplicable)
        let total = memory("vramTotalBytes")
        #endif
        return GPUSample(
            model: model, coreCount: cores,
            percent: percent("Device Utilization %"), rendererPercent: percent("Renderer Utilization %"),
            tilerPercent: percent("Tiler Utilization %"),
            usedBytes: used, allocatedBytes: allocated, totalBytes: total, isUnified: unified,
            temperature: temperature
        )
    }

    func interfaces(elapsed: Double?, refreshWiFi: Bool) -> Metric<[InterfaceSample]> {
        // getifaddrs returns 32-bit counters. IFALLDATA obtains every if_data64 in one syscall.
        var mib = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFALLDATA, 0, IFDATA_GENERAL]
        let stride = MemoryLayout<ifmibdata>.stride
        var bytes = interfaceBuffer.count * stride
        var result = sysctl(&mib, UInt32(mib.count), &interfaceBuffer, &bytes, nil, 0)
        if result != 0 && errno == ENOMEM {
            if sysctl(&mib, UInt32(mib.count), nil, &bytes, nil, 0) == 0 {
                interfaceBuffer = Array(repeating: ifmibdata(), count: bytes / stride + 1)
                bytes = interfaceBuffer.count * stride
                result = sysctl(&mib, UInt32(mib.count), &interfaceBuffer, &bytes, nil, 0)
            }
        }
        guard result == 0, bytes % stride == 0 else {
            let reason: MetricAvailability = result == 0 ? .collectionFailed : .failure(errno)
            interfaceCounters.removeAll(keepingCapacity: true)
            return .unavailable(reason)
        }
        configuration.refresh()
        let links = wifi.links(refresh: refreshWiFi)
        var next: [String: (received: UInt64, sent: UInt64)] = [:]
        var rows: [InterfaceSample] = []
        let up = UInt32(IFF_UP | IFF_RUNNING)
        for var item in interfaceBuffer.prefix(bytes / stride) {
            guard item.ifmd_flags & (up | UInt32(IFF_LOOPBACK)) == up else { continue }
            let name = withUnsafeBytes(of: &item.ifmd_name) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard configuration.isActive(name) else { continue }
            let current = item.ifmd_data
            let previous = interfaceCounters[name]
            let received = delta(.available(current.ifi_ibytes), previous?.received, elapsed)
            let sent = delta(.available(current.ifi_obytes), previous?.sent, elapsed)
            next[name] = (current.ifi_ibytes, current.ifi_obytes)
            rows.append(InterfaceSample(
                id: name, name: configuration.name(name), addresses: configuration.addresses(name),
                receiveBytesPerSecond: received.rate(elapsed), sendBytesPerSecond: sent.rate(elapsed),
                wifi: links[name], isPhysical: configuration.isPhysical(name), isWiFi: configuration.isWiFi(name)
            ))
        }
        interfaceCounters = next
        return .available(rows)
    }
}

func installedMemory() -> (type: Metric<String>, manufacturer: Metric<String>) {
    let chosen = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/chosen")
    guard chosen != 0 else { return (.unavailable(.unsupported), .unavailable(.unsupported)) }
    defer { IOObjectRelease(chosen) }
    return (text(property(chosen, "dram-type")), text(property(chosen, "dram-vendor")))
}

func coreClusters() -> [Int: String] {
    let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
    guard cpus != 0 else { return [:] }
    defer { IOObjectRelease(cpus) }
    var iterator: io_iterator_t = 0
    guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &iterator) == KERN_SUCCESS else { return [:] }
    defer { IOObjectRelease(iterator) }
    var clusters: [Int: String] = [:]
    while case let cpu = IOIteratorNext(iterator), cpu != 0 {
        defer { IOObjectRelease(cpu) }
        guard let id = (property(cpu, "logical-cpu-id") as? NSNumber)?.intValue,
              let type = text(property(cpu, "cluster-type")).value else { continue }
        clusters[id] = type
    }
    return clusters
}

private func hasAttachedMedia(driver: io_registry_entry_t) -> Bool {
    var iterator: io_iterator_t = 0
    guard IORegistryEntryGetChildIterator(driver, kIOServicePlane, &iterator) == KERN_SUCCESS else { return true }
    defer { IOObjectRelease(iterator) }
    while case let child = IOIteratorNext(iterator), child != 0 {
        defer { IOObjectRelease(child) }
        if IOObjectConformsTo(child, "IOMedia") != 0 { return true }
    }
    return false
}

private func property(_ entry: io_registry_entry_t, _ key: String) -> AnyObject? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
}

private func text(_ value: Any?) -> Metric<String> {
    let string: String?
    if let data = value as? Data {
        string = String(decoding: data.prefix(while: { $0 != 0 }), as: UTF8.self)
    } else {
        string = value as? String
    }
    guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return .unavailable(.unsupported)
    }
    return .available(trimmed)
}

private func counter(_ stats: NSDictionary, _ key: String) -> Metric<UInt64> {
    guard let value = stats[key] as? NSNumber else { return .unavailable(.unsupported) }
    return .available(value.uint64Value)
}

private func delta(_ current: Metric<UInt64>, _ previous: UInt64?, _ elapsed: Double?) -> Metric<UInt64> {
    current.flatMap { value in
        guard elapsed != nil, let previous, value >= previous else { return .unavailable(.temporarilyUnavailable) }
        return .available(value - previous)
    }
}

private extension Metric where Value == UInt64 {
    func rate(_ elapsed: Double?) -> Metric<Double> {
        guard let elapsed else { return .unavailable(.temporarilyUnavailable) }
        return map { Double($0) / elapsed }
    }
}

/// Registry key decoding and delta arithmetic are separate from the IOKit handle lifetime.
struct DiskState {
    let model: Metric<String>
    let medium: Metric<String>
    let connection: Metric<String>
    let virtual: Bool
    private var previous: NSDictionary?
    private var temperature: Metric<ThermalReading> = .unavailable(.temporarilyUnavailable)
    private var lastTemperatureRead: Double?
    private static let thermalRefreshSeconds = 5.0

    static func read(driver: io_registry_entry_t) -> Self? {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parent) }
        return Self(device: property(parent, "Device Characteristics") as? NSDictionary,
                    bus: property(parent, "Protocol Characteristics") as? NSDictionary)
    }

    init(device: NSDictionary?, bus: NSDictionary?) {
        model = text(device?["Product Name"])
        medium = text(device?["Medium Type"])
        connection = text(bus?["Physical Interconnect"])
        virtual = connection.value == "Virtual Interface"
    }

    mutating func reset() {
        previous = nil
        temperature = .unavailable(.temporarilyUnavailable)
        lastTemperatureRead = nil
    }

    mutating func refreshTemperature(driver: io_registry_entry_t, internalFallback: Metric<ThermalReading>) {
        let now = monotonicSeconds()
        if let lastTemperatureRead, now - lastTemperatureRead < Self.thermalRefreshSeconds { return }
        lastTemperatureRead = now
        let smart = NVMeSMARTThermal.readTemperature(forBlockDriver: driver)
        if smart.value != nil {
            temperature = smart
        } else if connection.value == "Apple Fabric", internalFallback.value != nil {
            temperature = internalFallback
        } else {
            temperature = smart
        }
    }

    mutating func sample(id: UInt64, stats: NSDictionary?, elapsed: Double?) -> DiskSample {
        defer { previous = stats }
        func change(_ key: String) -> Metric<UInt64> {
            guard let stats else { return .unavailable(.temporarilyUnavailable) }
            return delta(counter(stats, key), (previous?[key] as? NSNumber)?.uint64Value, elapsed)
        }
        let read = change("Operations (Read)")
        let write = change("Operations (Write)")
        func sum(_ a: Metric<UInt64>, _ b: Metric<UInt64>) -> Metric<Double> {
            a.flatMap { x in b.map { Double(x) + Double($0) } }
        }
        let latency = sum(read, write).flatMap { count -> Metric<Double> in
            guard count > 0 else { return .unavailable(.notApplicable) }
            // IOBlockStorageDriver Total Time is cumulative service time in nanoseconds.
            let total = sum(change("Total Time (Read)"), change("Total Time (Write)"))
            return total.flatMap { ns in
                ns > 0 ? .available(ns / count / 1e6) : .unavailable(.unsupported)
            }
        }
        return DiskSample(
            id: id, model: model, medium: medium, connection: connection,
            readBytesPerSecond: change("Bytes (Read)").rate(elapsed),
            writeBytesPerSecond: change("Bytes (Write)").rate(elapsed),
            readIOPS: read.rate(elapsed), writeIOPS: write.rate(elapsed), latencyMilliseconds: latency,
            temperature: temperature
        )
    }
}

/// IFF_RUNNING indicates allocated resources, even on unplugged adapters. Consult
/// configd for carrier state and addresses; only rebuild them when its keys change.
private final class NetworkConfiguration {
    private static let logger = Logger(subsystem: "app.betteractivitymonitor", category: "network")
    private let patterns = ["State:/Network/Interface/[^/]+/(IPv4|IPv6|Link)",
                            "State:/Network/Service/[^/]+/(IPv4|IPv6)"] as CFArray
    private let store = SCDynamicStoreCreate(nil, "BetterActivityMonitor" as CFString, nil, nil)
    private var watching = false
    private var inactive: Set<String> = []
    private var addressesByName: [String: [String]]?
    private var names: [String: String] = [:]
    private var physical: Set<String> = []
    private var wifiInterfaces: Set<String> = []

    init() {
        if let store { watching = SCDynamicStoreSetNotificationKeys(store, nil, patterns) }
    }

    func refresh() {
        if watching, let store, let changes = SCDynamicStoreCopyNotifiedKeys(store),
           CFArrayGetCount(changes) == 0, addressesByName != nil { return }
        inactive.removeAll(keepingCapacity: true)
        guard let states = SCDynamicStoreCopyMultiple(store, nil, patterns) as? [String: [String: Any]] else {
            addressesByName = nil
            return
        }
        let services = configuredServices()
        var names = services.byInterface
        physical = services.physical
        wifiInterfaces = services.wifi
        var addresses: [String: [String]] = [:]
        for (key, values) in states {
            let components = key.split(separator: "/")
            guard components.count == 5 else { continue }
            let name = String(components[3])
            if components[2] == "Service" {
                if let interface = values["InterfaceName"] as? String, let service = services.byID[name] {
                    names[interface] = service
                }
                continue
            }
            if values["Active"] as? Bool == false { inactive.insert(name) }
            guard let ips = values["Addresses"] as? [String], !ips.isEmpty else { continue }
            if components[4] == "IPv4" {
                addresses[name, default: []].insert(contentsOf: ips, at: 0)
            } else {
                addresses[name, default: []].append(contentsOf: ips)
            }
        }
        addressesByName = addresses
        if names != self.names {
            Self.logger.info("interface_names_changed named=\(names.count, privacy: .public) services=\(services.byID.count, privacy: .public)")
            self.names = names
        }
    }

    private static let physicalTypes: Set<String> = [
        kSCNetworkInterfaceTypeEthernet as String,
        kSCNetworkInterfaceTypeIEEE80211 as String,
        kSCNetworkInterfaceTypeWWAN as String,
        kSCNetworkInterfaceTypeFireWire as String,
        kSCNetworkInterfaceTypeBluetooth as String,
    ]

    private func configuredServices() -> (byInterface: [String: String], byID: [String: String], physical: Set<String>, wifi: Set<String>) {
        var byInterface: [String: String] = [:]
        var byID: [String: String] = [:]
        var physical: Set<String> = []
        var wifi: Set<String> = []
        for interface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            guard let id = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
            byInterface[id] = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?
            if let type = SCNetworkInterfaceGetInterfaceType(interface) as String? {
                if Self.physicalTypes.contains(type) { physical.insert(id) }
                if type == (kSCNetworkInterfaceTypeIEEE80211 as String) { wifi.insert(id) }
            }
        }
        guard let preferences = SCPreferencesCreate(nil, "BetterActivityMonitor" as CFString, nil),
              let location = SCNetworkSetCopyCurrent(preferences),
              let services = SCNetworkSetCopyServices(location) as? [SCNetworkService] else {
            Self.logger.notice("network_services_unavailable error=\(SCError(), privacy: .public)")
            return (byInterface, byID, physical, wifi)
        }
        for service in services {
            guard let name = SCNetworkServiceGetName(service) as String? else { continue }
            if let id = SCNetworkServiceGetServiceID(service) as String? { byID[id] = name }
            if let interface = SCNetworkServiceGetInterface(service),
               let id = SCNetworkInterfaceGetBSDName(interface) as String? { byInterface[id] = name }
        }
        return (byInterface, byID, physical, wifi)
    }

    func name(_ id: String) -> String? { names[id] }

    func isWiFi(_ id: String) -> Bool { wifiInterfaces.contains(id) }

    func isPhysical(_ id: String) -> Bool {
        guard !InterfaceSample.isVirtualName(id) else { return false }
        return physical.isEmpty || physical.contains(id)
    }

    func isActive(_ name: String) -> Bool { !inactive.contains(name) }

    func addresses(_ name: String) -> Metric<[String]> {
        guard let addressesByName else { return .unavailable(.collectionFailed) }
        guard let ips = addressesByName[name] else { return .unavailable(.notApplicable) }
        return .available(ips)
    }
}
