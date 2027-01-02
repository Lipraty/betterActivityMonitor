import Darwin
import Foundation
import IOKit
import os

/// Aggregated temperature in degrees Celsius across one or more hardware sensors.
struct ThermalReading: Equatable, Sendable {
    let celsius: Double
    let minCelsius: Double
    let maxCelsius: Double
    let sensorCount: Int
    let sensorLabel: String?

    init(celsius: Double, minCelsius: Double? = nil, maxCelsius: Double? = nil,
         sensorCount: Int = 1, sensorLabel: String? = nil) {
        self.celsius = celsius
        self.minCelsius = minCelsius ?? celsius
        self.maxCelsius = maxCelsius ?? celsius
        self.sensorCount = max(1, sensorCount)
        self.sensorLabel = sensorLabel
    }

    static func aggregate(_ values: [Double], label: String? = nil) -> Self? {
        let valid = values.filter { $0.isFinite && (1.0...125.0).contains($0) }
        guard !valid.isEmpty, let low = valid.min(), let high = valid.max() else { return nil }
        let average = valid.reduce(0, +) / Double(valid.count)
        return Self(celsius: average, minCelsius: low, maxCelsius: high,
                    sensorCount: valid.count, sensorLabel: label)
    }
}

struct ThermalSnapshot: Equatable, Sendable {
    let cpu: Metric<ThermalReading>
    let gpu: Metric<ThermalReading>
    let memory: Metric<ThermalReading>
    let wifi: Metric<ThermalReading>
    let internalSSD: Metric<ThermalReading>

    static let unavailable = Self(
        cpu: .unavailable(.temporarilyUnavailable),
        gpu: .unavailable(.temporarilyUnavailable),
        memory: .unavailable(.temporarilyUnavailable),
        wifi: .unavailable(.temporarilyUnavailable),
        internalSSD: .unavailable(.temporarilyUnavailable)
    )
}

struct SMCSensorKey: Equatable, Sendable {
    let code: UInt32
    let name: String
    let dataSize: UInt32
    let dataType: UInt32
}

struct SMCSensorGroups: Equatable, Sendable {
    let cpu: [SMCSensorKey]
    let gpu: [SMCSensorKey]
    let memory: [SMCSensorKey]
    let wifi: [SMCSensorKey]
    let internalSSD: [SMCSensorKey]
}

/// Reads CPU, GPU, memory, Wi-Fi, and internal-SSD fallback temperatures from AppleSMC
/// without requiring root privileges. Discovers keys once lazily and throttles live reads.
final class ThermalSampler {
    private static let logger = Logger(subsystem: "app.betteractivitymonitor", category: "thermals")
    private static let refreshSeconds = 2.0
    private static let kSMCReadKey: UInt8 = 5
    private static let kSMCGetKeyFromIndex: UInt8 = 8
    private static let kSMCGetKeyInfo: UInt8 = 9
    private static let typeFloat = fourCC("flt ")
    private static let typeSP78 = fourCC("sp78")
    private static let typeFPE2 = fourCC("fpe2")

    private var connection: io_connect_t = 0
    private var openAttempted = false
    private var groups: SMCSensorGroups?
    private var lastRead: Double?
    private var cached = ThermalSnapshot.unavailable

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    func sample(refresh: Bool) -> ThermalSnapshot {
        let now = monotonicSeconds()
        if !refresh { return cached }
        if let lastRead, now - lastRead < Self.refreshSeconds { return cached }
        lastRead = now

        if !openAttempted {
            openAttempted = true
            openAndDiscover()
        }
        guard connection != 0, let groups else {
            cached = ThermalSnapshot(
                cpu: .unavailable(.unsupported), gpu: .unavailable(.unsupported),
                memory: .unavailable(.unsupported), wifi: .unavailable(.unsupported),
                internalSSD: .unavailable(.unsupported)
            )
            return cached
        }

        cached = ThermalSnapshot(
            cpu: readGroup(groups.cpu),
            gpu: readGroup(groups.gpu),
            memory: readGroup(groups.memory),
            wifi: readGroup(groups.wifi, includeKeyName: true),
            internalSSD: readGroup(groups.internalSSD, includeKeyName: true)
        )
        return cached
    }

    // MARK: - Pure decoding & key selection (unit tested)

    static func fourCC(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    static func fourCCString(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff), UInt8(value & 0xff),
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    static func decodeSMCValue(bytes: [UInt8], dataType: UInt32) -> Double? {
        let value: Double
        if dataType == typeFloat {
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
            value = Double(Float(bitPattern: bits))
        } else if dataType == typeSP78 {
            guard bytes.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            value = Double(raw) / 256.0
        } else if dataType == typeFPE2 {
            guard bytes.count >= 2 else { return nil }
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            value = Double(raw) / 4.0
        } else {
            return nil
        }
        guard value.isFinite, (1.0...125.0).contains(value) else { return nil }
        return value
    }

    /// Evenly sample up to `limit` sensors across sorted keys so multi-die Apple silicon
    /// stays representative while keeping SMC polling under a few milliseconds.
    static func strideSample<T>(_ items: [T], limit: Int) -> [T] {
        guard limit > 0, items.count > limit else { return items }
        guard limit > 1 else { return [items[0]] }
        var picked: [T] = []
        picked.reserveCapacity(limit)
        let last = items.count - 1
        for i in 0..<limit {
            let index = (i * last) / (limit - 1)
            picked.append(items[index])
        }
        return picked
    }

    static func classifySMCKeys(_ keys: [SMCSensorKey], isAppleSilicon: Bool) -> SMCSensorGroups {
        let sorted = keys.sorted { $0.name < $1.name }
        let wifi = sorted.filter { $0.name == "TW0p" || $0.name == "TW0P" }
        let ssdExact = Set(["TH0x", "TH0a", "TH0b", "TH0A", "TH0B"])
        let internalSSD = sorted.filter { ssdExact.contains($0.name) }

        if isAppleSilicon {
            let cpuPrimary = sorted.filter { $0.name.hasPrefix("Tp") || $0.name.hasPrefix("Te") }
            let cpuFallback = sorted.filter { $0.name.hasPrefix("TC") }
            let cpu = strideSample(cpuPrimary.isEmpty ? cpuFallback : cpuPrimary, limit: 12)

            let gpuPrimary = sorted.filter { $0.name.hasPrefix("Tg") }
            let gpuFallback = sorted.filter { $0.name.hasPrefix("Tf") }
            let gpu = strideSample(gpuPrimary.isEmpty ? gpuFallback : gpuPrimary, limit: 8)

            // Exclude Intel mainboard key "Tm0P" if present; Apple silicon uses Tm00../Tm0p..
            let memoryKeys = sorted.filter { $0.name.hasPrefix("Tm") && $0.name != "Tm0P" }
            let memory = strideSample(memoryKeys, limit: 6)

            return SMCSensorGroups(cpu: cpu, gpu: gpu, memory: memory, wifi: wifi, internalSSD: internalSSD)
        } else {
            let cpuExact = Set(["TC0D", "TC0E", "TC0F", "TC0P", "TCAD"])
            let cpuCore = sorted.filter {
                $0.name.hasPrefix("TC") && $0.name.count == 4 && ($0.name.hasSuffix("C") || $0.name.hasSuffix("c"))
            }
            let cpu = strideSample(cpuCore.isEmpty ? sorted.filter { cpuExact.contains($0.name) } : cpuCore, limit: 12)

            let gpuExact = Set(["TG0D", "TG0P", "TCGC", "TGDD", "TG0H"])
            let gpu = sorted.filter { gpuExact.contains($0.name) }

            let memoryExact = Set(["TM0P", "TM0S", "TMA1", "TMA2", "TMA3", "TMA4", "TMB1", "TMB2", "TMB3", "TMB4"])
            let memory = sorted.filter { memoryExact.contains($0.name) }

            return SMCSensorGroups(cpu: cpu, gpu: gpu, memory: memory, wifi: wifi, internalSSD: internalSSD)
        }
    }

    // MARK: - Live AppleSMC IOKit transport

    private func openAndDiscover() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return }
        connection = conn

        guard let countBytes = readRawKey(code: Self.fourCC("#KEY")), countBytes.count >= 4 else {
            IOServiceClose(connection)
            connection = 0
            return
        }
        let totalKeys = (UInt32(countBytes[0]) << 24) | (UInt32(countBytes[1]) << 16)
            | (UInt32(countBytes[2]) << 8) | UInt32(countBytes[3])
        guard totalKeys > 0, totalKeys < 100_000 else {
            IOServiceClose(connection)
            connection = 0
            return
        }

        var candidates: [SMCSensorKey] = []
        let interestedPrefixes = ["Tp", "Te", "Tg", "Tf", "Tm", "TW", "TH", "TC", "TG", "TM"]
        for index in 0..<totalKeys {
            var input = [UInt8](repeating: 0, count: 80)
            input[42] = Self.kSMCGetKeyFromIndex
            Self.putU32(&input, 44, index)
            guard let out = callSMC(input) else { continue }
            let code = Self.getU32(out, 0)
            let name = Self.fourCCString(code)
            guard interestedPrefixes.contains(where: { name.hasPrefix($0) }) else { continue }
            guard let info = keyInfo(code: code),
                  info.dataType == Self.typeFloat || info.dataType == Self.typeSP78 || info.dataType == Self.typeFPE2 else {
                continue
            }
            candidates.append(SMCSensorKey(code: code, name: name, dataSize: info.dataSize, dataType: info.dataType))
        }

        #if arch(arm64)
        let appleSilicon = true
        #else
        let appleSilicon = false
        #endif
        let resolved = Self.classifySMCKeys(candidates, isAppleSilicon: appleSilicon)
        groups = resolved
        Self.logger.info("smc_sensors_ready cpu=\(resolved.cpu.count, privacy: .public) gpu=\(resolved.gpu.count, privacy: .public) mem=\(resolved.memory.count, privacy: .public) wifi=\(resolved.wifi.count, privacy: .public)")
    }

    private func readGroup(_ sensors: [SMCSensorKey], includeKeyName: Bool = false) -> Metric<ThermalReading> {
        guard !sensors.isEmpty else { return .unavailable(.unsupported) }
        var values: [Double] = []
        values.reserveCapacity(sensors.count)
        var firstName: String?
        for sensor in sensors {
            var input = [UInt8](repeating: 0, count: 80)
            Self.putU32(&input, 0, sensor.code)
            Self.putU32(&input, 28, sensor.dataSize)
            input[42] = Self.kSMCReadKey
            guard let out = callSMC(input), out[40] == 0 else { continue }
            let payload = Array(out[48..<min(80, 48 + Int(sensor.dataSize))])
            if let value = Self.decodeSMCValue(bytes: payload, dataType: sensor.dataType) {
                values.append(value)
                if firstName == nil { firstName = sensor.name }
            }
        }
        guard let reading = ThermalReading.aggregate(values, label: includeKeyName ? firstName : nil) else {
            return .unavailable(.temporarilyUnavailable)
        }
        return .available(reading)
    }

    private func keyInfo(code: UInt32) -> (dataSize: UInt32, dataType: UInt32)? {
        var input = [UInt8](repeating: 0, count: 80)
        Self.putU32(&input, 0, code)
        input[42] = Self.kSMCGetKeyInfo
        guard let out = callSMC(input), out[40] == 0 else { return nil }
        return (Self.getU32(out, 28), Self.getU32(out, 32))
    }

    private func readRawKey(code: UInt32) -> [UInt8]? {
        guard let info = keyInfo(code: code), info.dataSize > 0, info.dataSize <= 32 else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        Self.putU32(&input, 0, code)
        Self.putU32(&input, 28, info.dataSize)
        input[42] = Self.kSMCReadKey
        guard let out = callSMC(input), out[40] == 0 else { return nil }
        return Array(out[48..<(48 + Int(info.dataSize))])
    }

    private func callSMC(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: 80)
        var outputSize = output.count
        let kr = IOConnectCallStructMethod(connection, 2, input, input.count, &output, &outputSize)
        return kr == KERN_SUCCESS ? output : nil
    }

    private static func putU32(_ buffer: inout [UInt8], _ offset: Int, _ value: UInt32) {
        var v = value
        withUnsafeBytes(of: &v) { raw in
            for i in 0..<4 { buffer[offset + i] = raw[i] }
        }
    }

    private static func getU32(_ buffer: [UInt8], _ offset: Int) -> UInt32 {
        buffer.withUnsafeBytes { $0.load(fromByteOffset: offset, as: UInt32.self) }
    }
}

/// Official Apple IOKit NVMe SMART plugin reader (works without root for internal and PCIe/TB NVMe SSDs).
enum NVMeSMARTThermal {
    private typealias SMARTReadFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> IOReturn
    private typealias ReleaseFn = @convention(c) (UnsafeMutableRawPointer?) -> UInt32

    private struct InterfaceVTable {
        var reserved: UnsafeMutableRawPointer?
        var queryInterface: UnsafeMutableRawPointer?
        var addRef: UnsafeMutableRawPointer?
        var release: ReleaseFn
        var version: UInt16
        var revision: UInt16
        var padding: UInt32
        var smartReadData: SMARTReadFn
    }

    // Official UUIDs from IOKit/storage/NVMe/NVMeSMARTLibExternal.h and IOKit/IOCFPlugIn.h.
    private static var userClientTypeID: CFUUID? {
        CFUUIDGetConstantUUIDWithBytes(
            nil, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F
        )
    }
    private static var plugInInterfaceID: CFUUID? {
        CFUUIDGetConstantUUIDWithBytes(
            nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4, 0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F
        )
    }
    private static var smartInterfaceID: CFUUID? {
        CFUUIDGetConstantUUIDWithBytes(
            nil, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6
        )
    }

    static func decodeTemperature(raw: [UInt8]) -> Metric<ThermalReading> {
        guard raw.count >= 6 else { return .unavailable(.collectionFailed) }
        // NVMe SMART/Health Information Log bytes [1..2]: Composite Temperature in Kelvin (little-endian).
        let kelvin = Int(raw[1]) | (Int(raw[2]) << 8)
        let celsius = Double(kelvin - 273)
        guard (1.0...125.0).contains(celsius) else { return .unavailable(.unsupported) }
        return .available(ThermalReading(celsius: celsius, sensorLabel: "NVMe SMART"))
    }

    static func readTemperature(forBlockDriver driver: io_registry_entry_t) -> Metric<ThermalReading> {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &parent) == KERN_SUCCESS else {
            return .unavailable(.unsupported)
        }
        defer { IOObjectRelease(parent) }
        guard IOObjectConformsTo(parent, "IONVMeBlockStorageDevice") != 0 else {
            return .unavailable(.unsupported)
        }
        var plugIn: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let kr = IOCreatePlugInInterfaceForService(parent, userClientTypeID, plugInInterfaceID, &plugIn, &score)
        guard kr == KERN_SUCCESS, let plugIn, let table = plugIn.pointee else {
            let reason: MetricAvailability = switch kr {
            case kIOReturnNotPrivileged: .permissionDenied
            case kIOReturnNoResources, kIOReturnBusy: .temporarilyUnavailable
            default: .unsupported
            }
            return .unavailable(reason)
        }
        // IODestroyPlugInInterface invokes Stop() before Release() so the exclusive NVMe SMART
        // user client is closed cleanly after each sample and subsequent refreshes succeed.
        defer { _ = IODestroyPlugInInterface(plugIn) }

        var smartPtr: LPVOID?
        let hr = withUnsafeMutablePointer(to: &smartPtr) { out in
            table.pointee.QueryInterface(plugIn, CFUUIDGetUUIDBytes(smartInterfaceID), out)
        }
        guard hr == S_OK, let smartPtr else { return .unavailable(.unsupported) }
        let vtable = smartPtr.assumingMemoryBound(to: UnsafeMutablePointer<InterfaceVTable>.self).pointee
        defer { _ = vtable.pointee.release(smartPtr) }

        var raw = [UInt8](repeating: 0, count: 512)
        let rc = raw.withUnsafeMutableBytes { buffer in
            vtable.pointee.smartReadData(smartPtr, buffer.baseAddress)
        }
        guard rc == kIOReturnSuccess else {
            return .unavailable(rc == kIOReturnNotPrivileged ? .permissionDenied : .collectionFailed)
        }
        return decodeTemperature(raw: raw)
    }
}
