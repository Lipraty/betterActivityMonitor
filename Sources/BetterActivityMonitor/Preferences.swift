import AppKit

@MainActor func tr(_ english: String, _ chinese: String) -> String {
    Preferences.shared.chinese ? chinese : english
}

extension Page {
    @MainActor var title: String {
        switch self {
        case .processes: tr("Processes", "进程")
        case .performance: tr("Performance", "性能")
        case .history: tr("App History", "应用历史记录")
        case .startup: tr("Startup Apps", "启动应用")
        case .users: tr("Users", "用户")
        case .details: tr("Details", "详细信息")
        case .services: tr("Services", "服务")
        case .settings: tr("Settings", "设置")
        }
    }

    var symbol: String {
        switch self {
        case .processes: "square.stack.3d.up"
        case .performance: "waveform.path.ecg"
        case .history: "clock.arrow.circlepath"
        case .startup: "power"
        case .users: "person.2"
        case .details: "list.bullet.rectangle"
        case .services: "gearshape.2"
        case .settings: "gearshape"
        }
    }
}

enum Speed: Int, CaseIterable {
    case normal, high, low, paused
    var interval: Double? {
        switch self {
        case .normal: 1
        case .high: 0.5
        case .low: 4
        case .paused: nil
        }
    }
    func samplingInterval(visible: Bool, background: Bool, lowPower: Bool) -> Double? {
        guard let interval, visible || background else { return nil }
        if !visible { return max(5, interval) }
        return lowPower ? max(4, interval) : interval
    }

    @MainActor var title: String {
        switch self {
        case .normal: tr("Normal · 1 second", "常规 · 1 秒")
        case .high: tr("Fast · 0.5 seconds", "快速 · 0.5 秒")
        case .low: tr("Slow · 4 seconds", "慢速 · 4 秒")
        case .paused: tr("Paused", "已暂停")
        }
    }
}

@MainActor final class Preferences {
    static let shared = Preferences()
    enum Key: String, CaseIterable {
        case appearance, language, firstPage, speed, compact, heatmap, onTop, grouped, memoryPercent
        case cpuPerCore, fullNames, historyAll, logicalCores, showKernel, hideGraphs
        case powerColumn, diskPercent, gpuColumn, networkColumn, background
    }
    private let defaults = UserDefaults.standard
    private var values: [Key: Int] = [:]
    private let systemChinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    private(set) var chinese = false

    private init() {
        let bundle = Bundle.main
        if let domain = bundle.bundleIdentifier, domain == "app.betteractivitymonitor",
           bundle.bundleURL.pathExtension == "app" {
            Self.migratePreviewDefaults(in: defaults, from: "io.github.karanocave.betteractivitymonitor", to: domain)
        }
        defaults.register(defaults: [Key.grouped.rawValue: 1, Key.showKernel.rawValue: 1, Key.powerColumn.rawValue: 1])
        loadValues()
    }

    static func migratePreviewDefaults(in defaults: UserDefaults, from source: String, to destination: String) {
        // Use persisted values only; registered and global defaults are not saved preferences.
        var current = defaults.persistentDomain(forName: destination) ?? [:]
        let marker = "didMigratePreviewPreferences"
        guard current[marker] as? Bool != true else { return }
        if let previous = defaults.persistentDomain(forName: source) {
            let keys = Key.allCases.map(\.rawValue) + ["NSWindow Frame BetterActivityMonitor.Main"]
            for key in keys where current[key] == nil { current[key] = previous[key] }
        }
        // Reset removes only Key entries, so it cannot trigger another import.
        current[marker] = true
        defaults.setPersistentDomain(current, forName: destination)
    }

    private func loadValues() {
        for key in Key.allCases { values[key] = defaults.integer(forKey: key.rawValue) }
        updateLanguage()
    }

    private func updateLanguage() {
        chinese = self[.language] == 2 || (self[.language] == 0 && systemChinese)
    }

    subscript(key: Key) -> Int {
        get { values[key] ?? 0 }
        set {
            values[key] = newValue
            defaults.set(newValue, forKey: key.rawValue)
            if key == .language { updateLanguage() }
        }
    }

    var speed: Speed {
        get { Speed(rawValue: self[.speed]) ?? .normal }
        set { self[.speed] = newValue.rawValue }
    }

    func reset() {
        for key in Key.allCases { defaults.removeObject(forKey: key.rawValue) }
        loadValues()
    }

    func apply(to window: NSWindow) {
        window.level = self[.onTop] == 1 ? .floating : .normal
        NSApp.appearance = switch self[.appearance] {
        case 1: NSAppearance(named: .aqua)
        case 2: NSAppearance(named: .darkAqua)
        default: nil
        }
    }
}

extension MetricAvailability {
    @MainActor var explanation: String? {
        switch self {
        case .available: nil
        case .unsupported: tr("macOS does not expose this measurement here.", "macOS 在此处不提供这项指标。")
        case .permissionDenied: tr("macOS restricts access to this data for the current user.", "当前用户没有读取该数据的权限。")
        case .temporarilyUnavailable: tr("Waiting for a valid sampling interval.", "等待下一个有效采样周期。")
        case .notApplicable: tr("Not applicable to this item.", "此项不适用。")
        case .collectionFailed: tr("The system could not supply this measurement.", "系统未能返回此指标。")
        }
    }
}

enum Format {
    static func percent(_ value: Double) -> String { String(format: "%.1f%%", value) }
    static func decimal(_ value: Double) -> String { String(format: "%.1f", value) }
    static func temperature(_ celsius: Double) -> String { String(format: "%.1f °C", celsius) }
    static func bytes(_ value: UInt64) -> String { size(Double(value)) }
    static func rate(_ value: Double) -> String { size(value) + "/s" }

    @MainActor static func processCPU(_ normalized: Double, cores: Int) -> String {
        percent(Preferences.shared[.cpuPerCore] == 1 ? normalized * Double(max(1, cores)) : normalized)
    }

    static func size(_ bytes: Double) -> String {
        let value = max(0, bytes)
        switch value {
        case ..<1024: return "\(Int(value)) B"
        case ..<1_048_576: return decimal(value / 1024) + " KiB"
        case ..<1_073_741_824: return decimal(value / 1_048_576) + " MiB"
        case ..<1_099_511_627_776: return decimal(value / 1_073_741_824) + " GiB"
        default: return decimal(value / 1_099_511_627_776) + " TiB"
        }
    }

    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
}

extension NSTextField {
    static func label(_ text: String = "", size: CGFloat = 13, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor, numeric: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = numeric ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func show(_ text: String, hint: String? = nil) {
        if stringValue != text { stringValue = text }
        if toolTip != hint { toolTip = hint }
    }

    func show<T>(_ metric: Metric<T>, _ format: (T) -> String) {
        show(metric.value.map(format) ?? "—", hint: metric.availability.explanation)
    }
}

extension NSView {
    func fill(_ parent: NSView, insets: NSEdgeInsets = .init()) {
        translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(self)
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -insets.right),
            topAnchor.constraint(equalTo: parent.topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -insets.bottom),
        ])
    }
}
