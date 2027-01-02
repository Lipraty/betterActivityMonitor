import Foundation
import os

struct CoreTier: Equatable, Sendable {
    let name: String
    let cores: [Int]

    private static let fastestFirst = ["P", "M", "E"]
    private static let logger = Logger(subsystem: "app.betteractivitymonitor", category: "cpu-topology")

    static func resolve(clusters: [Int: String], levels: [(name: String, count: Int)]) -> [CoreTier] {
        let groups = Dictionary(grouping: clusters.keys) { clusters[$0] ?? "" }
        guard levels.count > 1, groups.count == levels.count,
              groups.keys.allSatisfy(fastestFirst.contains),
              clusters.keys.sorted() == Array(0..<clusters.count) else {
            logger.notice("core_tiers_unresolved clusters=\(clusters.count, privacy: .public) types=\(groups.keys.sorted().joined(separator: ","), privacy: .public) levels=\(levels.count, privacy: .public)")
            return []
        }
        let tiers = zip(fastestFirst.compactMap { groups[$0] }, levels).map { cores, level in
            CoreTier(name: level.name, cores: cores.sorted())
        }
        guard zip(tiers, levels).allSatisfy({ $0.cores.count == $1.count }) else {
            logger.error("core_tiers_count_mismatch resolved=\(tiers.map { "\($0.name):\($0.cores.count)" }.joined(separator: ","), privacy: .public) expected=\(levels.map { "\($0.name):\($0.count)" }.joined(separator: ","), privacy: .public)")
            return []
        }
        logger.info("core_tiers_resolved tiers=\(tiers.map { "\($0.name):\($0.cores.count)" }.joined(separator: ","), privacy: .public)")
        return tiers
    }

    static func columns(for counts: [Int], in size: CGSize) -> Int {
        let total = counts.reduce(0, +)
        guard total > 0, size.width > 0, size.height > 0 else { return 1 }
        let ideal = sqrt(CGFloat(total) * size.width / size.height)
        func cost(_ columns: Int) -> CGFloat {
            let blanks = counts.reduce(0) { $0 + (columns - $1 % columns) % columns }
            return abs(CGFloat(columns) - ideal) + CGFloat(blanks) / 2
        }
        return (1...(counts.max() ?? 1)).min { cost($0) < cost($1) } ?? 1
    }
}
