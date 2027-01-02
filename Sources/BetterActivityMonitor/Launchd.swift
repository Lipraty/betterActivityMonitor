import CoreFoundation
import Darwin
import Foundation
import Synchronization

enum LaunchdDomain: Hashable, Sendable {
    case gui(uid_t), system

    var specifier: String {
        switch self {
        case .gui(let uid): "gui/\(uid)"
        case .system: "system"
        }
    }
}

enum LaunchdSource: Hashable, Sendable {
    case userAgent, globalAgent, appleAgent, globalDaemon, appleDaemon

    fileprivate var isDaemon: Bool { self == .globalDaemon || self == .appleDaemon }
    fileprivate var isApple: Bool { self == .appleAgent || self == .appleDaemon }
    fileprivate var permitsServiceControl: Bool { self == .userAgent || self == .globalAgent }
}

enum LaunchdExit: Equatable, Sendable {
    case code(Int32), signal(Int32)
    /// launchd can report an annotated exit instead of a numeric status.
    case reported(String)
}

enum LaunchdJobState: Equatable, Sendable {
    case running, stopped, exited(LaunchdExit), notLoaded, unknown
}

enum LaunchdServiceAction: Sendable { case start, stop, restart }

struct LaunchdStartupApp: Identifiable, Sendable {
    var id: URL { plistURL }
    let label: String
    let bundle: ApplicationBundle?
    var name: String { bundle?.name ?? label }
    var publisher: String? { launchdPublisher(label) }
    let program: String?
    let arguments: [String]
    let plistURL: URL
    let source: LaunchdSource
    let enabled: Metric<Bool>
    let canToggle: Bool
}

struct LaunchdJob: Identifiable, Sendable {
    var id: String { "\(domain.specifier)/\(label)" }
    var publisher: String? { launchdPublisher(label) }
    let label: String
    let domain: LaunchdDomain
    let pid: Metric<Int32>
    let lastExit: Metric<LaunchdExit>
    let state: LaunchdJobState
    let source: LaunchdSource?
    let program: String?
    let plistURL: URL?
    let canStart: Bool
    var canRestart: Bool { canStart }
    var canStop: Bool { canStart && pid.value != nil }
    var isReadOnly: Bool { !canStart }
}

struct LaunchdStartupSnapshot: Sendable {
    let apps: [LaunchdStartupApp]
    let errors: [LaunchdError]
}

struct LaunchdServiceSnapshot: Sendable {
    let jobs: [LaunchdJob]
    let errors: [LaunchdError]
    let restrictedCount: Int
}

enum LaunchdError: LocalizedError, Sendable {
    case protectedTarget, changedConfiguration, serviceNotRunning
    case invalidConfiguration(URL, String)
    case restrictedDaemon(URL)
    case unrecognizedOutput(String, String)
    case commandFailed(String, String, Int32, String)
    case commandIO(String, String, String)
    case timedOut(String, String)

    var errorDescription: String? {
        switch self {
        case .protectedTarget: "This launchd job cannot be changed by this application."
        case .changedConfiguration: "The launchd configuration changed or is ambiguous. Refresh before trying again."
        case .serviceNotRunning: "The service is no longer running."
        case .invalidConfiguration(let url, let reason): "Could not read \(url.path): \(reason)"
        case .restrictedDaemon(let url): "Permission denied reading \(url.path)."
        case .unrecognizedOutput(let command, let target): "Unrecognized output from launchctl \(command) \(target)."
        case .commandFailed(let command, let target, let status, let message):
            "launchctl \(command) \(target) failed (\(status)).\(message.isEmpty ? "" : " \(message)")"
        case .commandIO(let command, let target, let message): "Could not run launchctl \(command) \(target): \(message)"
        case .timedOut(let command, let target): "launchctl \(command) \(target) timed out. Refresh to check the current state."
        }
    }

    fileprivate var availability: MetricAvailability {
        switch self {
        case .protectedTarget, .restrictedDaemon: .permissionDenied
        case .timedOut, .serviceNotRunning, .changedConfiguration: .temporarilyUnavailable
        case .commandFailed(_, _, let status, let message):
            if status == EPERM || status == EACCES { .permissionDenied }
            else if message.contains("Could not find domain") { .temporarilyUnavailable }
            else { .collectionFailed }
        default: .collectionFailed
        }
    }
}

/// These synchronous calls are for on-demand use off the main actor.
struct LaunchdBackend: Sendable {
    private let uid = getuid()
    private var gui: LaunchdDomain { .gui(uid) }
    private var controlUID: uid_t? { uid == geteuid() && uid != 0 ? uid : nil }
    private let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()

    func startupApps() -> LaunchdStartupSnapshot {
        var errors: [LaunchdError] = []
        let definitions = readConfigurations([.userAgent, .globalAgent], errors: &errors)
        if Task.isCancelled { return LaunchdStartupSnapshot(apps: [], errors: []) }
        let counts = Dictionary(grouping: definitions, by: \.label).mapValues(\.count)
        let overrides = Result { () throws(LaunchdError) in
            try LaunchdParser.enabledOverrides(LaunchdCommand.run(["print-disabled", gui.specifier]), domain: gui)
        }
        if case .failure(let error) = overrides { errors.append(error) }
        let apps = definitions.map { definition in
            let enabled = definition.enabled(overrides: overrides)
            return LaunchdStartupApp(
                label: definition.label, bundle: ApplicationBundle(executable: definition.program),
                program: definition.program, arguments: definition.arguments,
                plistURL: definition.url, source: definition.source, enabled: enabled,
                canToggle: enabled.value != nil && definition.source == .userAgent && counts[definition.label] == 1
                    && mutationTarget(gui, definition.label) != nil && isInDirectory(definition.url, .userAgent)
            )
        }
        return LaunchdStartupSnapshot(apps: apps.sorted {
            ($0.name, $0.label, $0.plistURL.path) < ($1.name, $1.label, $1.plistURL.path)
        }, errors: errors)
    }

    func services() -> LaunchdServiceSnapshot {
        var errors: [LaunchdError] = []
        let definitions = readConfigurations([.userAgent, .globalAgent, .appleAgent, .globalDaemon, .appleDaemon], errors: &errors)
        var jobs: [LaunchdJob] = []
        for domain in [gui, .system] {
            if Task.isCancelled { break }
            var byLabel = Dictionary(grouping: definitions.filter {
                $0.source.isDaemon == (domain == .system) && ($0.source.isDaemon || $0.supportsAqua != false)
            }, by: \.label)
            let live = Result { () throws(LaunchdError) in try readJobs(domain) }
            let missing: MetricAvailability
            switch live {
            case .success(let rows):
                for (label, row) in rows {
                    let matches = byLabel.removeValue(forKey: label) ?? []
                    jobs.append(job(label, domain: domain, row: row, matches: matches, missing: .notApplicable))
                }
                missing = .notApplicable
            case .failure(let error):
                errors.append(error)
                missing = error.availability
            }
            for (label, matches) in byLabel where matches.contains(where: { $0.source.isDaemon || $0.supportsAqua == true }) {
                jobs.append(job(label, domain: domain, row: nil, matches: matches, missing: missing))
            }
        }
        jobs.sort { $0.domain == $1.domain ? $0.label < $1.label : $0.domain != .system }
        let total = errors.count
        errors.removeAll { if case .restrictedDaemon = $0 { true } else { false } }
        return LaunchdServiceSnapshot(jobs: jobs, errors: errors, restrictedCount: total - errors.count)
    }

    func setEnabled(_ enabled: Bool, for app: LaunchdStartupApp) throws(LaunchdError) {
        guard app.source == .userAgent, let target = mutationTarget(gui, app.label), isInDirectory(app.plistURL, .userAgent)
        else { throw .protectedTarget }
        // An override is by label, not by plist. Do not alter a colliding administrator/OS job.
        var errors: [LaunchdError] = []
        let definitions = readConfigurations([.userAgent, .globalAgent, .appleAgent], errors: &errors)
        if let error = errors.first { throw error }
        let matches = definitions.filter { $0.label == app.label }
        guard matches.count == 1, let definition = matches.first, definition.url.path == app.plistURL.path,
              definition.supportsAqua == true else { throw .changedConfiguration }
        if try readJobs(gui)[app.label] != nil {
            _ = try verifyLoaded(target, expectedURL: app.plistURL, source: app.source)
        }
        _ = try LaunchdCommand.run(target.enabledArguments(enabled))
    }

    /// Stop sends SIGTERM through launchd; an on-demand or KeepAlive job can relaunch.
    func perform(_ action: LaunchdServiceAction, on job: LaunchdJob) throws(LaunchdError) {
        guard let target = mutationTarget(job.domain, job.label), let url = job.plistURL,
              let source = job.source, source.permitsServiceControl, isInDirectory(url, source)
        else { throw .protectedTarget }
        let detail = try verifyLoaded(target, expectedURL: url, source: source)
        if action == .stop, detail.pid == nil { throw .serviceNotRunning }
        _ = try LaunchdCommand.run(target.arguments(action))
    }

    private func readJobs(_ domain: LaunchdDomain) throws(LaunchdError) -> [String: LaunchdParser.Row] {
        try LaunchdParser.jobs(LaunchdCommand.run(["print", domain.specifier]), domain: domain)
    }

    private func mutationTarget(_ domain: LaunchdDomain, _ label: String) -> LaunchdMutationTarget? {
        controlUID.flatMap { LaunchdMutationTarget(domain: domain, label: label, currentUID: $0) }
    }

    private func verifyLoaded(
        _ target: LaunchdMutationTarget, expectedURL: URL, source: LaunchdSource
    ) throws(LaunchdError) -> LaunchdParser.Detail {
        let detail = try LaunchdParser.service(LaunchdCommand.run(["print", target.specifier]), target: target.specifier)
        guard detail.type == "LaunchAgent", let origin = detail.origin,
              origin.path == expectedURL.path, isInDirectory(origin, source)
        else { throw .changedConfiguration }
        guard let definition = try LaunchdConfiguration.read(url: origin, source: source),
              definition.label == target.label, definition.supportsAqua == true else { throw .changedConfiguration }
        return detail
    }

    private func job(
        _ label: String, domain: LaunchdDomain, row: LaunchdParser.Row?, matches: [LaunchdConfiguration],
        missing: MetricAvailability
    ) -> LaunchdJob {
        let definition = matches.count == 1 ? matches.first : nil
        let canControl = row != nil && mutationTarget(domain, label) != nil && definition.map {
            $0.source.permitsServiceControl && $0.supportsAqua == true && isInDirectory($0.url, $0.source)
        } == true
        return LaunchdJob(
            label: label, domain: domain, pid: row?.pid.map(Metric.available) ?? .unavailable(missing),
            lastExit: row?.exit.map(Metric.available) ?? .unavailable(missing),
            state: row?.state ?? (missing == .notApplicable ? .notLoaded : .unknown),
            source: definition?.source, program: definition?.program, plistURL: definition?.url, canStart: canControl
        )
    }

    private func directory(_ source: LaunchdSource) -> URL {
        switch source {
        case .userAgent: home.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
        case .globalAgent: URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true)
        case .appleAgent: URL(fileURLWithPath: "/System/Library/LaunchAgents", isDirectory: true)
        case .globalDaemon: URL(fileURLWithPath: "/Library/LaunchDaemons", isDirectory: true)
        case .appleDaemon: URL(fileURLWithPath: "/System/Library/LaunchDaemons", isDirectory: true)
        }
    }

    private func isInDirectory(_ url: URL, _ source: LaunchdSource) -> Bool {
        LaunchdMutationTarget.containsConfiguration(url, in: directory(source))
    }

    private func readConfigurations(_ sources: [LaunchdSource], errors: inout [LaunchdError]) -> [LaunchdConfiguration] {
        var definitions: [LaunchdConfiguration] = []
        for source in sources {
            let directory = directory(source)
            do {
                let entries = try FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
                )
                for url in entries where url.pathExtension == "plist" {
                    // Never return partial definitions to the duplicate-label check in setEnabled.
                    if Task.isCancelled { return [] }
                    do {
                        if let definition = try LaunchdConfiguration.read(url: url, source: source) {
                            definitions.append(definition)
                        }
                    } catch { errors.append(error) }
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                // A user need not have any LaunchAgents at all.
            } catch {
                errors.append(.invalidConfiguration(directory, error.localizedDescription))
            }
        }
        return definitions
    }
}

struct LaunchdMutationTarget: Sendable {
    let label: String
    let specifier: String

    init?(domain: LaunchdDomain, label: String, currentUID: uid_t) {
        guard currentUID != 0, domain == .gui(currentUID), !label.isEmpty,
              label.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                  || $0 == 45 || $0 == 46 || $0 == 95 }) else { return nil }
        let name = label.lowercased()
        guard !["com.apple", "application.com.apple"].contains(where: { name == $0 || name.hasPrefix($0 + ".") })
        else { return nil }
        self.label = label
        specifier = "\(domain.specifier)/\(label)"
    }

    static func containsConfiguration(_ url: URL, in directory: URL) -> Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.pathExtension == "plist" else { return false }
        let path = url.standardizedFileURL
        return url.path == path.path && path.deletingLastPathComponent().path == directory.path
            && path.resolvingSymlinksInPath().path == path.path
    }

    func enabledArguments(_ enabled: Bool) -> [String] { [enabled ? "enable" : "disable", specifier] }

    func arguments(_ action: LaunchdServiceAction) -> [String] {
        switch action {
        case .start: ["kickstart", specifier]
        case .stop: ["kill", "SIGTERM", specifier]
        case .restart: ["kickstart", "-k", specifier]
        }
    }
}

struct LaunchdConfiguration: Sendable {
    let label: String
    let program: String?
    let arguments: [String]
    let disabled: Bool?
    let supportsAqua: Bool?
    let url: URL
    let source: LaunchdSource

    func enabled(overrides: Result<[String: Bool], LaunchdError>) -> Metric<Bool> {
        guard supportsAqua == true else { return .unavailable(supportsAqua == false ? .notApplicable : .unsupported) }
        switch overrides {
        case .success(let values):
            if let value = values[label] { return .available(value) }
            if let disabled { return .available(!disabled) }
            return .unavailable(.unsupported)
        case .failure(let error): return .unavailable(error.availability)
        }
    }

    static func read(url: URL, source: LaunchdSource) throws(LaunchdError) -> Self? {
        let data: Data
        do {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
            let values = try url.resourceValues(forKeys: keys)
            var file = url
            var regular = values.isRegularFile == true
            // The OS supplies read-only aliases into app bundles on the system volume.
            if source.isApple, values.isSymbolicLink == true {
                file = url.resolvingSymlinksInPath()
                regular = try file.path.hasPrefix("/System/") && file.resourceValues(forKeys: keys).isRegularFile == true
            }
            guard regular else { throw LaunchdError.invalidConfiguration(url, "Not a regular plist file.") }
            data = try Data(contentsOf: file)
        } catch let error as LaunchdError {
            throw error
        } catch let error as CocoaError where source.isDaemon && error.code == .fileReadNoPermission {
            throw .restrictedDaemon(url)
        } catch {
            throw .invalidConfiguration(url, error.localizedDescription)
        }
        return try parse(data, url: url, source: source)
    }

    static func parse(_ data: Data, url: URL, source: LaunchdSource) throws(LaunchdError) -> Self? {
        let propertyList: Any
        do { propertyList = try PropertyListSerialization.propertyList(from: data, format: nil) }
        catch { throw .invalidConfiguration(url, error.localizedDescription) }
        guard let dictionary = propertyList as? [String: Any] else { throw .invalidConfiguration(url, "Not a plist dictionary.") }
        // Some installers leave an empty dictionary in place of a removed job.
        guard !dictionary.isEmpty else { return nil }
        // Unlabelled OS templates (e.g. Version4 dictionaries) aren't service definitions.
        if source.isApple, dictionary["Label"] == nil { return nil }
        guard let label = dictionary["Label"] as? String, !label.isEmpty, !label.contains(where: \.isNewline)
        else { throw .invalidConfiguration(url, "Missing or invalid Label.") }
        let arguments = dictionary["ProgramArguments"] as? [String] ?? []
        // The OS also uses conditional dictionaries. Only launchd can evaluate them.
        let disabled: Bool?
        if let value = dictionary["Disabled"] {
            disabled = (value as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil }
        } else { disabled = false }
        let supportsAqua: Bool?
        if let session = dictionary["LimitLoadToSessionType"] {
            let sessions = (session as? [String]) ?? (session as? String).map { [$0] }
            supportsAqua = sessions?.contains("Aqua")
        } else { supportsAqua = true }
        return Self(label: label, program: (dictionary["Program"] as? String) ?? (dictionary["BundleProgram"] as? String)
                    ?? arguments.first, arguments: arguments, disabled: disabled, supportsAqua: supportsAqua,
                    url: url, source: source)
    }
}

private func launchdPublisher(_ label: String) -> String? {
    let components = label.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
    guard components.count >= 2, ["com", "org", "net", "io", "dev", "app"].contains(components[0]),
          !components[1].isEmpty else { return nil }
    return String(components[1])
}

enum LaunchdParser {
    struct Row: Equatable, Sendable {
        let pid: Int32?
        let exit: LaunchdExit?

        var state: LaunchdJobState {
            if pid != nil { return .running }
            guard let exit, exit != .code(0) else { return .stopped }
            return .exited(exit)
        }
    }

    struct Detail: Equatable, Sendable {
        var origin: URL?
        var type: String?
        var pid: Int32?
    }

    // `print` isn't a stable API. Verify the scoped header and the complete service table.
    static func jobs(_ output: String, domain: LaunchdDomain) throws(LaunchdError) -> [String: Row] {
        let error = LaunchdError.unrecognizedOutput("print", domain.specifier)
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.first == "\(domain.specifier) = {", lines.last == "}",
              let start = lines.firstIndex(of: "\tservices = {") else { throw error }
        var rows: [String: Row] = [:]
        for line in lines.dropFirst(start + 1) {
            if line == "\t}" { return rows }
            let fields = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard fields.count == 3, let pid = Int32(fields[0]), pid >= 0 else { throw error }
            let status = fields[1]
            let exit: LaunchdExit?
            if status == "-" { exit = nil }
            else if let value = Int32(status), value != Int32.min { exit = value < 0 ? .signal(-value) : .code(value) }
            else if status.hasPrefix("("), status.hasSuffix(")") { exit = .reported(String(status)) }
            else { throw error }
            let label = fields[2].trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty, rows.updateValue(Row(pid: pid == 0 ? nil : pid, exit: exit), forKey: label) == nil
            else { throw error }
        }
        throw error
    }

    static func enabledOverrides(_ output: String, domain: LaunchdDomain) throws(LaunchdError) -> [String: Bool] {
        let error = LaunchdError.unrecognizedOutput("print-disabled", domain.specifier)
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard lines.count >= 2, lines.first == "disabled services = {", lines.last == "}" else { throw error }
        var overrides: [String: Bool] = [:]
        for line in lines.dropFirst().dropLast() {
            guard let divider = line.range(of: "=>", options: .backwards) else { throw error }
            let key = line[..<divider.lowerBound].trimmingCharacters(in: .whitespaces)
            guard key.count > 2, key.first == "\"", key.last == "\"" else { throw error }
            var value = line[divider.upperBound...].trimmingCharacters(in: .whitespaces)
            if value.last == "," { value.removeLast() }
            let enabled: Bool
            switch value {
            case "enabled", "false": enabled = true
            case "disabled", "true": enabled = false
            default: throw error
            }
            guard overrides.updateValue(enabled, forKey: String(key.dropFirst().dropLast())) == nil else { throw error }
        }
        return overrides
    }

    static func service(_ output: String, target: String) throws(LaunchdError) -> Detail {
        let error = LaunchdError.unrecognizedOutput("print", target)
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.first == "\(target) = {", lines.last == "}" else { throw error }
        var detail = Detail()
        for line in lines where line.hasPrefix("\t") && !line.hasPrefix("\t\t") {
            if line.hasPrefix("\tpath = ") {
                let path = line.dropFirst("\tpath = ".count)
                guard detail.origin == nil, path.hasPrefix("/") else { throw error }
                detail.origin = URL(fileURLWithPath: String(path))
            } else if line.hasPrefix("\ttype = ") {
                guard detail.type == nil else { throw error }
                detail.type = String(line.dropFirst("\ttype = ".count))
            } else if line.hasPrefix("\tpid = ") {
                guard detail.pid == nil, let pid = Int32(line.dropFirst("\tpid = ".count)), pid > 0 else { throw error }
                detail.pid = pid
            }
        }
        return detail
    }
}

private enum LaunchdCommand {
    static func run(_ arguments: [String]) throws(LaunchdError) -> String {
        let command = arguments[0], target = arguments[arguments.count - 1]
        let process = Process()
        let stdout = Pipe(), stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        let deadline = DispatchTime.now() + .seconds(5)
        do { try process.run() }
        catch { throw .commandIO(command, target, error.localizedDescription) }

        // Drain both pipes concurrently: `print system` can exceed a pipe buffer.
        struct Capture { var stdout = Data(); var stderr = Data(); var failure: String? }
        let result = Mutex(Capture())
        let readers = DispatchGroup()
        for (pipe, isError) in [(stdout, false), (stderr, true)] {
            DispatchQueue.global(qos: .utility).async(group: readers) {
                do {
                    let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
                    result.withLock { if isError { $0.stderr = data } else { $0.stdout = data } }
                } catch {
                    result.withLock { $0.failure = error.localizedDescription }
                }
            }
        }
        guard finished.wait(timeout: deadline) == .success, readers.wait(timeout: deadline) == .success else {
            if process.isRunning { process.terminate() }
            throw .timedOut(command, target)
        }
        let captured = result.withLock { $0 }
        if let failure = captured.failure { throw .commandIO(command, target, failure) }
        let output = String(decoding: captured.stdout, as: UTF8.self)
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let error = String(decoding: captured.stderr.isEmpty ? captured.stdout : captured.stderr, as: UTF8.self)
            let status = process.terminationReason == .exit ? process.terminationStatus : -process.terminationStatus
            throw .commandFailed(command, target, status, error.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output
    }
}
