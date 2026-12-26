import Foundation
import Testing
@testable import BetterActivityMonitor

@Test("Preview defaults import once and preserve saved values", arguments: [false, true])
@MainActor func migratePreviewPreferences(preserveFrame: Bool) throws {
    let suite = "BetterActivityMonitor.PreferencesTests.\(UUID().uuidString)"
    let source = suite + ".preview"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
        defaults.removePersistentDomain(forName: source)
        defaults.removePersistentDomain(forName: suite)
    }

    let frameKey = "NSWindow Frame BetterActivityMonitor.Main"
    let previewFrame = "100 200 1180 740 0 0 1920 1080 "
    let currentFrame = "120 240 1180 740 0 0 1920 1080 "
    let legacy: [String: Any] = [
        "grouped": 1, "speed": 2, "showKernel": 0, frameKey: previewFrame,
        "AppleLanguages": ["zh"], "NSWindow Frame OtherWindow": "other",
    ]
    var current: [String: Any] = ["grouped": 0, "unrelatedCurrentValue": "keep"]
    if preserveFrame { current[frameKey] = currentFrame }
    defaults.setPersistentDomain(legacy, forName: source)
    defaults.setPersistentDomain(current, forName: suite)

    Preferences.migratePreviewDefaults(in: defaults, from: source, to: suite)

    let migrated = try #require(defaults.persistentDomain(forName: suite))
    #expect(migrated["grouped"] as? Int == 0)
    #expect(migrated["speed"] as? Int == 2)
    #expect(migrated["showKernel"] as? Int == 0)
    #expect(migrated[frameKey] as? String == (preserveFrame ? currentFrame : previewFrame))
    #expect(migrated["AppleLanguages"] == nil)
    #expect(migrated["NSWindow Frame OtherWindow"] == nil)
    #expect(migrated["unrelatedCurrentValue"] as? String == "keep")

    // Simulate resetting the preferences, then starting the app again.
    for key in Preferences.Key.allCases { defaults.removeObject(forKey: key.rawValue) }
    Preferences.migratePreviewDefaults(in: defaults, from: source, to: suite)

    let afterReset = try #require(defaults.persistentDomain(forName: suite))
    for key in Preferences.Key.allCases { #expect(afterReset[key.rawValue] == nil) }
    let original = try #require(defaults.persistentDomain(forName: source))
    #expect(NSDictionary(dictionary: original) == NSDictionary(dictionary: legacy))
}
