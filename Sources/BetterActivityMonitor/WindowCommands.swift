import AppKit

private extension NSToolbarItem.Identifier {
    static let navigation = Self("Navigation")
    static let divider = Self("NavigationDivider")
    static let pause = Self("Pause")
    static let refresh = Self("Refresh")
    static let heading = Self("Heading")
    static let newTask = Self("NewTask")
    static let info = Self("Info")
    static let commands = Self("PageCommands")
    static let more = Self("More")
}

final class CommandItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, key: String = "", enabled: Bool = true, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: key)
        target = self
        isEnabled = enabled
    }
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Commands require a handler") }
    @objc private func invoke() { handler() }
}

extension MonitorWindow: NSToolbarDelegate, NSSearchFieldDelegate {
    func configureMenus() {
        let main = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        let app = menu("Better Activity Monitor")
        app.addItem(withTitle: tr("About Better Activity Monitor", "关于 Better Activity Monitor"),
                    action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(CommandItem(tr("Settings…", "设置…"), key: ",") { [weak self] in self?.navigate(to: .settings) })
        app.addItem(.separator())
        app.addItem(withTitle: tr("Hide Better Activity Monitor", "隐藏 Better Activity Monitor"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: tr("Quit Better Activity Monitor", "退出 Better Activity Monitor"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = menu(tr("File", "文件"))
        file.addItem(CommandItem(tr("Run New Task…", "运行新任务…"), key: "n") { [weak self] in self?.newTask() })
        file.addItem(CommandItem(tr("Get Info", "显示简介"), key: "i") { [weak self] in self?.inspect() })
        file.addItem(.separator())
        file.addItem(withTitle: tr("Close", "关闭"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu(tr("Edit", "编辑"))
        edit.addItem(withTitle: tr("Cut", "剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: tr("Copy", "复制"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: tr("Paste", "粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: tr("Select All", "全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(CommandItem(tr("Find", "查找"), key: "f") { [weak self] in self?.searchItem.beginSearchInteraction() })
        let view = menu(tr("View", "显示"))
        let sidebar = CommandItem(tr("Toggle Sidebar", "切换侧边栏"), key: "s") { [weak self] in self?.toggleNavigation() }
        sidebar.keyEquivalentModifierMask = [.control, .command]
        view.addItem(sidebar)
        view.addItem(CommandItem(tr("Refresh Now", "立即刷新"), key: "r") { [weak self] in self?.refresh() })
        view.addItem(CommandItem(tr("Pause or Resume", "暂停或继续"), key: "p") { [weak self] in self?.togglePause() })
        view.addItem(.separator())
        for page in Page.allCases {
            view.addItem(CommandItem(page.title, key: String(page.rawValue + 1)) { [weak self] in self?.navigate(to: page) })
        }
        let windows = menu(tr("Window", "窗口"))
        windows.addItem(withTitle: tr("Minimize", "最小化"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: tr("Zoom", "缩放"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }

    func configureToolbar() {
        let placeholder = switch page {
        case .processes, .users, .details: tr("Search by name, user, or PID", "搜索名称、用户或 PID")
        case .services: tr("Search by label, domain, or PID", "搜索服务标签、域或 PID")
        case .startup: tr("Search by name or label", "搜索名称或启动代理标签")
        case .history: tr("Search by name or path", "搜索名称或路径")
        case .performance: tr("Search resources and devices", "搜索资源和设备")
        case .settings: tr("Search settings", "搜索设置")
        }
        if searchItem.searchField.placeholderString != placeholder { searchItem.searchField.placeholderString = placeholder }
        if let toolbar = window?.toolbar {
            let ids = toolbarDefaultItemIdentifiers(toolbar)
            if toolbar.itemIdentifiers != ids { toolbar.itemIdentifiers = ids }
        } else {
            searchItem.searchField.delegate = self
            // AppKit grows the field when space permits, but enforces this width on focus.
            // A larger minimum pushes the tracking separator and title over the sidebar.
            searchItem.preferredWidthForSearchField = 168
            searchItem.visibilityPriority = .high
            moreMenu.autoenablesItems = false
            moreMenu.delegate = self
            let toolbar = NSToolbar(identifier: "MonitorToolbar")
            toolbar.displayMode = .iconOnly
            toolbar.centeredItemIdentifiers = [searchItem.itemIdentifier]
            toolbar.delegate = self
            window?.toolbar = toolbar
        }
        updatePageCommands()
    }

    private func updatePageCommands() {
        guard let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == .commands }) else { return }
        if let info = window?.toolbar?.items.first(where: { $0.itemIdentifier == .info }) {
            let visible = page == .processes || page == .details || page == .startup
            if info.isHidden == visible { info.isHidden = !visible }
        }
        let actions: [Selector] = switch page {
        case .processes, .details: [#selector(endProcess)]
        case .startup: [#selector(enableAgent), #selector(disableAgent)]
        case .users: [#selector(manageUsers)]
        case .services: [#selector(startJob), #selector(stopJob), #selector(restartJob)]
        default: []
        }
        for button in pageButtons.values {
            guard let action = button.action else { continue }
            let hidden = !actions.contains(action)
            if button.isHidden != hidden { button.isHidden = hidden }
        }
        if item.isHidden != actions.isEmpty { item.isHidden = actions.isEmpty }
    }

    // Update one native toolbar group instead of animating each command in and out.
    private func pageCommands() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .commands)
        item.label = tr("Actions", "操作")
        item.autovalidates = false
        let stack = NSStackView()
        stack.spacing = 2
        let menu = NSMenu()
        menu.autoenablesItems = false
        let overflow = NSMenuItem(title: item.label, action: nil, keyEquivalent: "")
        overflow.submenu = menu
        item.menuFormRepresentation = overflow
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let button = NSButton(title: title, target: self, action: action)
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            button.imagePosition = .imageOnly
            button.bezelStyle = .toolbar
            button.setAccessibilityLabel(title)
            button.toolTip = title
            button.isHidden = true
            button.widthAnchor.constraint(equalToConstant: 32).isActive = true
            stack.addArrangedSubview(button)
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.bind(.hidden, to: button, withKeyPath: #keyPath(NSView.isHidden))
            entry.bind(.enabled, to: button, withKeyPath: #keyPath(NSControl.isEnabled))
            pageButtons[action] = button
        }
        add(tr("End Task", "结束任务"), "xmark.octagon", #selector(endProcess))
        add(tr("Enable", "启用"), "checkmark.circle", #selector(enableAgent))
        add(tr("Disable", "禁用"), "nosign", #selector(disableAgent))
        add(tr("Users & Groups", "用户与群组"), "person.2", #selector(manageUsers))
        add(tr("Start", "启动"), "play", #selector(startJob))
        add(tr("Stop", "停止"), "stop", #selector(stopJob))
        add(tr("Restart", "重启"), "arrow.clockwise.circle", #selector(restartJob))
        item.view = stack
        return item
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var ids: [NSToolbarItem.Identifier] = split.splitViewItems[0].isCollapsed
            ? [.navigation] : [.flexibleSpace, .navigation, .divider]
        ids += [.heading, .flexibleSpace, searchItem.itemIdentifier, .flexibleSpace]
        guard page != .settings else { return ids }
        ids += [.newTask, .commands, .info]
        ids += [.more, .space, .pause, .refresh]
        return ids
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == .commands { return pageCommands() }
        if id == .divider {
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split.splitView, dividerIndex: 0)
        }
        if id == searchItem.itemIdentifier { return searchItem }
        if id == .heading {
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = pane.toolbarTitle
            item.isBordered = false
            item.visibilityPriority = .high
            return item
        }
        if id == .more {
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.label = tr("More", "更多")
            item.toolTip = item.label
            item.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: item.label)
            item.showsIndicator = false
            item.visibilityPriority = .high
            item.menu = moreMenu
            return item
        }
        let spec: (title: String, symbol: String, action: Selector)
        switch id {
        case .navigation: spec = (tr("Toggle Sidebar", "切换侧边栏"), "sidebar.left", #selector(toggleNavigation))
        case .newTask: spec = (tr("Run New Task", "运行新任务"), "plus", #selector(newTask))
        case .info: spec = (tr("Get Info", "显示简介"), "info.circle", #selector(inspect))
        case .pause: spec = (tr("Pause", "暂停"), "pause", #selector(togglePause))
        case .refresh: spec = (tr("Refresh", "刷新"), "arrow.clockwise", #selector(refresh))
        default: return nil
        }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = spec.title
        item.toolTip = spec.title
        let icon = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.title)
        if id == .newTask, let icon {
            let button = NSButton(title: spec.title, image: icon, target: self, action: spec.action)
            button.bezelStyle = .toolbar
            button.imagePosition = newTaskImagePosition
            item.view = button
        } else {
            item.image = icon
        }
        item.target = self
        item.action = spec.action
        item.autovalidates = false
        if id == .navigation { item.isBordered = false }
        if id == .navigation || id == .pause || id == .refresh { item.visibilityPriority = .high }
        commandItems[spec.action] = item
        return item
    }

    private var newTaskImagePosition: NSControl.ImagePosition {
        // With no sidebar the traffic lights and sidebar toggle share the detail area.
        let available = pane.view.bounds.width - (split.splitViewItems[0].isCollapsed ? 132 : 0)
        return available < 840 ? .imageOnly : .imageLeading
    }

    @objc func syncNavigation() {
        if let button = commandItems[#selector(newTask)]?.view as? NSButton, button.imagePosition != newTaskImagePosition {
            button.imagePosition = newTaskImagePosition
        }
        let collapsed = split.splitViewItems[0].isCollapsed
        guard sidebar.view.isHidden != collapsed else { return }
        sidebar.view.isHidden = collapsed
        if let toolbar = window?.toolbar {
            toolbar.itemIdentifiers = toolbarDefaultItemIdentifiers(toolbar)
            updatePageCommands()
        }
    }

    @objc func toggleNavigation() {
        let sidebar = split.splitViewItems[0]
        sidebar.animator().isCollapsed = !sidebar.isCollapsed
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field === searchItem.searchField else { return }
        switch page {
        case .performance: pane.performance.search = field.stringValue
        case .settings: pane.settings?.search = field.stringValue
        default: pane.table.search = field.stringValue
        }
    }

    func updateActions() {
        let selected = page.usesActivityTable ? pane.table.selected : nil
        pageButtons[#selector(endProcess)]?.isEnabled = selected?.process?.metadata.canControl == true
        commandItems[#selector(inspect)]?.isEnabled = selected != nil
        if let item = commandItems[#selector(togglePause)] {
            let paused = preferences.speed == .paused
            let title = paused ? tr("Resume", "继续") : tr("Pause", "暂停")
            if item.label != title {
                item.label = title
                item.toolTip = title
                item.image = NSImage(systemSymbolName: paused ? "play" : "pause", accessibilityDescription: title)
            }
        }
        if page == .startup {
            var enabled: Bool?
            if case .startup(let app) = selected, app.canToggle { enabled = app.enabled.value }
            pageButtons[#selector(enableAgent)]?.isEnabled = enabled == false
            pageButtons[#selector(disableAgent)]?.isEnabled = enabled == true
        } else if page == .services {
            var service: LaunchdJob?
            if case .service(let job) = selected { service = job }
            pageButtons[#selector(startJob)]?.isEnabled = service?.canStart == true && service?.canStop == false
            pageButtons[#selector(stopJob)]?.isEnabled = service?.canStop == true
            pageButtons[#selector(restartJob)]?.isEnabled = service?.canRestart == true
        } else if page == .history {
            pane.clear.isEnabled = latest?.since != nil
        }
        if page.usesActivityTable {
            let table = pane.table
            if !table.search.isEmpty {
                pane.matchCount.show("\(table.matchedCount) / \(table.totalCount)")
            } else if page == .services {
                var hint = tr("System and Apple jobs are read-only.", "系统和 Apple 作业为只读。")
                if restrictedDaemons > 0 {
                    hint += tr(" macOS restricted access to \(restrictedDaemons) daemon configurations.",
                               " macOS 限制了对 \(restrictedDaemons) 个守护进程配置的访问。")
                }
                pane.matchCount.show("\(table.totalCount) · launchd", hint: hint)
            } else if page == .processes || page == .details {
                pane.matchCount.show(String(table.totalCount), hint: tr("Total processes", "进程总数"))
            } else { pane.matchCount.show("") }
        }
    }

    @objc private func enableAgent() {
        if case .startup(let app) = pane.table.selected, app.enabled.value == false { toggleStartup(app) }
    }

    @objc private func disableAgent() {
        if case .startup(let app) = pane.table.selected, app.enabled.value == true { toggleStartup(app) }
    }

    @objc private func manageUsers() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Users-Groups-Settings.extension") { NSWorkspace.shared.open(url) }
    }

    @objc private func startJob() { if case .service(let job) = pane.table.selected { changeJob(job, action: .start) } }
    @objc private func stopJob() { if case .service(let job) = pane.table.selected { changeJob(job, action: .stop) } }
    @objc private func restartJob() { if case .service(let job) = pane.table.selected { changeJob(job, action: .restart) } }

    func menuNeedsUpdate(_ options: NSMenu) {
        guard options === moreMenu else { return }
        options.removeAllItems()
        func toggle(_ key: Preferences.Key, _ label: String, reconfigure: Bool = false) {
            let checked = preferences[key] == 1
            let item = CommandItem(label) { [weak self] in
                guard let self else { return }
                preferences[key] = checked ? 0 : 1
                if reconfigure { pane.table.configure(page); pane.table.search = searchItem.searchField.stringValue }
                display()
            }
            item.state = checked ? .on : .off
            options.addItem(item)
        }
        if page == .processes { toggle(.grouped, tr("Group by Type", "按类型分组")) }
        if page == .processes || page == .users {
            options.addItem(CommandItem(tr("Expand All", "全部展开")) { [weak self] in self?.pane.table.expandAll(true) })
            options.addItem(CommandItem(tr("Collapse All", "全部折叠")) { [weak self] in self?.pane.table.expandAll(false) })
            options.addItem(.separator())
            toggle(.memoryPercent, tr("Memory as Percentage", "以百分比显示内存"))
            toggle(.diskPercent, tr("Share of Measured Process I/O", "占已测进程磁盘读写量的百分比"))
        }
        if page == .processes {
            toggle(.powerColumn, tr("Show Power", "显示功耗"), reconfigure: true)
            toggle(.gpuColumn, tr("Show GPU", "显示 GPU"), reconfigure: true)
        }
        if page == .performance {
            if pane.performance.selection == .cpu {
                toggle(.logicalCores, tr("Logical Processors", "逻辑核心"))
                toggle(.showKernel, tr("Show Kernel Time", "显示内核时间"))
            }
            toggle(.hideGraphs, tr("Hide Mini Charts", "隐藏迷你图表"))
        }
        if page == .history { toggle(.historyAll, tr("Show All Processes", "显示所有进程")) }
        if let selected = pane.table.selected, page.usesActivityTable {
            if options.numberOfItems > 0 { options.addItem(.separator()) }
            let context = menu(for: selected)
            for item in context.items { context.removeItem(item); options.addItem(item) }
        }
        if options.numberOfItems > 0 { options.addItem(.separator()) }
        options.addItem(CommandItem(tr("Settings…", "设置…")) { [weak self] in self?.navigate(to: .settings) })
    }

    @objc func inspect() {
        if page.usesActivityTable, let row = pane.table.selected { showInfo(row) }
    }

    @objc func endProcess() {
        if let process = pane.table.selected?.process { control(.terminate, process) }
    }

    @objc func newTask() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = tr("Run New Task", "运行新任务")
        panel.prompt = tr("Open", "打开")
        panel.directoryURL = URL.applicationDirectory
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            NSWorkspace.shared.open(url, configuration: .init()) { _, error in
                if let error { Task { @MainActor in NSAlert(error: error).runModal() } }
            }
        }
    }
}
