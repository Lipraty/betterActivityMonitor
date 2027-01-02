import AppKit

final class MonitorWindow: NSWindowController, NSWindowDelegate {
    static let initialSize = NSSize(width: 1180, height: 740)
    let sidebar = Sidebar()
    let split = NSSplitViewController()
    let pane = DetailPane()
    let monitor: Monitor
    let preferences = Preferences.shared
    private(set) var page = Page.processes
    private(set) var latest: Snapshot?
    private var schedule: Timer?
    private var pending = false
    private var sampling = false
    private var closing = false
    private var reset = true
    private var previousSpeed = Speed.normal
    private var modifierMonitor: Any?
    private var controlDown = false
    private var jobLoad: Task<Void, Never>?
    private var lastJobRefresh = 0.0
    private var serviceError: String?
    private(set) var restrictedDaemons = 0
    let searchItem = NSSearchToolbarItem(itemIdentifier: .init("Search"))
    let moreMenu = NSMenu()
    var pageButtons: [Selector: NSButton] = [:]
    var commandItems: [Selector: NSToolbarItem] = [:]
    var menuTracking = false
    var tableFrozen: Bool { (controlDown || menuTracking) && page.processList }
    private var visible: Bool { window?.occlusionState.contains(.visible) == true }
    private var samplingInterval: Double? {
        preferences.speed.samplingInterval(visible: visible, background: preferences[.background] == 1,
                                           lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    init(historyURL: URL? = nil, saveFrame: Bool = true) {
        monitor = Monitor(historyURL: historyURL)
        let splitView = NavigationSplit()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        split.splitView = splitView
        let sizingPane = NSViewController()
        sizingPane.view = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: Self.initialSize.height))
        let sidebarItem = NSSplitViewItem(viewController: sizingPane)
        sidebarItem.minimumThickness = Sidebar.minimumWidth
        sidebarItem.canCollapse = true
        sidebarItem.canCollapseFromWindowResize = true
        sidebarItem.holdingPriority = .init(260)
        sidebarItem.maximumThickness = 320
        sidebarItem.preferredThicknessFraction = 0.20
        sidebarItem.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        sidebarItem.titlebarSeparatorStyle = .none
        split.addSplitViewItem(sidebarItem)
        let content = NSSplitViewItem(viewController: pane)
        content.minimumThickness = 720
        split.addSplitViewItem(content)
        let window = NSWindow(contentViewController: MonitorContent(split: split, sidebar: sidebar, detail: pane))
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.backgroundColor = .textBackgroundColor
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentMinSize = NSSize(width: 760, height: 550)
        window.setContentSize(Self.initialSize)
        window.center()
        window.isReleasedWhenClosed = false
        if saveFrame { window.setFrameAutosaveName("BetterActivityMonitor.Main") }
        super.init(window: window)
        window.delegate = self
        // The split's resize notification precedes layout of the detail controller's view.
        pane.view.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(syncNavigation),
                                               name: NSView.frameDidChangeNotification, object: pane.view)
        preferences.apply(to: window)
        sidebar.onChoose = { [weak self] page in
            guard self?.page != page else { return }
            self?.navigate(to: page)
        }
        pane.table.onSelection = { [weak self] in self?.updateActions() }
        pane.table.onOpen = { [weak self] row in self?.showInfo(row) }
        pane.table.onMenu = { [weak self] row in self?.menu(for: row) }
        pane.clear.target = self
        pane.clear.action = #selector(clearHistory)
    }
    required init?(coder: NSCoder) { nil }

    func start() {
        configureMenus()
        navigate(to: Page(rawValue: preferences[.firstPage]) ?? .processes)
        modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.freeze(event.modifierFlags.contains(.control))
            return event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(powerStateChanged),
                                               name: .NSProcessInfoPowerStateDidChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wokeFromSleep),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        showWindow(nil)
        configureTimer()
        if !sampling { requestSample() }
    }

    func stop() async throws {
        closing = true
        jobLoad?.cancel()
        schedule?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let modifierMonitor { NSEvent.removeMonitor(modifierMonitor) }
        modifierMonitor = nil
        try await monitor.finish()
    }

    func windowDidResignKey(_ notification: Notification) { freeze(false) }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard !closing else { return }
        configureTimer()
        if visible, latest != nil, preferences.speed != .paused, !sampling { requestSample() }
    }

    @objc nonisolated private func powerStateChanged() {
        Task { @MainActor in configureTimer() }
    }

    @objc private func wokeFromSleep() {
        reset = true
        configureTimer()
        if schedule != nil { requestSample() }
    }

    func freeze(_ value: Bool) {
        guard value != controlDown else { return }
        controlDown = value
        if page.processList { display() }
    }

    func navigate(to destination: Page) {
        if destination != page {
            searchItem.endSearchInteraction()
            searchItem.searchField.stringValue = ""
            if page == .performance, !pane.performance.search.isEmpty { pane.performance.search = "" }
        }
        page = destination
        sidebar.select(page)
        window?.title = page.title
        jobLoad?.cancel()
        jobLoad = nil
        serviceError = nil
        restrictedDaemons = 0
        if latest != nil, page == .history || page == .users || page == .details {
            if preferences.speed != .paused { requestSample() }
            else if page == .history { showPausedHistory() }
        }
        if page == .settings {
            let settings = SettingsView()
            settings.didChange = { [weak self] in self?.settingsChanged($0) }
            settings.clearHistory = { [weak self] in self?.clearHistory() }
            pane.present(page, settings: settings)
        } else {
            pane.present(page)
            if page.usesActivityTable, !searchItem.searchField.stringValue.isEmpty {
                pane.table.search = searchItem.searchField.stringValue
            }
            // Other pages omit history. Wait for its own snapshot instead of projecting a false empty list.
            if page != .history { display() }
        }
        configureToolbar()
        if page == .startup || page == .services { loadJobs() }
        updateActions()
    }

    func settingsChanged(_ key: Preferences.Key?) {
        if let window { preferences.apply(to: window) }
        if key == .speed || key == .background || key == nil {
            if key != .background { reset = true }
            configureTimer()
            updateActions()
            if key != .background, schedule != nil { requestSample() }
        }
        if key == .language || key == nil {
            sidebar.select(page, reload: true)
            configureMenus()
            window?.toolbar?.itemIdentifiers = []
            navigate(to: page)
        }
    }

    @objc func togglePause() {
        if preferences.speed == .paused { preferences.speed = previousSpeed }
        else { previousSpeed = preferences.speed; preferences.speed = .paused }
        settingsChanged(.speed)
        if page == .settings { navigate(to: .settings) } else { display() }
    }

    private func configureTimer() {
        schedule?.invalidate()
        schedule = nil
        guard let interval = samplingInterval, !closing else {
            pending = false
            reset = true
            return
        }
        let timer = Timer(timeInterval: interval, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        timer.tolerance = interval * 0.15
        timer.fireDate = Date(timeIntervalSinceNow: interval)
        RunLoop.main.add(timer, forMode: .common)
        schedule = timer
    }

    @objc private func tick() {
        if !sampling { requestSample() }
        if page == .services && visible && !menuTracking && monotonicSeconds() - lastJobRefresh >= 30 { loadJobs() }
    }

    @objc func refresh() {
        if page == .startup || page == .services { loadJobs() }
        requestSample()
    }

    func requestSample() {
        guard !closing else { return }
        guard !sampling else { pending = true; return }
        sampling = true
        let requested = visible || latest == nil ? page : .processes
        let interval = schedule?.timeInterval ?? preferences.speed.interval ?? 1
        let baseline = reset || preferences.speed == .paused
        reset = false
        // Send the request to the monitor actor before the main thread lays out the new page.
        Task.immediate {
            do {
                let result = try await monitor.sample(page: requested, interval: interval, reset: baseline)
                guard !closing else { return }
                latest = result
                pane.timeline.append(result)
                if visible || pane.timeline.count == 1 {
                    if page == requested || (page != .history && page != .users && page != .details) { display() }
                }
            } catch {
                reset = true
                pane.showError(error.localizedDescription)
            }
            sampling = false
            if pending { pending = false; requestSample() }
        }
    }

    private func showPausedHistory() {
        guard let latest else { return }
        Task {
            do {
                let items = try await monitor.historyItems()
                guard page == .history, self.latest?.time == latest.time, !closing else { return }
                self.latest?.history = items
                display()
            } catch { pane.showError(error.localizedDescription) }
        }
    }

    func display() {
        guard let snapshot = latest, page != .settings else { return }
        if page == .performance { pane.performance.update(snapshot) }
        else if (page.processList || page == .history) && !tableFrozen { pane.table.update(snapshot) }
        if page == .history, let since = snapshot.since {
            pane.banner.show(tr("Recorded locally since ", "本地记录始于 ") + since.formatted(date: .abbreviated, time: .standard),
                             hint: tr("Only measured CPU time and I/O are included.", "仅累计可测得的 CPU 时间和磁盘读写量。"))
        } else if page == .startup {
            pane.banner.show(tr("Last boot: ", "上次启动时间：") + (snapshot.system.cpu.uptimeSeconds.value.map {
                Date().addingTimeInterval(-$0).formatted(date: .abbreviated, time: .shortened)
            } ?? "—"), hint: snapshot.system.cpu.uptimeSeconds.availability.explanation ??
                tr("Enabled LaunchAgents can launch on demand.", "已启用的启动代理可按需启动。"))
        }
        let historyError = snapshot.historyError.map { tr("History unavailable: ", "历史记录不可用：") + $0 }
        pane.showError(serviceError ?? historyError)
        let paused = preferences.speed == .paused
        pane.state.show(paused ? tr("Paused", "已暂停") : tableFrozen ? tr("List frozen", "列表已冻结") : "",
                        hint: !paused && tableFrozen ? tr("Sampling continues", "仍在采样") : nil)
    }

    @concurrent private static func jobRows(startup: Bool) async -> (rows: [TableRow], errors: [LaunchdError], restricted: Int) {
        let backend = LaunchdBackend()
        if startup {
            let snapshot = backend.startupApps()
            return (snapshot.apps.map(TableRow.startup), snapshot.errors, 0)
        }
        let snapshot = backend.services()
        return (snapshot.jobs.map(TableRow.service), snapshot.errors, snapshot.restrictedCount)
    }

    private func loadJobs() {
        guard jobLoad == nil, !closing else { return }
        let startup = page == .startup
        lastJobRefresh = monotonicSeconds()
        jobLoad = Task.immediate(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await Self.jobRows(startup: startup)
            guard let self, !Task.isCancelled else { return }
            jobLoad = nil
            restrictedDaemons = result.restricted
            serviceError = result.errors.first.map { "\(result.errors.count) · \($0.localizedDescription)" }
            pane.table.update(records: result.rows)
            display()
        }
    }
}
