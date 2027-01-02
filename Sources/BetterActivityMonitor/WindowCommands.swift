import AppKit

private extension NSToolbarItem.Identifier {
    static let navigation = Self("Navigation")
    static let divider = Self("NavigationDivider")
    static let pause = Self("Pause")
    static let refresh = Self("Refresh")
    static let heading = Self("Heading")
    static let newTask = Self("NewTask")
    static let endTask = Self("EndTask")
    static let info = Self("Info")
    static let enable = Self("Enable")
    static let disable = Self("Disable")
    static let users = Self("Users")
    static let startJob = Self("StartJob")
    static let stopJob = Self("StopJob")
    static let restartJob = Self("RestartJob")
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
        searchItem.searchField.placeholderString = switch page {
        case .processes, .users, .details: tr("Search by name, user, or PID", "搜索名称、用户或 PID")
        case .services: tr("Search by label, domain, or PID", "搜索服务标签、域或 PID")
        case .startup: tr("Search by name or label", "搜索名称或启动代理标签")
        case .history: tr("Search by name or path", "搜索名称或路径")
        case .performance: tr("Search resources and devices", "搜索资源和设备")
        case .settings: tr("Search settings", "搜索设置")
        }
        if let toolbar = window?.toolbar {
            // Diff only the page actions. Keep the search field, its editor and the sidebar attached.
            toolbar.itemIdentifiers = toolbarDefaultItemIdentifiers(toolbar)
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
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var ids: [NSToolbarItem.Identifier] = split.splitViewItems[0].isCollapsed
            ? [.navigation] : [.flexibleSpace, .navigation, .divider]
        ids += [.heading, .flexibleSpace, searchItem.itemIdentifier, .flexibleSpace]
        guard page != .settings else { return ids }
        ids.append(.newTask)
        switch page {
        case .processes, .details: ids += [.endTask, .info]
        case .startup: ids += [.enable, .disable, .info]
        case .users: ids.append(.users)
        case .services: ids += [.startJob, .stopJob, .restartJob]
        default: break
        }
        ids += [.more, .space, .pause, .refresh]
        return ids
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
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
        case .endTask: spec = (tr("End Task", "结束任务"), "xmark.octagon", #selector(endProcess))
        case .info: spec = (tr("Get Info", "显示简介"), "info.circle", #selector(inspect))
        case .enable: spec = (tr("Enable", "启用"), "checkmark.circle", #selector(enableAgent))
        case .disable: spec = (tr("Disable", "禁用"), "nosign", #selector(disableAgent))
        case .users: spec = (tr("Users & Groups", "用户与群组"), "person.2", #selector(manageUsers))
        case .startJob: spec = (tr("Start", "启动"), "play", #selector(startJob))
        case .stopJob: spec = (tr("Stop", "停止"), "stop", #selector(stopJob))
        case .restartJob: spec = (tr("Restart", "重启"), "arrow.clockwise.circle", #selector(restartJob))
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
        } else if id == .navigation, let icon {
            navigationToggle.configure(title: spec.title, image: icon, target: self, action: spec.action)
            navigationToggle.alignsToSidebar = !split.splitViewItems[0].isCollapsed
            item.view = navigationToggle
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
        navigationToggle.alignsToSidebar = !collapsed
        if let toolbar = window?.toolbar { toolbar.itemIdentifiers = toolbarDefaultItemIdentifiers(toolbar) }
    }

    @objc func toggleNavigation() {
        let sidebar = split.splitViewItems[0]
        sidebar.animator().isCollapsed = !sidebar.isCollapsed
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field === searchItem.searchField else { return }
        searchDebounce?.cancel()
        searchDebounce = nil
        let query = field.stringValue
        let apply = { [weak self] in
            guard let self else { return }
            switch page {
            case .performance: pane.performance.search = query
            case .settings: pane.settings?.search = query
            default: pane.table.search = query
            }
        }
        if query.isEmpty || !page.processList {
            apply()
            return
        }
        searchDebounce = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            self?.searchDebounce = nil
            apply()
        }
    }

    func updateActions() {
        let selected = page.usesActivityTable ? pane.table.selected : nil
        commandItems[#selector(endProcess)]?.isEnabled = selected?.process?.metadata.canControl == true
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
            commandItems[#selector(enableAgent)]?.isEnabled = enabled == false
            commandItems[#selector(disableAgent)]?.isEnabled = enabled == true
        } else if page == .services {
            var service: LaunchdJob?
            if case .service(let job) = selected { service = job }
            commandItems[#selector(startJob)]?.isEnabled = service?.canStart == true && service?.canStop == false
            commandItems[#selector(stopJob)]?.isEnabled = service?.canStop == true
            commandItems[#selector(restartJob)]?.isEnabled = service?.canRestart == true
        } else if page == .history {
            pane.clear.isEnabled = latest?.since != nil
        }
        if page.usesActivityTable {
            let table = pane.table
            if !table.search.isEmpty {
                pane.matchCount.show("\(table.matchedCount) / \(table.totalCount)")
            } else if page == .services {
                pane.matchCount.show("\(table.totalCount) · launchd", hint: tr("System and Apple jobs are read-only.", "系统和 Apple 作业为只读。"))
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
            toggle(.cpuPerCore, tr("CPU as Per-Core %", "按单核百分比显示 CPU"))
            toggle(.memoryPercent, tr("Memory as Percentage", "以百分比显示内存"))
            toggle(.diskPercent, tr("Share of Measured Process I/O", "占已测进程磁盘读写量的百分比"))
            toggle(.networkColumn, tr("Show Network", "显示网络"), reconfigure: true)
        }
        if page == .details {
            toggle(.cpuPerCore, tr("CPU as Per-Core %", "按单核百分比显示 CPU"))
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
