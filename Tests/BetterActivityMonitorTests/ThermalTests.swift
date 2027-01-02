import AppKit
import Foundation
import IOKit
import Testing
@testable import BetterActivityMonitor

@Suite("Thermal sensors")
struct ThermalTests {
    @Test("SMC decoder handles flt, sp78, fpe2, and rejects invalid readings")
    func decodeSMCValues() {
        let fltType = ThermalSampler.fourCC("flt ")
        let sp78Type = ThermalSampler.fourCC("sp78")
        let fpe2Type = ThermalSampler.fourCC("fpe2")

        var floatVal: Float = 52.5
        let floatBytes = withUnsafeBytes(of: &floatVal) { Array($0) }
        #expect(ThermalSampler.decodeSMCValue(bytes: floatBytes, dataType: fltType) == 52.5)

        // sp78: 48.25 -> 48 * 256 + 64 = 0x3040 (big-endian)
        #expect(ThermalSampler.decodeSMCValue(bytes: [0x30, 0x40], dataType: sp78Type) == 48.25)

        // fpe2: 40.5 -> 162 = 0x00A2 (big-endian)
        #expect(ThermalSampler.decodeSMCValue(bytes: [0x00, 0xA2], dataType: fpe2Type) == 40.5)

        // Negative / zero / disconnected / out-of-range readings must be rejected.
        #expect(ThermalSampler.decodeSMCValue(bytes: [0x81, 0x00], dataType: sp78Type) == nil)
        #expect(ThermalSampler.decodeSMCValue(bytes: [0x00, 0x00], dataType: sp78Type) == nil)
        var tooHot: Float = 150.0
        #expect(ThermalSampler.decodeSMCValue(bytes: withUnsafeBytes(of: &tooHot) { Array($0) }, dataType: fltType) == nil)
        var nanVal = Float.nan
        #expect(ThermalSampler.decodeSMCValue(bytes: withUnsafeBytes(of: &nanVal) { Array($0) }, dataType: fltType) == nil)
        #expect(ThermalSampler.decodeSMCValue(bytes: [0x30], dataType: sp78Type) == nil)
    }

    @Test("Stride sampling preserves endpoints and caps sensor count")
    func strideSampling() {
        let items = Array(0..<48)
        let sampled = ThermalSampler.strideSample(items, limit: 12)
        #expect(sampled.count == 12)
        #expect(sampled.first == 0)
        #expect(sampled.last == 47)
        #expect(ThermalSampler.strideSample([1, 2, 3], limit: 10) == [1, 2, 3])
        #expect(ThermalSampler.strideSample([10, 20, 30], limit: 1) == [10])
    }

    @Test("SMC key classification maps Apple silicon and Intel sensor families")
    func classifyKeys() {
        let flt = ThermalSampler.fourCC("flt ")
        func key(_ name: String) -> SMCSensorKey {
            SMCSensorKey(code: ThermalSampler.fourCC(name), name: name, dataSize: 4, dataType: flt)
        }
        let m5Keys = (0..<20).map { key(String(format: "Tp%02X", $0)) }
            + (0..<24).map { key(String(format: "Tg%02X", $0)) }
            + (0..<12).map { key(String(format: "Tm%02X", $0)) }
            + [key("Tm0P"), key("TW0p"), key("TH0x")]
        let apple = ThermalSampler.classifySMCKeys(m5Keys, isAppleSilicon: true)
        #expect(apple.cpu.count == 12)
        #expect(apple.gpu.count == 8)
        #expect(apple.memory.count == 6)
        #expect(!apple.memory.contains { $0.name == "Tm0P" })
        #expect(apple.wifi.map(\.name) == ["TW0p"])
        #expect(apple.internalSSD.map(\.name) == ["TH0x"])

        // M3 fallback uses Tf* when Tg* is absent.
        let m3 = ThermalSampler.classifySMCKeys([key("Tp01"), key("Tf04"), key("Tf08")], isAppleSilicon: true)
        #expect(m3.gpu.map(\.name) == ["Tf04", "Tf08"])

        let intel = ThermalSampler.classifySMCKeys([key("TC0D"), key("TG0D"), key("TMA1"), key("TW0P"), key("TH0A")], isAppleSilicon: false)
        #expect(intel.cpu.map(\.name) == ["TC0D"])
        #expect(intel.gpu.map(\.name) == ["TG0D"])
        #expect(intel.memory.map(\.name) == ["TMA1"])
        #expect(intel.wifi.map(\.name) == ["TW0P"])
        #expect(intel.internalSSD.map(\.name) == ["TH0A"])
    }

    @Test("NVMe SMART log decodes Kelvin temperature and rejects invalid buffers")
    func decodeNVMeSMART() {
        var valid = [UInt8](repeating: 0, count: 512)
        // 312 K -> 39 °C (little-endian: 0x0138 -> [0x38, 0x01])
        valid[1] = 0x38
        valid[2] = 0x01
        let reading = NVMeSMARTThermal.decodeTemperature(raw: valid)
        #expect(reading.value?.celsius == 39)
        #expect(reading.value?.sensorLabel == "NVMe SMART")

        let zeroed = [UInt8](repeating: 0, count: 512)
        #expect(NVMeSMARTThermal.decodeTemperature(raw: zeroed).availability == .unsupported)
        #expect(NVMeSMARTThermal.decodeTemperature(raw: [0, 1]).availability == .collectionFailed)
    }

    @Test("Thermal aggregation filters bogus samples and preserves range")
    func aggregateReadings() throws {
        let reading = try #require(ThermalReading.aggregate([46.0, 50.0, 54.0, -20.0, 200.0, .nan]))
        #expect(reading.celsius == 50.0)
        #expect(reading.minCelsius == 46.0)
        #expect(reading.maxCelsius == 54.0)
        #expect(reading.sensorCount == 3)
        #expect(ThermalReading.aggregate([0, -5, 130]) == nil)
    }

    @Test("Live system sampler stays idle when refreshThermals is false and reports live temperatures when true")
    func liveThermalSampling() {
        let sampler = SystemSampler()
        let idle = sampler.sample(elapsed: nil, refreshWiFi: false, refreshThermals: false)
        #expect(idle.cpu.temperature.availability == .temporarilyUnavailable)
        #expect(idle.gpu.temperature.availability == .temporarilyUnavailable)

        let live = sampler.sample(elapsed: nil, refreshWiFi: true, refreshThermals: true)
        #if arch(arm64)
        #expect(live.cpu.temperature.value.map { (10.0...120.0).contains($0.celsius) } == true)
        #expect(live.gpu.temperature.value.map { (10.0...120.0).contains($0.celsius) } == true)
        #expect(live.memory.temperature.value.map { (10.0...120.0).contains($0.celsius) } == true)
        #expect(live.wifiTemperature.value.map { (10.0...120.0).contains($0.celsius) } == true)
        for disk in live.disks where disk.connection.value == "Apple Fabric" || disk.connection.value == "PCI-Express" {
            #expect(disk.temperature.value.map { (10.0...120.0).contains($0.celsius) } == true)
        }
        #endif
    }

    @Test("Repeated NVMe SMART reads tear down the plugin cleanly without locking out subsequent refreshes")
    func repeatedNVMeSMARTReadsSucceed() {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iter) }
        var checkedDisks = 0
        while case let driver = IOIteratorNext(iter), driver != 0 {
            defer { IOObjectRelease(driver) }
            let first = NVMeSMARTThermal.readTemperature(forBlockDriver: driver)
            guard first.value != nil else { continue }
            checkedDisks += 1
            let second = NVMeSMARTThermal.readTemperature(forBlockDriver: driver)
            let third = NVMeSMARTThermal.readTemperature(forBlockDriver: driver)
            #expect(second.value.map { (1.0...125.0).contains($0.celsius) } == true)
            #expect(third.value.map { (1.0...125.0).contains($0.celsius) } == true)
        }
        #if arch(arm64)
        #expect(checkedDisks > 0)
        #endif
    }

    @Test("PerformanceView displays temperatures across CPU, Memory, Disk, Network (Wi-Fi & Ethernet), and GPU")
    @MainActor func performanceViewDisplaysTemperatures() {
        let rate = Metric<Double>.available(1024)
        let live = SystemSampler().sample(elapsed: nil)
        let cpu = CPUSample(
            percent: .available(25), kernelPercent: .available(5), corePercents: live.cpu.corePercents,
            coreTiers: live.cpu.coreTiers, model: live.cpu.model, physicalCores: live.cpu.physicalCores,
            logicalCores: live.cpu.logicalCores, l1Bytes: live.cpu.l1Bytes, l2Bytes: live.cpu.l2Bytes,
            l3Bytes: live.cpu.l3Bytes, virtualizationSupported: live.cpu.virtualizationSupported,
            threads: live.cpu.threads, openFiles: live.cpu.openFiles, uptimeSeconds: live.cpu.uptimeSeconds,
            loadAverage: live.cpu.loadAverage,
            temperature: .available(ThermalReading(celsius: 52.3, minCelsius: 48.0, maxCelsius: 58.0, sensorCount: 12))
        )
        let memory = MemorySample(
            type: live.memory.type, manufacturer: live.memory.manufacturer,
            totalBytes: live.memory.totalBytes, usedBytes: live.memory.usedBytes,
            appBytes: live.memory.appBytes, wiredBytes: live.memory.wiredBytes,
            compressedBytes: live.memory.compressedBytes, cachedBytes: live.memory.cachedBytes,
            freeBytes: live.memory.freeBytes, availableBytes: live.memory.availableBytes,
            activeBytes: live.memory.activeBytes, purgeableBytes: live.memory.purgeableBytes,
            swapUsedBytes: live.memory.swapUsedBytes, swapTotalBytes: live.memory.swapTotalBytes,
            percent: live.memory.percent, pressurePercent: live.memory.pressurePercent,
            pressure: live.memory.pressure,
            temperature: .available(ThermalReading(celsius: 47.8, sensorCount: 6))
        )
        let disk = DiskSample(
            id: 42, model: .available("Test NVMe"), medium: .available("Solid State"),
            connection: .available("PCI-Express"), readBytesPerSecond: rate, writeBytesPerSecond: rate,
            readIOPS: .available(10), writeIOPS: .available(5), latencyMilliseconds: .available(0.4),
            temperature: .available(ThermalReading(celsius: 39.0, sensorLabel: "NVMe SMART"))
        )
        let gpu = GPUSample(
            model: .available("Apple M5 Ultra"), coreCount: .available(64),
            percent: .available(20), rendererPercent: .available(15), tilerPercent: .available(10),
            usedBytes: .available(1_073_741_824), allocatedBytes: .available(2_147_483_648),
            totalBytes: .unavailable(.notApplicable), isUnified: true,
            temperature: .available(ThermalReading(celsius: 48.5, sensorCount: 8))
        )
        let addresses = (1...6).map { "10.0.0.\($0)" } + (1...6).map { "fe80::\($0)" }
        let wifiLink = WiFiLink(phyMode: "802.11be (Wi-Fi 7)", transmitRate: 1921, channel: "85 (6 GHz, 160 MHz)",
                                signal: -32, noise: -97, security: "WPA3 Personal", transmitPower: 20)
        let wifiIface = InterfaceSample(id: "en1", name: "Wi-Fi", addresses: .available(addresses),
                                        receiveBytesPerSecond: rate, sendBytesPerSecond: rate,
                                        wifi: wifiLink, isPhysical: true, isWiFi: true,
                                        macAddress: "aa:bb:cc:dd:ee:ff", mtu: 1500,
                                        totalReceivedBytes: .available(2_147_483_648), totalSentBytes: .available(1_073_741_824),
                                        receiveErrors: 0, sendErrors: 0, drops: 0)
        let ethIface = InterfaceSample(id: "en0", name: "Ethernet", addresses: .available(["192.168.1.2"]),
                                       receiveBytesPerSecond: rate, sendBytesPerSecond: rate,
                                       wifi: nil, isPhysical: true, isWiFi: false,
                                       hardwareModel: "Realtek 8127 (10 GbE)", macAddress: "11:22:33:44:55:66",
                                       mtu: 9000, linkSpeedBitsPerSecond: 10_000_000_000,
                                       mediaSubType: "10Gbase-T", mediaOptions: ["full-duplex"],
                                       gateway: "192.168.1.1", dnsServers: ["192.168.1.1"],
                                       totalReceivedBytes: .available(10_737_418_240), totalSentBytes: .available(5_368_709_120),
                                       receiveErrors: 0, sendErrors: 0, drops: 0)
        let sample = SystemSample(
            cpu: cpu, memory: memory, disks: [disk], interfaces: [ethIface, wifiIface], gpu: gpu,
            diskReadBytesPerSecond: rate, diskWriteBytesPerSecond: rate,
            networkReceiveBytesPerSecond: rate, networkSendBytesPerSecond: rate,
            wifiTemperature: .available(ThermalReading(celsius: 46.6, sensorLabel: "TW0p"))
        )
        let snapshot = Snapshot(time: 1, gap: false, system: sample, processes: [], sessions: [:], history: [],
                                since: nil, historyError: nil, sampleMilliseconds: 1)
        let timeline = Timeline()
        timeline.append(snapshot)
        let view = PerformanceView(timeline: timeline)
        view.frame = NSRect(x: 0, y: 0, width: 720, height: 600)

        func visibleLabels() -> [String] {
            func collect(_ node: NSView) -> [String] {
                node.isHidden ? [] : ((node as? NSTextField).map { [$0.stringValue] } ?? []) + node.subviews.flatMap(collect)
            }
            return collect(view)
        }

        view.update(snapshot, target: .cpu)
        #expect(visibleLabels().contains("52.3 °C"))

        view.update(snapshot, target: .memory)
        #expect(visibleLabels().contains("47.8 °C"))

        view.update(snapshot, target: .disk(42))
        #expect(visibleLabels().contains("39.0 °C"))

        view.update(snapshot, target: .network("en1"))
        view.layoutSubtreeIfNeeded()
        let wifiLabels = visibleLabels()
        #expect(wifiLabels.contains("46.6 °C"))
        #expect(wifiLabels.contains("1921 Mbps"))
        #expect(wifiLabels.contains("-32 / -97 dBm · " + tr("Excellent", "极佳")))
        #expect(wifiLabels.contains("65 dB · " + tr("Excellent", "极佳")))
        #expect(wifiLabels.contains("20 mW"))
        #expect(wifiLabels.contains("2.0 GiB"))

        view.update(snapshot, target: .network("en0"))
        view.layoutSubtreeIfNeeded()
        let ethLabels = visibleLabels()
        #expect(!ethLabels.contains("46.6 °C"))
        #expect(ethLabels.contains("Realtek 8127 (10 GbE) · en0"))
        #expect(ethLabels.contains("10 Gbps"))
        #expect(ethLabels.contains("9000"))
        #expect(ethLabels.contains("192.168.1.1"))
        #expect(ethLabels.contains("11:22:33:44:55:66"))
        #expect(ethLabels.contains("10.0 GiB"))
        #expect(ethLabels.contains("5.0 GiB"))
        #expect(ethLabels.contains("0 / 0"))

        view.update(snapshot, target: .gpu)
        #expect(visibleLabels().contains("48.5 °C"))
    }

    @Test("Link speed and media description format Ethernet speeds cleanly without 32-bit overflow")
    func formatNetworkLinkDetails() {
        #expect(InterfaceSample.formatLinkSpeed(10_000_000_000) == "10 Gbps")
        #expect(InterfaceSample.formatLinkSpeed(2_500_000_000) == "2.5 Gbps")
        #expect(InterfaceSample.formatLinkSpeed(1_000_000_000) == "1 Gbps")
        #expect(InterfaceSample.formatLinkSpeed(100_000_000) == "100 Mbps")
        #expect(InterfaceSample.linkDescription(speedBps: 10_000_000_000, mediaSubType: "10Gbase-T",
                                                mediaOptions: ["full-duplex"], chinese: false) == "10 Gbps (10Gbase-T, Full Duplex)")
        #expect(InterfaceSample.linkDescription(speedBps: 10_000_000_000, mediaSubType: "10Gbase-T",
                                                mediaOptions: ["full-duplex"], chinese: true) == "10 Gbps（10Gbase-T，全双工）")
        #expect(InterfaceSample.linkDescription(speedBps: nil, mediaSubType: "autoselect",
                                                mediaOptions: [], chinese: false) == nil)
        #expect(WiFiLink(phyMode: nil, transmitRate: 0, channel: nil, signal: -35, noise: -95, security: nil).snr == 60)
        #expect(WiFiLink.Quality.forSignal(-39) == .excellent)
        #expect(WiFiLink.Quality.forSignal(-55) == .veryGood)
        #expect(WiFiLink.Quality.forSignal(-65) == .good)
        #expect(WiFiLink.Quality.forSignal(-75) == .fair)
        #expect(WiFiLink.Quality.forSignal(-85) == .poor)
        #expect(WiFiLink.Quality.forSNR(55) == .excellent)
        #expect(WiFiLink.Quality.forSNR(30) == .veryGood)
        #expect(WiFiLink.Quality.forSNR(20) == .good)
        #expect(WiFiLink.Quality.forSNR(12) == .fair)
        #expect(WiFiLink.Quality.forSNR(8) == .poor)

        let appleN1 = InterfaceSample.resolveHardwareIdentity(
            vendor: nil, model: nil,
            wifiHardwareVersion: "chip id: 0x11 api 1.2 firmware [Rev 93.1.7 PrxB1 dF=0] phy [30.1.151.0], core80211 [345.1.8 N1_b ]",
            pciVendorID: 0x106B, pciDeviceID: 0x1902, pciName: "pci106b,1902"
        )
        #expect(appleN1.model == "Apple N1 Wireless")
        #expect(appleN1.detail?.contains("pci106b,1902") == true)

        let broadcom = InterfaceSample.resolveHardwareIdentity(
            vendor: nil, model: nil, wifiHardwareVersion: "Broadcom BCM4387 1.0",
            pciVendorID: 0x14E4, pciDeviceID: 0x4433, pciName: "pci14e4,4433"
        )
        #expect(broadcom.model == "Broadcom BCM4387")

        let ethernet = InterfaceSample.resolveHardwareIdentity(
            vendor: "Realtek", model: "8127 (10 GbE)", wifiHardwareVersion: nil,
            pciVendorID: nil, pciDeviceID: nil, pciName: nil
        )
        #expect(ethernet.model == "Realtek 8127 (10 GbE)")
    }
}
