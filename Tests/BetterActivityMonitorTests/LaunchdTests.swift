import Foundation
import Testing
@testable import BetterActivityMonitor

@Test func emptyLaunchdPlaceholdersAreNotJobs() throws {
    let url = URL(fileURLWithPath: "/example/placeholder.plist")
    for format in [PropertyListSerialization.PropertyListFormat.xml, .binary] {
        let data = try PropertyListSerialization.data(fromPropertyList: [String: String](), format: format, options: 0)
        for source in [LaunchdSource.userAgent, .globalAgent, .globalDaemon] {
            #expect(try LaunchdConfiguration.parse(data, url: url, source: source) == nil)
        }
    }
    for invalid in [["Program": "/bin/example"], ["Label": ""], ["Label": "bad\nlabel"]] {
        let data = try PropertyListSerialization.data(fromPropertyList: invalid, format: .xml, options: 0)
        #expect(throws: LaunchdError.self) {
            try LaunchdConfiguration.parse(data, url: url, source: .userAgent)
        }
    }
}

@Test func launchdScopedTableKeepsPIDAndNativeExitStates() throws {
    // The table contains PID, last exit, and label; endpoints below it are not jobs.
    let snapshot = """
    gui/501 = {
    \tservices = {
    \t\t123 0 org.example.running
    \t\t0 - org.example.neverRan
    \t\t0 0 org.example.clean
    \t\t0 2 org.example.failed
    \t\t0 -15 org.example.signaled
    \t\t0 (jt) org.example.nativeReason
    \t}
    \tendpoints = {
    \t\torg.example.endpoint = { active = 1 }
    \t}
    }
    """
    let rows = try LaunchdParser.jobs(snapshot, domain: .gui(501))
    #expect(rows.count == 6)
    #expect(rows["org.example.running"]?.pid == 123)
    #expect(rows["org.example.running"]?.state == .running)
    #expect(rows["org.example.neverRan"]?.exit == nil)
    #expect(rows["org.example.neverRan"]?.state == .stopped)
    #expect(rows["org.example.clean"]?.exit == .code(0))
    #expect(rows["org.example.failed"]?.state == .exited(.code(2)))
    #expect(rows["org.example.signaled"]?.state == .exited(.signal(15)))
    #expect(rows["org.example.nativeReason"]?.state == .exited(.reported("(jt)")))
    #expect(try LaunchdParser.jobs("system = {\n\tservices = {\n\t}\n}", domain: .system).isEmpty)
    #expect(throws: LaunchdError.self) { try LaunchdParser.jobs(snapshot, domain: .system) }
    #expect(throws: LaunchdError.self) { try LaunchdParser.jobs("gui/501 = {\n\tservices = {\n}", domain: .gui(501)) }
}

@Test func launchdStartupUsesOverridesNotRunAtLoad() throws {
    let output = """

    \tdisabled services = {
    \t\t"org.example.demand" => disabled
    \t\t"org.example.override" => enabled
    \t\t"org.example.legacy" => true
    \t\t"org.example.legacyEnabled" => false
    \t}
    """
    let overrides = try LaunchdParser.enabledOverrides(output, domain: .gui(501))
    #expect(overrides == ["org.example.demand": false, "org.example.override": true,
                          "org.example.legacy": false, "org.example.legacyEnabled": true])
    #expect(try LaunchdParser.enabledOverrides("\n\tdisabled services = {\n\t}", domain: .gui(501)).isEmpty)
    #expect(throws: LaunchdError.self) { try LaunchdParser.enabledOverrides("", domain: .gui(501)) }

    let url = URL(fileURLWithPath: "/example/LaunchAgents/example.plist")
    let data = try PropertyListSerialization.data(fromPropertyList: [
        "Label": "org.example.demand", "RunAtLoad": false, "Disabled": false,
        "Program": "/path with spaces/executable", "ProgramArguments": ["argv0", "--flag"]
    ], format: .binary, options: 0)
    let demand = try #require(try LaunchdConfiguration.parse(data, url: url, source: .userAgent))
    #expect(demand.program == "/path with spaces/executable")
    #expect(demand.arguments == ["argv0", "--flag"])
    #expect(demand.enabled(overrides: .success([:])) == .available(true))
    #expect(demand.enabled(overrides: .success(overrides)) == .available(false))
    #expect(demand.enabled(overrides: .failure(.timedOut("print-disabled", "gui/501"))) == .unavailable(.temporarilyUnavailable))

    let disabledData = try PropertyListSerialization.data(fromPropertyList: [
        "Label": "org.example.override", "RunAtLoad": true, "Disabled": true,
        "ProgramArguments": ["/path with spaces/executable"]
    ], format: .xml, options: 0)
    let disabled = try #require(try LaunchdConfiguration.parse(disabledData, url: url, source: .globalAgent))
    #expect(disabled.program == "/path with spaces/executable")
    #expect(disabled.enabled(overrides: .success([:])) == .available(false))
    #expect(disabled.enabled(overrides: .success(overrides)) == .available(true))

    let backgroundData = try PropertyListSerialization.data(fromPropertyList: [
        "Label": "org.example.background", "LimitLoadToSessionType": "Background"
    ], format: .xml, options: 0)
    let background = try #require(try LaunchdConfiguration.parse(backgroundData, url: url, source: .userAgent))
    #expect(background.enabled(overrides: .success([:])) == .unavailable(.notApplicable))

    let conditionalData = try PropertyListSerialization.data(fromPropertyList: [
        "Label": "org.example.conditional", "Disabled": ["#IfFeatureFlagEnabled": "Example", "#Then": true]
    ], format: .xml, options: 0)
    let conditional = try #require(try LaunchdConfiguration.parse(conditionalData, url: url, source: .appleAgent))
    #expect(conditional.enabled(overrides: .success([:])) == .unavailable(.unsupported))
    #expect(conditional.enabled(overrides: .success([conditional.label: true])) == .available(true))
}

@Test func launchdMutationsUseOnlyValidatedCurrentGUIServiceTargets() throws {
    let target = try #require(LaunchdMutationTarget(domain: .gui(501), label: "org.example.helper-1", currentUID: 501))
    let name = "gui/501/org.example.helper-1"
    #expect(target.arguments(.start) == ["kickstart", name])
    #expect(target.arguments(.restart) == ["kickstart", "-k", name])
    #expect(target.arguments(.stop) == ["kill", "SIGTERM", name])
    #expect(target.enabledArguments(true) == ["enable", name])
    #expect(target.enabledArguments(false) == ["disable", name])
    #expect(LaunchdMutationTarget(domain: .system, label: "org.example.helper", currentUID: 501) == nil)
    #expect(LaunchdMutationTarget(domain: .gui(502), label: "org.example.helper", currentUID: 501) == nil)
    #expect(LaunchdMutationTarget(domain: .gui(0), label: "org.example.helper", currentUID: 0) == nil)
    for label in ["", "com.apple", "COM.APPLE.example", "application.com.apple.example", "system/org.example",
                  "org.example\n--flag", "org.example\0end", "org.example --flag"] {
        #expect(LaunchdMutationTarget(domain: .gui(501), label: label, currentUID: 501) == nil)
    }
}

@Test func launchdControlReadsOnlyTopLevelLoadedOriginInRequestedDomain() throws {
    let target = "gui/501/org.example.helper"
    let path = "/Library/LaunchAgents/org.example.helper.plist"
    let output = """
    \(target) = {
    \tpath = \(path)
    \ttype = LaunchAgent
    \tpid = 234
    \tproperties = {
    \t\tpath = /System/Library/LaunchAgents/com.apple.example.plist
    \t\tpid = 1
    \t}
    }
    """
    let detail = try LaunchdParser.service(output, target: target)
    #expect(detail.type == "LaunchAgent")
    #expect(detail.pid == 234)
    let origin = try #require(detail.origin)
    #expect(origin.path == path)
    let directory = URL(fileURLWithPath: "/Library/LaunchAgents", isDirectory: true)
    #expect(LaunchdMutationTarget.containsConfiguration(origin, in: directory))
    #expect(!LaunchdMutationTarget.containsConfiguration(URL(fileURLWithPath: path + ".back"), in: directory))
    #expect(!LaunchdMutationTarget.containsConfiguration(URL(fileURLWithPath: "/Library/LaunchDaemons/org.example.helper.plist"), in: directory))
    #expect(throws: LaunchdError.self) { try LaunchdParser.service(output, target: "system/org.example.helper") }
}
