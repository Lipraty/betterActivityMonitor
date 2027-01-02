import AppKit

final class SettingsView: NSScrollView {
    private enum Layout {
        static let inset: CGFloat = 26
        static let leading: CGFloat = 56
        static let nestedLeading: CGFloat = 68
        static let trailing: CGFloat = 16
        static let rowHeight: CGFloat = 68
    }

    private class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private struct Row {
        let view: NSView
        let height: CGFloat
        let searchTerms: [String]
        var disclosure: Disclosure? = nil

        func matches(_ query: String) -> Bool {
            searchTerms.contains { $0.localizedStandardContains(query) }
        }
    }

    private struct Disclosure {
        let button: NSButton
        let rows: [Row]
    }

    private final class Group: FlippedView {
        private let rows: [Row]
        private var dividers: [(y: CGFloat, leading: CGFloat)] = []

        init(_ rows: [Row]) {
            self.rows = rows
            super.init(frame: .zero)
            for row in rows {
                addSubview(row.view)
                if let disclosure = row.disclosure {
                    for child in disclosure.rows { addSubview(child.view) }
                }
            }
        }
        required init?(coder: NSCoder) { nil }

        func arrange(width: CGFloat, query: String, sectionMatches: Bool) -> CGFloat {
            dividers.removeAll(keepingCapacity: true)
            var y: CGFloat = 0
            func place(_ row: Row, visible: Bool, nested: Bool = false) {
                row.view.isHidden = !visible
                guard visible else { return }
                if y > 0 { dividers.append((y, nested ? Layout.nestedLeading : Layout.leading)) }
                row.view.frame = NSRect(x: 0, y: y, width: width, height: row.height)
                y += row.height
            }

            let searching = !query.isEmpty
            for row in rows {
                let matches = !searching || sectionMatches || row.matches(query)
                guard let disclosure = row.disclosure else {
                    place(row, visible: matches)
                    continue
                }

                let button = disclosure.button
                button.isEnabled = !searching
                let expanded: Bool
                if searching {
                    // Search controls which nested rows are shown, not the saved disclosure state.
                    expanded = matches || disclosure.rows.contains { $0.matches(query) }
                    button.state = expanded ? .on : .off
                    button.setAccessibilityExpanded(expanded)
                } else {
                    expanded = button.state == .on
                }
                place(row, visible: matches || expanded)
                for child in disclosure.rows {
                    place(child, visible: expanded && (matches || child.matches(query)), nested: true)
                }
            }
            needsDisplay = true
            return y
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.labelColor.withAlphaComponent(0.04).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
            NSColor.separatorColor.setFill()
            let hairline = 1 / (window?.backingScaleFactor ?? 1)
            for divider in dividers {
                NSRect(x: divider.leading, y: divider.y, width: bounds.width - divider.leading - Layout.trailing,
                       height: hairline).fill()
            }
        }
    }

    private struct Section {
        let heading: NSTextField
        let group: Group
    }

    private let preferences = Preferences.shared
    private let page = FlippedView()
    private let noResults = NSTextField.label(tr("No matching results", "没有匹配的结果"), color: .secondaryLabelColor)
    private weak var otherOptions: NSButton?
    private var sections: [Section] = []
    private var aboutInfo = ""
    private var query = ""
    private var unfilteredPosition: (origin: NSPoint, expanded: Bool)?
    var didChange: ((Preferences.Key?) -> Void)?
    var clearHistory: (() -> Void)?
    var search = "" {
        didSet {
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard query != self.query else { return }
            if self.query.isEmpty {
                unfilteredPosition = (documentVisibleRect.origin, otherOptions?.state == .on)
            }
            self.query = query
            let restoredPosition = query.isEmpty ? unfilteredPosition : nil
            if let restoredPosition {
                setDisclosureExpanded(restoredPosition.expanded)
                unfilteredPosition = nil
            }
            arrange()
            page.scroll(restoredPosition?.origin ?? .zero)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        documentView = page
        buildSections()
        noResults.isHidden = true
        page.addSubview(noResults)
        arrange()
    }
    required init?(coder: NSCoder) { nil }

    override func tile() {
        super.tile()
        if !sections.isEmpty, page.frame.width != contentSize.width { arrange() }
    }

    // Language and pause changes replace the localized controls, not the user's place in Settings.
    func restorePosition(from previous: SettingsView) {
        search = previous.search
        unfilteredPosition = previous.unfilteredPosition
        if query.isEmpty, let previousOptions = previous.otherOptions {
            setDisclosureExpanded(previousOptions.state == .on)
            arrange()
        }
        page.scroll(previous.documentVisibleRect.origin)
    }

    private func setDisclosureExpanded(_ expanded: Bool) {
        guard let otherOptions else { return }
        otherOptions.state = expanded ? .on : .off
        otherOptions.setAccessibilityExpanded(expanded)
    }

    private func buildSections() {
        section(tr("Appearance", "外观"), [
            choice(.appearance, tr("App theme", "应用主题"),
                   tr("Match macOS or choose a light or dark appearance.", "跟随 macOS 切换，或固定使用浅色或深色外观"), symbol: "paintpalette",
                   items: [tr("System", "跟随系统"), tr("Light", "浅色"), tr("Dark", "深色")]),
        ])

        let optionsTitle = tr("Other options", "其他选项")
        let optionsSummary = tr("Choose how account names and App History are shown.", "设置账户名和应用历史记录的显示方式")
        let options = NSButton(title: "", target: self, action: #selector(toggleDisclosure(_:)))
        options.bezelStyle = .pushDisclosure
        options.setButtonType(.pushOnPushOff)
        options.state = .on
        options.setAccessibilityLabel(optionsTitle)
        options.setAccessibilityHelp(optionsSummary)
        options.setAccessibilityExpanded(true)
        otherOptions = options
        let optionsRow = content(optionsTitle, subtitle: optionsSummary, symbol: "list.bullet", accessory: options)
        optionsRow.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(discloseFromRow(_:))))
        section(tr("General", "常规"), [
            choice(.firstPage, tr("Default start page", "默认起始页"),
                   tr("Choose which page opens at launch.", "选择启动时显示的页面"),
                   symbol: "macwindow", items: Page.allCases.map(\.title)),
            choice(.speed, tr("Real-time update speed", "实时更新速度"),
                   tr("In Low Power Mode, updates are at least 4 seconds apart.", "低电量模式下，自动更新间隔至少为 4 秒"),
                   symbol: "speedometer", items: Speed.allCases.map(\.title)),
            toggle(.onTop, tr("Always on top", "置于顶层"),
                   tr("Keep the main window above other windows.", "让主窗口始终位于其他窗口上方"),
                   symbol: "macwindow.on.rectangle"),
            Row(view: optionsRow, height: Layout.rowHeight, searchTerms: [optionsTitle, optionsSummary],
                disclosure: Disclosure(button: options, rows: [
                    toggle(.fullNames, tr("Show full account name", "显示完整账户名"),
                           tr("Display full names on the Users and Details pages.", "在用户和详细信息页面显示完整姓名"),
                           nested: true),
                    toggle(.historyAll, tr("Show history for all processes", "显示所有进程的历史记录"),
                           tr("Include background and command-line processes in App History.", "在应用历史记录中包含后台进程和命令行工具"),
                           nested: true),
                ])),
        ])

        section(tr("Display & platform", "显示与平台"), [
            choice(.language, tr("Language", "语言"),
                   tr("Change the display language immediately.", "立即切换界面显示语言"), symbol: "globe",
                   items: [tr("System", "跟随系统"), "English", "简体中文"]),
            choice(.compact, tr("Row density", "行密度"),
                   tr("Adjust the height of table rows.", "调整数据表格的行高"), symbol: "list.bullet.rectangle",
                   items: [tr("Default", "默认"), tr("Compact", "紧凑")]),
            choice(.heatmap, tr("Resource heatmap", "资源热力图"),
                   tr("Highlight resource usage in Processes, Users, and App History.", "在进程、用户和应用历史记录中突出显示资源用量"),
                   symbol: "square.grid.3x3", items: [tr("System accent", "系统强调色"), tr("Amber", "琥珀色"), tr("Off", "关闭")]),
            toggle(.grouped, tr("Group by type and application", "按类型和应用分组"),
                   tr("Organize the Processes page into groups.", "在进程页面中对进程分组"), symbol: "square.stack.3d.up"),
            toggle(.memoryPercent, tr("Show memory as a percentage", "以百分比显示内存"),
                   tr("Show each process’s share of physical memory.", "显示每个进程占物理内存的百分比"), symbol: "memorychip"),
            toggle(.cpuPerCore, tr("Show process CPU per core", "按单核比例显示进程 CPU"),
                   tr("Use macOS Activity Monitor scale (100% = one full core) instead of total capacity.",
                      "按 macOS 活动监视器口径显示（100% 表示跑满单个核心），而非折算为整机占比"), symbol: "cpu"),
        ])

        section(tr("Diagnostics & data", "诊断与数据"), [
            action(tr("Local usage history", "本地用量历史记录"),
                   tr("Manage App History data stored on this Mac.", "管理此 Mac 上储存的应用历史记录"),
                   symbol: "clock.arrow.circlepath", button: tr("Clear History…", "清除历史记录…"), selector: #selector(clear)),
            toggle(.background, tr("Record when hidden", "窗口不可见时继续记录"),
                   tr("Keep recording usage every 5 seconds while the window is hidden.", "窗口不可见时每 5 秒记录一次用量"),
                   symbol: "chart.line.uptrend.xyaxis"),
        ])

        section(tr("Reset settings", "重置设置"), [
            action(tr("Restore defaults", "恢复默认设置"),
                   tr("Reset your preferences to their default values.", "将偏好设置恢复为默认值"), symbol: "arrow.counterclockwise",
                   button: tr("Reset to Default", "重置为默认值"), selector: #selector(reset)),
        ])

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let title = version.map { "Better Activity Monitor \($0)" } ?? "Better Activity Monitor"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let platform = "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let summary = tr("Native system monitor for macOS", "原生 macOS 系统监视器")
        aboutInfo = [title, summary, platform].joined(separator: "\n")
        section(tr("About", "关于"), [
            action(title, "\(summary) · \(platform)", symbol: "info.circle",
                   button: version == nil ? tr("Copy App Info", "复制应用信息") : tr("Copy Version Info", "复制版本信息"),
                   selector: #selector(copyAbout)),
        ])
    }

    private func section(_ name: String, _ rows: [Row]) {
        let heading = NSTextField.label(name, size: 14, weight: .semibold)
        let group = Group(rows)
        page.addSubview(heading)
        page.addSubview(group)
        sections.append(Section(heading: heading, group: group))
    }

    private func arrange() {
        let documentWidth = contentSize.width
        guard documentWidth > 0 else { return }
        let width = documentWidth - Layout.inset * 2
        var y: CGFloat = 12
        var hasResults = false
        for section in sections {
            let sectionMatches = !query.isEmpty && section.heading.stringValue.localizedStandardContains(query)
            let height = section.group.arrange(width: width, query: query, sectionMatches: sectionMatches)
            section.heading.isHidden = height == 0
            section.group.isHidden = height == 0
            guard height > 0 else { continue }
            hasResults = true
            section.heading.frame = NSRect(x: Layout.inset, y: y, width: width, height: 20)
            y += 30
            section.group.frame = NSRect(x: Layout.inset, y: y, width: width, height: height)
            y += height + 22
        }
        noResults.isHidden = query.isEmpty || hasResults
        if !noResults.isHidden {
            noResults.frame = NSRect(x: Layout.inset, y: y, width: width, height: 20)
            y += 20
        }
        page.setFrameSize(NSSize(width: documentWidth, height: y + 10))
    }

    private func choice(_ key: Preferences.Key, _ title: String, _ subtitle: String, symbol: String, items: [String]) -> Row {
        let menu = NSPopUpButton()
        menu.addItems(withTitles: items)
        menu.selectItem(at: preferences[key])
        menu.widthAnchor.constraint(equalToConstant: 150).isActive = true
        bind(menu, key: key, title: title, subtitle: subtitle)
        return Row(view: content(title, subtitle: subtitle, symbol: symbol, accessory: menu),
                   height: Layout.rowHeight, searchTerms: [title, subtitle] + items)
    }

    private func toggle(_ key: Preferences.Key, _ title: String, _ subtitle: String, symbol: String? = nil,
                        nested: Bool = false) -> Row {
        let control = NSSwitch()
        control.controlSize = .small
        control.state = preferences[key] == 1 ? .on : .off
        bind(control, key: key, title: title, subtitle: subtitle)
        let row = content(title, subtitle: nested ? nil : subtitle, symbol: symbol, accessory: control)
        if nested { row.toolTip = subtitle }
        return Row(view: row, height: nested ? 46 : Layout.rowHeight, searchTerms: [title, subtitle])
    }

    private func action(_ title: String, _ subtitle: String, symbol: String, button: String, selector: Selector) -> Row {
        let control = NSButton(title: button, target: self, action: selector)
        control.setAccessibilityHelp(subtitle)
        return Row(view: content(title, subtitle: subtitle, symbol: symbol, accessory: control),
                   height: Layout.rowHeight, searchTerms: [title, subtitle, button])
    }

    private func content(_ title: String, subtitle: String?, symbol: String?, accessory: NSView) -> NSView {
        let row = NSView()
        let label = NSTextField.label(title, size: 14)
        let text = NSStackView(views: [label])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        if let subtitle {
            let caption = NSTextField.label(subtitle, size: 12, color: .secondaryLabelColor)
            caption.toolTip = subtitle
            text.addArrangedSubview(caption)
        }
        if let symbol {
            let image = NSImageView()
            image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            image.symbolConfiguration = .init(pointSize: 17, weight: .regular)
            image.contentTintColor = .secondaryLabelColor
            image.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(image)
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 20),
                image.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 20),
            ])
        }
        for view in [text, accessory] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: symbol == nil ? Layout.nestedLeading : Layout.leading),
            text.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -18),
            accessory.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -Layout.trailing),
            accessory.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        return row
    }

    private func bind(_ control: NSControl, key: Preferences.Key, title: String, subtitle: String) {
        control.identifier = .init(key.rawValue)
        control.target = self
        control.action = #selector(update(_:))
        control.setAccessibilityLabel(title)
        control.setAccessibilityHelp(subtitle)
    }

    @objc private func discloseFromRow(_ recognizer: NSClickGestureRecognizer) {
        guard let otherOptions, otherOptions.isEnabled,
              !otherOptions.bounds.contains(recognizer.location(in: otherOptions)) else { return }
        otherOptions.performClick(nil)
    }

    @objc private func toggleDisclosure(_ sender: NSButton) {
        sender.setAccessibilityExpanded(sender.state == .on)
        arrange()
    }

    @objc private func update(_ sender: NSControl) {
        guard let id = sender.identifier, let key = Preferences.Key(rawValue: id.rawValue) else { return }
        if let menu = sender as? NSPopUpButton { preferences[key] = menu.indexOfSelectedItem }
        if let toggle = sender as? NSSwitch { preferences[key] = toggle.state == .on ? 1 : 0 }
        didChange?(key)
    }

    @objc private func reset() {
        preferences.reset()
        didChange?(nil)
    }

    @objc private func clear() { clearHistory?() }

    @objc private func copyAbout() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(aboutInfo, forType: .string)
    }
}
