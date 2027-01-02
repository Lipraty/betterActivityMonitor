import Darwin
import Foundation

/// The image UUID changes on exec, which can leave the BSD creation time unchanged.
struct ProcessID: Hashable, Sendable {
    let pid: pid_t
    let startNS: UInt64
    let image: UUID?
}

enum ProcessTier: Int, CaseIterable, Sendable {
    case apps, background, system
}

struct Account: Sendable {
    let uid: uid_t
    let name: String
    let fullName: String

    init(_ uid: uid_t) {
        self.uid = uid
        var entry = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16_384)
        let names = buffer.withUnsafeMutableBufferPointer { storage -> (String, String)? in
            guard getpwuid_r(uid, &entry, storage.baseAddress, storage.count, &result) == 0, result != nil else { return nil }
            return (String(cString: entry.pw_name), String(cString: entry.pw_gecos))
        }
        name = names?.0 ?? String(uid)
        fullName = names.flatMap { $0.1.isEmpty ? nil : $0.1 } ?? name
    }
}

/// Present bundled helpers under their outer application, without reading Info.plist on a tick.
struct ApplicationBundle: Sendable {
    let path: String
    let name: String

    init?(executable: String?) {
        guard let executable, let range = executable.range(of: ".app/"),
              let last = executable[..<range.lowerBound].lastIndex(of: "/") else { return nil }
        path = String(executable[..<range.upperBound].dropLast())
        name = String(executable[executable.index(after: last)..<range.lowerBound])
    }
}

/// Retain strings once per process lifetime, not once per sample or table row.
final class ProcessMetadata: Sendable {
    let id: ProcessID
    let account: Account
    let name: String
    let path: Metric<String>
    let bundle: String?
    let displayName: String
    let sortName: String
    let searchText: String
    let groupKey: String
    let tier: ProcessTier
    let architecture: String
    let canControl: Bool

    init(id: ProcessID, account: Account, command: String, path: Metric<String>, translated: Bool) {
        self.id = id
        self.account = account
        self.path = path
        let executable = path.value
        let app = ApplicationBundle(executable: executable)
        bundle = app?.path
        let file = executable?.split(separator: "/").last.map(String.init)
        name = file ?? command
        sortName = name.lowercased()
        displayName = app?.name ?? name
        searchText = [displayName, name, executable, String(id.pid), account.name, account.fullName]
            .compactMap { $0 }
            .joined(separator: "\0")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        groupKey = bundle ?? executable ?? "\(account.uid):\(command)"
        if id.pid <= 1 || account.uid == 0 || account.name.hasPrefix("_") ||
            executable?.hasPrefix("/System/Library/") == true || executable?.hasPrefix("/usr/libexec/") == true {
            tier = .system
        } else {
            tier = bundle == nil ? .background : .apps
        }
        #if arch(arm64)
        architecture = translated ? "x86_64 (Rosetta)" : "arm64"
        #else
        architecture = "x86_64"
        #endif
        canControl = id.pid > 1 && id.pid != getpid() && id.startNS > 0 && id.image != nil && account.uid == geteuid()
    }
}

struct ResourceUsage: Sendable {
    let cpu: Metric<Double>
    let memory: Metric<UInt64>
    let readRate: Metric<Double>
    let writeRate: Metric<Double>
    let power: Metric<Double>

    var diskRate: Metric<Double> {
        readRate.flatMap { read in writeRate.map { read + $0 } }
    }
}

struct ProcessSample: Sendable, Identifiable {
    let metadata: ProcessMetadata
    let parent: pid_t
    let status: Int32
    let nice: Int32
    let usage: ResourceUsage
    let cpuTime: Metric<Double>
    let resident: Metric<UInt64>
    let threads: Metric<Int32>
    let files: Metric<Int>
    var id: ProcessID { metadata.id }
}

struct ProcessCounters {
    let cpuTicks: UInt64
    let read: UInt64
    let written: UInt64
    let nanojoules: UInt64

    init(_ raw: rusage_info_v6) {
        cpuTicks = raw.ri_user_time + raw.ri_system_time
        read = raw.ri_diskio_bytesread
        written = raw.ri_diskio_byteswritten
        nanojoules = raw.ri_energy_nj
    }

    static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    func delta(_ key: KeyPath<Self, UInt64>, since old: Self?) -> Metric<UInt64> {
        guard let old, self[keyPath: key] >= old[keyPath: key] else { return .unavailable(.temporarilyUnavailable) }
        return .available(self[keyPath: key] - old[keyPath: key])
    }
}

func processStartNanoseconds(sec: Int64, usec: Int64) -> UInt64 {
    guard sec >= 0, usec >= 0 else { return 0 }
    let (secNS, secOverflow) = UInt64(sec).multipliedReportingOverflow(by: 1_000_000_000)
    let (usecNS, usecOverflow) = UInt64(usec).multipliedReportingOverflow(by: 1_000)
    guard !secOverflow, !usecOverflow else { return 0 }
    let (total, sumOverflow) = secNS.addingReportingOverflow(usecNS)
    return sumOverflow ? 0 : total
}

func processUsage(_ pid: pid_t) -> Metric<rusage_info_v6> {
    var info = rusage_info_v6()
    // libproc declares the output as void ** but fills a struct of the requested flavor in place.
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
        }
    }
    return result == 0 ? .available(info) : .unavailable(.failure(errno))
}

private func stringFromBuffer<T>(_ buffer: inout T) -> String {
    withUnsafeBytes(of: &buffer) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}

/// Confined to the sampler actor. One bulk BSD query includes other users' protected processes.
final class ProcessSampler {
    private struct Cached {
        let metadata: ProcessMetadata
        let counters: ProcessCounters?
    }
    private var previous = [pid_t: Cached]()
    private var accounts = [uid_t: Account]()
    private var processes = [kinfo_proc](repeating: .init(), count: 1024)
    private var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
    private var descriptors = [proc_fdinfo](repeating: .init(), count: 128)
    private let coreCount = Double(ProcessInfo.processInfo.activeProcessorCount)
    private let userID = geteuid()

    private func readProcessList() throws -> Int {
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, Int32(0)]
        let stride = MemoryLayout<kinfo_proc>.stride
        while true {
            var size = processes.count * stride
            if sysctl(&query, 4, &processes, &size, nil, 0) == 0 { return size / stride }
            guard errno == ENOMEM, sysctl(&query, 4, nil, &size, nil, 0) == 0, size >= processes.count * stride
            else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            processes = Array(repeating: .init(), count: size / stride + 128)
        }
    }

    private func metadata(for id: ProcessID, process: kinfo_proc) -> ProcessMetadata {
        let uid = process.kp_eproc.e_ucred.cr_uid
        let account = accounts[uid] ?? Account(uid)
        accounts[uid] = account
        let length = proc_pidpath(id.pid, &path, UInt32(path.count))
        let executable: Metric<String> = length > 0
            ? .available(String(decoding: path.prefix(Int(length)), as: UTF8.self))
            : .unavailable(.failure(errno))
        var command = process.kp_proc.p_comm
        return ProcessMetadata(id: id, account: account, command: stringFromBuffer(&command), path: executable,
                               translated: process.kp_proc.p_flag & P_TRANSLATED != 0)
    }

    private func threadCount(_ pid: pid_t) -> Metric<Int32> {
        var task = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size else { return .unavailable(.failure(errno)) }
        return .available(task.pti_threadnum)
    }

    /// The inspector can request one thread count without collecting task info for every PID.
    func threads(for id: ProcessID) -> Metric<Int32> {
        var info = proc_taskallinfo()
        let size = Int32(MemoryLayout<proc_taskallinfo>.stride)
        guard proc_pidinfo(id.pid, PROC_PIDTASKALLINFO, 0, &info, size) == size else {
            return .unavailable(.failure(errno))
        }
        let start = processStartNanoseconds(sec: Int64(bitPattern: info.pbsd.pbi_start_tvsec),
                                            usec: Int64(bitPattern: info.pbsd.pbi_start_tvusec))
        guard start > 0, start == id.startNS else { return .unavailable(.collectionFailed) }
        return .available(info.ptinfo.pti_threadnum)
    }

    private func fileCount(_ pid: pid_t) -> Metric<Int> {
        let stride = MemoryLayout<proc_fdinfo>.stride
        while true {
            let size = Int32(descriptors.count * stride)
            errno = 0
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, size)
            if bytes < 0 || (bytes == 0 && errno != 0) { return .unavailable(.failure(errno)) }
            if bytes < size { return .available(Int(bytes) / stride) }
            // Probe kernel FD-table capacity once to avoid repeated doubling syscalls.
            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            let nextCount = max(descriptors.count * 2, needed > 0 ? Int(needed) / stride + 64 : descriptors.count * 2)
            descriptors = Array(repeating: .init(), count: nextCount)
        }
    }

    func sample(elapsed: Double?, details: Bool, record: ((UsageDelta) -> Void)? = nil) throws -> [ProcessSample] {
        if !details, descriptors.count > 128 {
            descriptors = [proc_fdinfo](repeating: .init(), count: 128)
        }
        let count = try readProcessList()
        var result = [ProcessSample]()
        result.reserveCapacity(count)
        var next = [pid_t: Cached](minimumCapacity: count)
        let now = Date()
        let rate: Metric<Double>
        if let elapsed, elapsed > 0 {
            rate = .available(1 / elapsed)
        } else {
            rate = .unavailable(.temporarilyUnavailable)
        }
        for index in 0..<count {
            let bsd = processes[index]
            let pid = bsd.kp_proc.p_pid
            let start = bsd.kp_proc.p_un.__p_starttime
            let startNS = processStartNanoseconds(sec: Int64(start.tv_sec), usec: Int64(start.tv_usec))
            let uid = bsd.kp_eproc.e_ucred.cr_uid
            let raw: Metric<rusage_info_v6> = uid == userID || userID == 0 ? processUsage(pid) : .unavailable(.permissionDenied)
            let id = ProcessID(pid: pid, startNS: startNS, image: raw.value.map { UUID(uuid: $0.ri_uuid) })
            let old = previous[pid].flatMap { $0.metadata.id == id && $0.metadata.account.uid == uid ? $0 : nil }
            let meta = old?.metadata ?? metadata(for: id, process: bsd)
            let previousCounters = rate.value == nil ? nil : old?.counters
            let counters = raw.map(ProcessCounters.init)
            next[pid] = Cached(metadata: meta, counters: counters.value)
            let cpu = counters.flatMap { $0.delta(\.cpuTicks, since: previousCounters) }.map { Double($0) * ProcessCounters.secondsPerTick }
            let read = counters.flatMap { $0.delta(\.read, since: previousCounters) }
            let written = counters.flatMap { $0.delta(\.written, since: previousCounters) }
            let energy = counters.flatMap { $0.delta(\.nanojoules, since: previousCounters) }
            let usage = ResourceUsage(
                cpu: cpu.flatMap { seconds in rate.map { min(100, 100 * seconds * $0 / coreCount) } },
                memory: raw.map(\.ri_phys_footprint),
                readRate: read.flatMap { bytes in rate.map { Double(bytes) * $0 } },
                writeRate: written.flatMap { bytes in rate.map { Double(bytes) * $0 } },
                power: energy.flatMap { nj in rate.map { Double(nj) * $0 / 1e9 } }
            )
            result.append(ProcessSample(
                metadata: meta, parent: bsd.kp_eproc.e_ppid, status: Int32(bsd.kp_proc.p_stat), nice: Int32(bsd.kp_proc.p_nice),
                usage: usage, cpuTime: counters.map { Double($0.cpuTicks) * ProcessCounters.secondsPerTick },
                resident: raw.map(\.ri_resident_size),
                threads: raw.flatMap { _ in details ? threadCount(pid) : .unavailable(.temporarilyUnavailable) },
                files: raw.flatMap { _ in details ? fileCount(pid) : .unavailable(.temporarilyUnavailable) }
            ))
            if let record, previousCounters != nil, counters.value != nil {
                record(UsageDelta(key: meta.groupKey, name: meta.displayName, path: meta.bundle ?? meta.path.value,
                                  isApp: meta.tier == .apps, cpuSeconds: cpu, readBytes: read, writeBytes: written, seen: now))
            }
        }
        previous = next
        return result
    }

    func loginSessions() -> [String: [String]] {
        var sessions: [String: [String]] = [:]
        setutxent()
        defer { endutxent() }
        while let entry = getutxent() {
            var session = entry.pointee
            guard session.ut_type == USER_PROCESS else { continue }
            let name = stringFromBuffer(&session.ut_user)
            let line = stringFromBuffer(&session.ut_line)
            if !name.isEmpty { sessions[name, default: []].append(line) }
        }
        return sessions
    }
}
