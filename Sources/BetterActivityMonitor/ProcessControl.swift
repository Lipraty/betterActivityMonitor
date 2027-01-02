import Darwin
import Foundation

enum ProcessCommand: Equatable, Sendable {
    case terminate, terminateTree, forceQuit, suspend, resume, priority(Int32)
}

enum ProcessControlError: Error, Equatable {
    case protectedProcess(pid_t)
    case stale(pid_t)
    case failed(pid_t, Int32)
}

enum ProcessControl {
    /// Only act on the tree the user saw and approved. Never add a newly spawned child by PID alone.
    static func targets(for root: ProcessSample, in processes: [ProcessSample]) -> [ProcessSample] {
        let children = Dictionary(grouping: processes, by: \.parent)
        var seen = Set<pid_t>()
        var targets = [ProcessSample]()
        func visit(_ node: ProcessSample) {
            guard seen.insert(node.id.pid).inserted else { return }
            for child in children[node.id.pid] ?? [] where child.id.startNS >= node.id.startNS { visit(child) }
            targets.append(node)
        }
        visit(root)
        return targets
    }

    static func verify(_ target: ProcessID) throws {
        let pid = target.pid
        guard pid > 1, pid != getpid(), target.startNS > 0, let image = target.image else {
            throw ProcessControlError.protectedProcess(pid)
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == pid, info.pbi_uid == geteuid() else {
            throw ProcessControlError.stale(pid)
        }
        let startNS = processStartNanoseconds(sec: Int64(bitPattern: info.pbi_start_tvsec),
                                              usec: Int64(bitPattern: info.pbi_start_tvusec))
        guard startNS > 0, startNS == target.startNS,
              let usage = processUsage(pid).value, UUID(uuid: usage.ri_uuid) == image else {
            throw ProcessControlError.stale(pid)
        }
    }

    static func perform(_ command: ProcessCommand, targets: [ProcessID]) throws {
        // Preflight a tree before changing any process, then verify again immediately before each syscall.
        if command == .terminateTree { try targets.forEach(verify) }
        for id in targets {
            try verify(id)
            let result: Int32 = switch command {
            case .terminate, .terminateTree: kill(id.pid, SIGTERM)
            case .forceQuit: kill(id.pid, SIGKILL)
            case .suspend: kill(id.pid, SIGSTOP)
            case .resume: kill(id.pid, SIGCONT)
            case .priority(let level): setpriority(PRIO_PROCESS, UInt32(id.pid), level)
            }
            if result != 0 { throw ProcessControlError.failed(id.pid, errno) }
        }
    }
}
