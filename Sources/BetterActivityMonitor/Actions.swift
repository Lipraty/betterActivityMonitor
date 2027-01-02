import AppKit

private extension ProcessCommand {
    @MainActor var title: String {
        switch self {
        case .terminate: tr("End Process", "结束进程")
        case .terminateTree: tr("End Process Tree", "结束进程树")
        case .forceQuit: tr("Force Quit", "强制退出")
        case .suspend: tr("Suspend", "挂起")
        case .resume: tr("Resume", "继续运行")
        case .priority(let nice): tr("Set Nice to ", "将 Nice 设为 ") + String(nice)
        }
    }
}

private extension LaunchdServiceAction {
    @MainActor var title: String {
        switch self {
        case .start: tr("Start Service", "启动服务")
        case .stop: tr("Stop Service", "停止服务")
        case .restart: tr("Restart Service", "重启服务")
        }
    }
}

extension MonitorWindow: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) { menuTracking = true }
    func menuDidClose(_ menu: NSMenu) {
        menuTracking = false
        if menu === moreMenu { display() }
    }

    func menu(for row: TableRow) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        menu.addItem(CommandItem(tr("Get Info", "显示简介")) { [weak self] in self?.showInfo(row) })
        if let path = row.path {
            menu.addItem(CommandItem(tr("Show in Finder", "在访达中显示")) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            })
        }
        menu.addItem(CommandItem(tr("Copy Name", "拷贝名称")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(row.name, forType: .string)
        })
        switch row {
        case .process(let item, _):
            if page != .details {
                menu.addItem(CommandItem(tr("Go to Details", "转到详细信息")) { [weak self] in
                    self?.navigate(to: .details)
                    self?.pane.table.select(.process(item.id))
                })
            }
            menu.addItem(.separator())
            func command(_ action: ProcessCommand) -> NSMenuItem {
                CommandItem(action.title + "…", enabled: item.metadata.canControl) { [weak self] in self?.control(action, item) }
            }
            menu.addItem(command(.terminate))
            menu.addItem(command(.terminateTree))
            menu.addItem(command(.forceQuit))
            menu.addItem(.separator())
            menu.addItem(command(item.status == SSTOP ? .resume : .suspend))
            let priority = NSMenuItem(title: tr("Priority", "优先级"), action: nil, keyEquivalent: "")
            let choices = NSMenu()
            choices.autoenablesItems = false
            for level: Int32 in [-10, -5, 0, 5, 10, 15, 19] {
                let choice = command(.priority(level))
                if item.nice == level { choice.state = .on }
                choices.addItem(choice)
            }
            priority.submenu = choices
            priority.isEnabled = item.metadata.canControl
            menu.addItem(priority)
            let affinity = NSMenuItem(title: tr("Set CPU Affinity", "设置 CPU 关联性"), action: nil, keyEquivalent: "")
            affinity.isEnabled = false
            affinity.toolTip = tr("XNU does not provide hard CPU pinning for a process.", "XNU 不提供将进程硬绑定到指定 CPU 核心的接口。")
            menu.addItem(affinity)
        case .startup(let app):
            menu.addItem(.separator())
            menu.addItem(CommandItem(app.enabled.value == true ? tr("Disable…", "禁用…") : tr("Enable…", "启用…"),
                                      enabled: app.canToggle) { [weak self] in self?.toggleStartup(app) })
        case .service(let job):
            menu.addItem(.separator())
            for action in [LaunchdServiceAction.start, .stop, .restart] {
                menu.addItem(CommandItem(action.title + "…", enabled: action == .stop ? job.canStop : job.canStart) {
                    [weak self] in self?.changeJob(job, action: action)
                })
            }
        default: break
        }
        return menu
    }

    func showInfo(_ row: TableRow) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = row.name
        var fields: [(String, String, String?)] = []
        var pendingThreads: (index: Int, id: ProcessID)?
        func add(_ title: String, _ value: String, _ hint: String? = nil) { fields.append((title, value, hint)) }
        func metric<T>(_ title: String, _ value: Metric<T>, _ format: (T) -> String) {
            add(title, value.value.map(format) ?? "—", value.availability.explanation)
        }
        switch row {
        case .process(let item, _):
            add("PID / PPID", "\(item.id.pid) / \(item.parent)")
            add(Column.user.title, item.metadata.account.fullName + " (\(item.metadata.account.uid))")
            add(Column.status.title, row.status)
            add(Column.architecture.title, item.metadata.architecture)
            add(tr("Started", "启动时间"), Date(timeIntervalSince1970: Double(item.id.startNS) / 1e9).formatted(date: .abbreviated, time: .standard))
            add("Nice", String(item.nice))
            metric(Column.cpuTime.title, item.cpuTime, Format.duration)
            metric(tr("Physical footprint", "物理内存占用"), item.usage.memory, Format.bytes)
            metric(tr("Resident memory", "驻留内存"), item.resident, Format.bytes)
            if item.threads.availability == .temporarilyUnavailable {
                pendingThreads = (fields.count, item.id)
            }
            metric(Column.threads.title, item.threads, String.init)
            metric(Column.power.title, item.usage.power) { String(format: "%.3f W", $0) }
            metric(Column.path.title, item.metadata.path) { $0 }
        case .group(let group):
            let cores = latest?.system.cpu.logicalCores.value ?? ProcessInfo.processInfo.activeProcessorCount
            add(Page.processes.title, String(group.children.count))
            metric("CPU", group.usage.cpu) { Format.processCPU($0, cores: cores) }
            metric(Column.memory.title, group.usage.memory, Format.bytes)
            metric(Column.disk.title, group.usage.diskRate, Format.rate)
            metric(Column.power.title, group.usage.power) { String(format: "%.3f W", $0) }
            if let path = row.path { add(Column.path.title, path) }
        case .section(_, let count): add(Page.processes.title, String(count))
        case .history(let entry):
            metric(Column.cpuTime.title, entry.cpuSeconds, Format.duration)
            metric(Column.read.title, entry.readBytes, Format.bytes)
            metric(Column.write.title, entry.writeBytes, Format.bytes)
            add(tr("Last Seen", "最后活跃时间"), entry.seen.formatted())
            if let path = entry.path { add(Column.path.title, path) }
        case .startup(let app):
            add(tr("Label", "标签"), app.label)
            add(Column.status.title, row.status, app.enabled.availability.explanation)
            add("LaunchAgent", app.plistURL.path)
            if let path = app.program { add(Column.path.title, path) }
            if !app.canToggle { alert.informativeText = tr("Only eligible user LaunchAgents can be changed.", "仅能更改符合条件的用户 LaunchAgent。") }
        case .service(let job):
            add(Column.domain.title, job.domain.specifier)
            add(Column.status.title, row.status)
            metric("PID", job.pid, String.init)
            if let path = job.program { add(Column.path.title, path) }
            if let url = job.plistURL { add("Plist", url.path) }
            if job.isReadOnly { alert.informativeText = tr("This launchd job is read-only.", "此 launchd 作业为只读。") }
        }
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 456, height: fields.count * 25))
        for (i, field) in fields.enumerated() {
            let name = NSTextField.label(field.0, size: 12, color: .secondaryLabelColor)
            let value = NSTextField.label(field.1, size: 12, weight: .medium)
            value.isSelectable = true
            value.toolTip = field.2 ?? field.1
            if let pendingThreads, i == pendingThreads.index {
                Task { [monitor] in
                    let count = await monitor.threads(for: pendingThreads.id)
                    value.show(count, String.init)
                }
            }
            value.lineBreakMode = .byTruncatingMiddle
            let y = CGFloat(fields.count - 1 - i) * 25
            name.frame = NSRect(x: 0, y: y, width: 133, height: 20)
            value.frame = NSRect(x: 136, y: y, width: 320, height: 20)
            view.addSubview(name)
            view.addSubview(value)
        }
        alert.accessoryView = view
        alert.addButton(withTitle: tr("Done", "完成"))
        alert.beginSheetModal(for: window)
    }

    private func confirm(_ title: String, message: String, destructive: Bool = true,
                         action: @escaping @MainActor () async throws -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = destructive ? .warning : .informational
        alert.messageText = title + "?"
        alert.informativeText = message
        alert.addButton(withTitle: tr("Cancel", "取消")).keyEquivalent = "\r"
        alert.addButton(withTitle: title).hasDestructiveAction = destructive
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            Task {
                do { try await action(); self?.refresh() }
                catch {
                    let failure = NSAlert()
                    failure.messageText = tr("Action failed", "操作失败")
                    failure.informativeText = switch error {
                    case ProcessControlError.stale(let pid): tr("Process changed or exited. No action taken on PID ", "进程已更改或退出，未操作 PID ") + String(pid)
                    case ProcessControlError.protectedProcess(let pid): tr("Protected process: ", "受保护进程：") + String(pid)
                    case ProcessControlError.failed(let pid, let code): "PID \(pid): " + String(cString: strerror(code))
                    default: error.localizedDescription
                    }
                    await failure.beginSheetModal(for: window)
                    self?.refresh()
                }
            }
        }
    }

    func control(_ command: ProcessCommand, _ item: ProcessSample) {
        guard item.metadata.canControl else { return }
        let tree = command == .terminateTree
        let targets = tree ? ProcessControl.targets(for: item, in: pane.table.displayedProcesses).map(\.id) : [item.id]
        var message = "\(item.metadata.name) (PID \(item.id.pid))"
        if tree { message += "\n\(targets.count) " + tr("processes including descendants", "个进程（包括子进程）") }
        let destructive = command == .forceQuit || command == .terminate || tree
        if destructive { message += "\n" + tr("Unsaved changes may be lost.", "未存储的更改可能会丢失。") }
        confirm(command.title, message: message, destructive: destructive) {
            try await Task.detached { try ProcessControl.perform(command, targets: targets) }.value
        }
    }

    func toggleStartup(_ app: LaunchdStartupApp) {
        guard app.canToggle, let enabled = app.enabled.value else { return }
        let title = enabled ? tr("Disable LaunchAgent", "禁用启动代理") : tr("Enable LaunchAgent", "启用启动代理")
        confirm(title, message: app.label + "\n" + tr("Changes the launchd override for your account. The plist is not edited.",
                                                     "更改当前账户的 launchd 覆盖设置，不修改 plist 文件。"), destructive: enabled) {
            try await Task.detached { try LaunchdBackend().setEnabled(!enabled, for: app) }.value
        }
    }

    func changeJob(_ job: LaunchdJob, action: LaunchdServiceAction) {
        guard !job.isReadOnly else { return }
        confirm(action.title, message: job.id, destructive: action != .start) {
            try await Task.detached { try LaunchdBackend().perform(action, on: job) }.value
        }
    }

    @objc func clearHistory() {
        confirm(tr("Clear History", "清除历史记录"),
                message: tr("Delete all usage recorded locally by Better Activity Monitor?", "删除此应用在本地记录的全部用量历史？")) {
            [monitor] in try await monitor.clearHistory()
        }
    }
}
