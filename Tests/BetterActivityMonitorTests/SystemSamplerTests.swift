import Foundation
import Testing
@testable import BetterActivityMonitor

struct SystemSamplerTests {
    @Test func blockStorageStatisticsUseDeltasAndServiceTime() {
        var disk = DiskState(device: nil, bus: ["Physical Interconnect": "Apple Fabric"])
        let initial: NSDictionary = [
            "Bytes (Read)": 4_294_967_295, "Bytes (Write)": 120,
            "Operations (Read)": 10, "Operations (Write)": 2,
            "Total Time (Read)": 1_000_000, "Total Time (Write)": 500_000,
        ]
        let current: NSDictionary = [
            "Bytes (Read)": 4_294_971_391, "Bytes (Write)": 120,
            "Operations (Read)": 13, "Operations (Write)": 3,
            "Total Time (Read)": 3_000_000, "Total Time (Write)": 1_500_000,
        ]
        let first = disk.sample(id: 9, stats: initial, elapsed: nil)
        #expect(first.readBytesPerSecond.availability == .temporarilyUnavailable)
        let row = disk.sample(id: 9, stats: current, elapsed: 0.5)
        #expect(row.readBytesPerSecond.value == 8192)
        #expect(row.writeBytesPerSecond.value == 0)
        #expect(row.readIOPS.value == 6)
        #expect(row.writeIOPS.value == 2)
        #expect(row.latencyMilliseconds.value == 0.75)
        let idle = disk.sample(id: 9, stats: current, elapsed: 1)
        #expect(idle.latencyMilliseconds.availability == .notApplicable)
    }

    @Test func gapsAndMissingStatisticsResetBaselines() {
        var disk = DiskState(device: nil, bus: nil)
        func sample(_ count: Int?, elapsed: Double?) -> DiskSample {
            let stats: NSDictionary? = count.map { ["Bytes (Read)": $0] }
            return disk.sample(id: 7, stats: stats, elapsed: elapsed)
        }
        _ = sample(10, elapsed: nil)
        let gap = sample(50, elapsed: nil)
        #expect(gap.readBytesPerSecond.availability == .temporarilyUnavailable)
        let resumed = sample(54, elapsed: 2)
        #expect(resumed.readBytesPerSecond.value == 2)
        #expect(resumed.writeBytesPerSecond.availability == .unsupported)
        let reset = sample(1, elapsed: 2)
        #expect(reset.readBytesPerSecond.availability == .temporarilyUnavailable)
        _ = sample(nil, elapsed: 1)
        let reconnected = sample(50, elapsed: 1)
        #expect(reconnected.readBytesPerSecond.availability == .temporarilyUnavailable)
        disk.reset()
        let reinserted = sample(100, elapsed: 1)
        #expect(reinserted.readBytesPerSecond.availability == .temporarilyUnavailable)
    }

    @Test func aggregateNetworkRateExcludesVirtualInterfacesWhenPhysicalExist() {
        func iface(_ id: String, rx: Double, tx: Double, physical: Bool? = nil) -> InterfaceSample {
            InterfaceSample(id: id, name: nil, addresses: .unavailable(.notApplicable),
                            receiveBytesPerSecond: .available(rx), sendBytesPerSecond: .available(tx),
                            wifi: nil, isPhysical: physical)
        }
        let mixed = [
            iface("en0", rx: 1_000, tx: 200, physical: true),
            iface("utun4", rx: 1_000, tx: 200, physical: false),
            iface("llw0", rx: 50, tx: 10, physical: false),
            iface("anri0", rx: 25, tx: 5, physical: false),
        ]
        #expect(SystemSampler.aggregateNetworkRate(mixed, \.receiveBytesPerSecond).value == 1_000)
        #expect(SystemSampler.aggregateNetworkRate(mixed, \.sendBytesPerSecond).value == 200)

        let dualPhysical = mixed + [iface("en1", rx: 500, tx: 100, physical: true)]
        #expect(SystemSampler.aggregateNetworkRate(dualPhysical, \.receiveBytesPerSecond).value == 1_500)
        #expect(SystemSampler.aggregateNetworkRate(dualPhysical, \.sendBytesPerSecond).value == 300)

        let virtualOnly = [iface("utun0", rx: 300, tx: 40, physical: false)]
        #expect(SystemSampler.aggregateNetworkRate(virtualOnly, \.receiveBytesPerSecond).value == 300)
        #expect(SystemSampler.aggregateNetworkRate([], \.receiveBytesPerSecond).availability == .notApplicable)
    }

    @Test func liveHardwareTelemetryExcludesEmptyMediaAndReportsAppleSiliconGPU() {
        let sample = SystemSampler().sample(elapsed: nil)
        #expect(!sample.disks.contains { $0.connection.value == "Secure Digital" && $0.model.value == "Built In SDXC Reader" && $0.medium.availability == .unsupported })
        #if arch(arm64)
        #expect(sample.gpu.isUnified)
        #expect((sample.gpu.coreCount.value ?? 0) > 0)
        #expect(sample.gpu.allocatedBytes.value != nil)
        #endif
    }
}
