import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusView = CodexStatusItemView(frame: NSRect(x: 0, y: 0, width: 78, height: 22))
    private let client = CodexAppServerClient()
    private var snapshot: UsageSnapshot?
    private var clientState: CodexClientState = .connecting
    private var taskActivity = TaskActivitySnapshot.idle
    private var statusMenu: NSMenu?
    private var refreshTimer: Timer?
    private var activityTimer: Timer?
    private var displayTimer: Timer?
    private var iconStyle: CodexIconStyle {
        CodexIconStyle(rawValue: UserDefaults.standard.integer(forKey: "iconAnimationStyle")) ?? .sprout
    }
    private var refreshInterval: TimeInterval {
        let saved = UserDefaults.standard.double(forKey: "refreshInterval")
        // Quota windows change slowly, and live updates still arrive through
        // the app-server connection. Avoid waking the helper every few seconds.
        return saved >= 60 ? saved : 60
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureAutomaticLaunchIfNeeded()
        configureStatusItem()
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceApplicationDidActivate(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        client.onSnapshot = { [weak self] snapshot in
            self?.snapshot = snapshot
            self?.render()
        }
        client.onStateChange = { [weak self] state in
            self?.clientState = state
            self?.render()
        }
        client.onTaskActivity = { [weak self] activity in
            self?.taskActivity = activity
            self?.statusView.updateTaskActivity(activity)
        }

        statusView.onPrimaryClick = { [weak self] in
            self?.openCodexInterface()
        }
        statusView.onContextMenu = { [weak self] event in
            self?.showStatusMenu(for: event)
        }

        scheduleTimers()
        render()
        client.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        client.stop()
    }

    private func configureStatusItem() {
        statusItem.view = statusView
        statusView.toolTip = "Codex 剩余用量"
        statusView.setIconStyle(iconStyle)
        statusView.updateTaskActivity(taskActivity)
    }

    private func configureAutomaticLaunchIfNeeded() {
        guard #available(macOS 13.0, *) else { return }

        let preferenceKey = "didConfigureAutomaticLaunch"
        guard !UserDefaults.standard.bool(forKey: preferenceKey) else { return }

        do {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
            UserDefaults.standard.set(true, forKey: preferenceKey)
        } catch {
            // Keep the preference unset so a later launch can retry after the
            // app has been moved to a user or system Applications directory.
        }
    }

    private func scheduleTimers() {
        refreshTimer?.invalidate()
        activityTimer?.invalidate()
        displayTimer?.invalidate()

        refreshTimer = Timer(
            timeInterval: refreshInterval,
            target: self,
            selector: #selector(refreshTimerFired),
            userInfo: nil,
            repeats: true
        )
        activityTimer = Timer(
            // Incremental log reads keep this inexpensive while still updating
            // the task indicator promptly enough for a menu-bar utility.
            timeInterval: 2,
            target: self,
            selector: #selector(activityTimerFired),
            userInfo: nil,
            repeats: true
        )
        displayTimer = Timer(
            timeInterval: 30,
            target: self,
            selector: #selector(displayTimerFired),
            userInfo: nil,
            repeats: true
        )
        RunLoop.main.add(refreshTimer!, forMode: .common)
        RunLoop.main.add(activityTimer!, forMode: .common)
        RunLoop.main.add(displayTimer!, forMode: .common)
    }

    private func render() {
        renderStatusButton()
        // The custom view owns mouse handling: left click opens Codex, while
        // right click explicitly presents this menu.
        statusMenu = buildMenu()
        statusItem.menu = nil
    }

    private func openCodexInterface() {
        // Opening Codex is also an explicit acknowledgement of any finished
        // turns, so the reminder lamp can return to its idle state.
        client.markCompletedTasksSeen()
        guard let url = URL(string: "codex://") else { return }

        // A status-item app is an accessory app, so merely opening the URL is
        // not enough to make Codex the frontmost application. Ask Launch
        // Services to activate the URL handler and explicitly activate the
        // returned process (including all of its windows).
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let activationOptions: NSApplication.ActivationOptions = [
            .activateAllWindows,
            .activateIgnoringOtherApps
        ]
        NSWorkspace.shared.open(url, configuration: configuration) { app, error in
            if let app, error == nil {
                app.activate(options: activationOptions)
                return
            }

            // Fall back to the known Codex bundle, then to whatever app is
            // registered for codex://. This also handles installations where
            // the custom URL scheme has not been registered yet.
            let appURL = NSWorkspace.shared.urlForApplication(
                withBundleIdentifier: "com.openai.codex"
            ) ?? NSWorkspace.shared.urlForApplication(toOpen: url)
            guard let appURL else { return }
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { app, _ in
                app?.activate(options: activationOptions)
            }
        }
    }

    private func showStatusMenu(for _: NSEvent) {
        guard let statusMenu else { return }

        // Let NSStatusItem use the system's own invisible menu-bar boundary.
        // This is specifically designed for custom status-item views and
        // automatically keeps the menu under the clicked monitor's item.
        statusItem.popUpMenu(statusMenu)
    }

    private func renderStatusButton() {
        statusView.setIconStyle(iconStyle)
        statusView.updateTaskActivity(taskActivity)
        if let snapshot, !snapshot.windows.isEmpty {
            let fiveHour = snapshot.fiveHourWindow.map {
                let resetLabel = UsageFormatting.compactResetCountdown(to: $0.resetsAt)
                return "\(resetLabel) \($0.remainingPercent)%"
            } ?? "-- --"
            let weekly = snapshot.weeklyWindow.map {
                let resetLabel = UsageFormatting.compactResetCountdown(to: $0.resetsAt)
                return "\(resetLabel) \($0.remainingPercent)%"
            } ?? "-- --"
            statusView.update(top: fiveHour, bottom: weekly, toolTip: statusToolTip(for: snapshot))
            return
        }

        switch clientState {
        case .connecting:
            statusView.update(top: "Codex", bottom: "连接中…", toolTip: "正在读取 Codex 用量")
        case .connected:
            statusView.update(top: "-- --", bottom: "-- --", toolTip: "Codex 暂未返回用量窗口")
        case .failed(let message):
            statusView.update(top: "Codex", bottom: "重试中…", toolTip: message)
        }
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let plan = UsageFormatting.planName(snapshot?.planType)
        menu.addItem(labelItem("Codex 用量" + (plan.map { " · \($0)" } ?? ""), prominent: true))
        menu.addItem(.separator())

        if let snapshot {
            addWindowRow(to: menu, title: "5 小时", window: snapshot.fiveHourWindow)
            menu.addItem(.separator())
            addWindowRow(to: menu, title: "一周", window: snapshot.weeklyWindow)

            let knownDurations: Set<Int> = [300, 10_080]
            let additionalWindows = snapshot.windows.filter {
                guard let duration = $0.windowDurationMinutes else { return true }
                return !knownDurations.contains(duration)
            }

            for window in additionalWindows {
                menu.addItem(.separator())
                addWindowRow(to: menu, title: window.label, window: window)
            }

            menu.addItem(.separator())
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.timeZone = .current
            formatter.dateFormat = "HH:mm:ss"
            menu.addItem(labelItem("上次更新：\(formatter.string(from: snapshot.fetchedAt))"))
        } else {
            switch clientState {
            case .connecting:
                menu.addItem(labelItem("正在读取本机 Codex 用量…"))
            case .connected:
                menu.addItem(labelItem("当前账户没有返回可显示的用量窗口。"))
            case .failed(let message):
                menu.addItem(labelItem(message))
            }
        }

        menu.addItem(.separator())

        let refresh = NSMenuItem(title: "立即刷新", action: #selector(refreshNow), keyEquivalent: "r")
        refresh.target = self
        refresh.isEnabled = true
        menu.addItem(refresh)

        let intervalItem = NSMenuItem(title: "自动刷新", action: nil, keyEquivalent: "")
        intervalItem.submenu = buildRefreshIntervalMenu()
        intervalItem.isEnabled = true
        menu.addItem(intervalItem)

        let iconItem = NSMenuItem(title: "状态图标", action: nil, keyEquivalent: "")
        iconItem.submenu = buildIconStyleMenu()
        iconItem.isEnabled = true
        menu.addItem(iconItem)

        if #available(macOS 13.0, *) {
            let launchAtLogin = NSMenuItem(title: "登录时启动", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
            launchAtLogin.target = self
            launchAtLogin.state = SMAppService.mainApp.status == .enabled ? .on : .off
            launchAtLogin.isEnabled = true
            menu.addItem(launchAtLogin)
        }

        menu.addItem(.separator())
        menu.addItem(labelItem("数据来自本机 Codex 登录，不保存账号密钥。"))

        let quit = NSMenuItem(title: "退出 Codex 用量", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        quit.isEnabled = true
        menu.addItem(quit)

        return menu
    }

    private func addWindowRow(to menu: NSMenu, title: String, window: UsageWindow?) {
        guard let window else {
            menu.addItem(labelItem("\(title)　暂无数据", prominent: true))
            menu.addItem(labelItem("　Codex 当前没有返回这个窗口"))
            return
        }

        menu.addItem(labelItem("\(title)　剩余 \(window.remainingPercent)%", prominent: true))
        menu.addItem(labelItem("　\(UsageFormatting.progressBar(remainingPercent: window.remainingPercent))"))
        menu.addItem(labelItem("　重置：\(UsageFormatting.resetDescription(for: window.resetsAt))"))
    }

    private func statusToolTip(for snapshot: UsageSnapshot) -> String {
        let fiveHour = snapshot.fiveHourWindow.map {
            "5 小时剩余 \($0.remainingPercent)%（\(UsageFormatting.resetDescription(for: $0.resetsAt))）"
        } ?? "5 小时暂无数据"
        let weekly = snapshot.weeklyWindow.map {
            "一周剩余 \($0.remainingPercent)%（\(UsageFormatting.resetDescription(for: $0.resetsAt))）"
        } ?? "一周暂无数据"
        return "\(fiveHour) · \(weekly)"
    }

    private func buildRefreshIntervalMenu() -> NSMenu {
        let submenu = NSMenu()
        let intervals: [(String, TimeInterval)] = [
            ("每 1 分钟", 60),
            ("每 5 分钟", 300),
            ("每 15 分钟", 900),
            ("每 30 分钟", 1_800)
        ]

        for (title, interval) in intervals {
            let item = NSMenuItem(title: title, action: #selector(setRefreshInterval(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = interval
            item.state = refreshInterval == interval ? .on : .off
            item.isEnabled = true
            submenu.addItem(item)
        }
        return submenu
    }

    private func buildIconStyleMenu() -> NSMenu {
        let submenu = NSMenu()
        for style in CodexIconStyle.allCases {
            let item = NSMenuItem(title: style.title, action: #selector(setIconStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = iconStyle == style ? .on : .off
            item.isEnabled = true
            submenu.addItem(item)
        }
        return submenu
    }

    private func labelItem(_ title: String, prominent: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if prominent {
            item.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)]
            )
        }
        return item
    }

    @objc private func refreshNow() {
        client.refresh()
    }

    func menuWillOpen(_ menu: NSMenu) {
        client.markCompletedTasksSeen()
        client.refresh()
    }

    @objc private func refreshTimerFired() {
        client.refresh()
    }

    @objc private func activityTimerFired() {
        client.refreshActivity()
    }

    @objc private func displayTimerFired() {
        markCompletedTasksSeenIfCodexIsFrontmost()
        render()
    }

    private func markCompletedTasksSeenIfCodexIsFrontmost() {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.openai.codex" else {
            return
        }
        client.markCompletedTasksSeen()
    }

    @objc private func workspaceApplicationDidActivate(_ notification: Notification) {
        guard
            let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            application.bundleIdentifier == "com.openai.codex"
        else { return }
        // Clear the completion reminder as soon as Codex is brought forward,
        // rather than waiting for the next periodic display refresh.
        client.markCompletedTasksSeen()
    }

    @objc private func setRefreshInterval(_ sender: NSMenuItem) {
        guard let interval = sender.representedObject as? TimeInterval else { return }
        UserDefaults.standard.set(interval, forKey: "refreshInterval")
        scheduleTimers()
        client.refresh()
        render()
    }

    @objc private func setIconStyle(_ sender: NSMenuItem) {
        guard
            let rawValue = sender.representedObject as? Int,
            let style = CodexIconStyle(rawValue: rawValue)
        else { return }
        UserDefaults.standard.set(style.rawValue, forKey: "iconAnimationStyle")
        statusView.setIconStyle(style)
        render()
    }

    @available(macOS 13.0, *)
    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法修改登录启动设置"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
        render()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

@main
@MainActor
enum CodexQuotaBarMain {
    private static let delegate = AppDelegate()

    static func main() {
        let application = NSApplication.shared
        application.delegate = delegate
        application.run()
    }
}
