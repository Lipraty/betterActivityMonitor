import AppKit
import Testing
@testable import BetterActivityMonitor

@MainActor
@Test func chartShowsBreaksWithoutDroppingLaterSamples() throws {
    _ = NSApplication.shared
    let chart = HistoryChart(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
    chart.wantsLayer = true
    chart.showKernel = false
    let layer = try #require(chart.layer)
    func alpha(_ gap: Bool, missing: Bool = false) throws -> [UInt8] {
        let timeline = Timeline()
        for tick in 0...3 {
            let value: Metric<Double> = missing && tick == 1 ? .unavailable(.temporarilyUnavailable) : .available(75)
            timeline.append(Snapshot(time: Double(tick * 15), gap: gap && tick == 2, system: sample(value),
                                     processes: [], sessions: [:], history: [], since: nil, historyError: nil,
                                     sampleMilliseconds: 1))
        }
        chart.timeline = timeline
        chart.refresh()
        chart.updateLayer()
        let context = try #require(CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8,
                                             bytesPerRow: 1200, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        layer.render(in: context)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Probe the fill between grid lines, before the break, inside it and after it.
        return [112, 187, 262].map { pixels[(300 * 54 + $0) * 4 + 3] }
    }
    let full = try alpha(false)
    #expect(full.allSatisfy { $0 > 0 })
    #expect(try alpha(true) == [full[0], 0, full[2]])
    #expect(try alpha(false, missing: true) == [0, 0, full[2]])
}

@MainActor
@Test func resourceHeaderRedrawsTotalsAtBackingScale() throws {
    _ = NSApplication.shared
    let pane = DetailPane()
    let window = NSWindow(contentViewController: pane)
    window.setContentSize(NSSize(width: 960, height: 400))
    pane.present(.processes)
    let scroll = try #require(pane.table.subviews.compactMap { $0 as? NSScrollView }.first)
    let table = try #require(scroll.documentView as? NSTableView)
    let header = try #require(table.headerView)

    func total(_ cpu: Double) throws -> Data {
        let snapshot = Snapshot(time: 0, gap: false, system: sample(.available(cpu)), processes: [], sessions: [:],
                                history: [], since: nil, historyError: nil, sampleMilliseconds: 0)
        pane.table.update(snapshot)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        let index = table.column(withIdentifier: .init(Column.cpu.rawValue))
        let rect = header.headerRect(ofColumn: index)
        let bitmap = try #require(header.bitmapImageRepForCachingDisplay(in: rect))
        header.cacheDisplay(in: rect, to: bitmap)
        #expect(bitmap.pixelsWide == Int(ceil(rect.width * window.backingScaleFactor)))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    let initial = try total(12)
    let changed = try total(87)
    #expect(initial != changed)
}

private func sample(_ percent: Metric<Double>) -> SystemSample {
    let missing = MetricAvailability.unsupported
    let bytes = Metric<UInt64>.unavailable(missing)
    let rate = Metric<Double>.unavailable(missing)
    let cpu = CPUSample(percent: percent, kernelPercent: rate, corePercents: [], model: .unavailable(missing),
                        physicalCores: .unavailable(missing), logicalCores: .unavailable(missing),
                        l1Bytes: bytes, l2Bytes: bytes, l3Bytes: bytes, virtualizationSupported: .unavailable(missing),
                        threads: .unavailable(missing), openFiles: bytes, uptimeSeconds: rate, loadAverage: .unavailable(missing))
    let memory = MemorySample(totalBytes: bytes, usedBytes: bytes, appBytes: bytes, wiredBytes: bytes, compressedBytes: bytes,
                              cachedBytes: bytes, freeBytes: bytes, availableBytes: bytes, activeBytes: bytes,
                              purgeableBytes: bytes, swapUsedBytes: bytes, swapTotalBytes: bytes, percent: rate,
                              pressurePercent: rate, pressure: .unavailable(missing))
    let gpu = GPUSample(model: .unavailable(missing), percent: rate, rendererPercent: rate, tilerPercent: rate,
                        usedBytes: bytes, totalBytes: bytes, isUnified: true)
    return SystemSample(cpu: cpu, memory: memory, disks: [], interfaces: [], gpu: gpu,
                        diskReadBytesPerSecond: rate, diskWriteBytesPerSecond: rate,
                        networkReceiveBytesPerSecond: rate, networkSendBytesPerSecond: rate)
}
