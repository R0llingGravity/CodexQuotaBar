import Foundation

enum CodexClientState {
    case connecting
    case connected
    case failed(String)
}

final class CodexAppServerClient: @unchecked Sendable {
    var onSnapshot: ((UsageSnapshot) -> Void)?
    var onStateChange: ((CodexClientState) -> Void)?
    var onTaskActivity: ((TaskActivitySnapshot) -> Void)?

    private let queue = DispatchQueue(
        label: "io.github.r0llinggravity.CodexQuotaBar.app-server",
        qos: .utility
    )
    private var process: Process?
    private var inputPipe: Pipe?
    private var outputPipe: Pipe?
    private var outputBuffer = Data()
    private var initialized = false
    private var refreshInFlight = false
    private var activeRefreshRequestID: Int?
    private var taskListInFlight = false
    private var activeTaskListRequestID: Int?
    private var lastTaskListRequestAt = Date.distantPast
    private var lastLogProbeAt = Date.distantPast
    private var lastLogRowID: Int64?
    private var appServerActiveTaskIDs = Set<String>()
    private var logActiveTaskIDs = Set<String>()
    private var completedTaskIDs = Set<String>()
    private var taskActivity = TaskActivitySnapshot.idle
    private var stopped = false
    private var nextRequestID = 2
    private var restartGeneration = 0
    private var initializationGeneration = 0

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopped = false
            self.startLocked()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopped = true
            self.restartGeneration += 1
            self.cleanupLocked(terminate: true)
        }
    }

    func refresh() {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.initialized else {
                if self.process == nil { self.startLocked() }
                return
            }
            self.requestSnapshotLocked()
        }
    }

    func refreshActivity() {
        queue.async { [weak self] in
            guard let self, self.initialized else { return }
            // The local event log is the primary activity source. Keep the
            // much heavier app-server task listing as a low-frequency fallback.
            if Date().timeIntervalSince(self.lastTaskListRequestAt) >= 300 {
                self.requestTaskListLocked()
            }
            self.requestLogTaskActivityLocked()
        }
    }

    func markCompletedTasksSeen() {
        queue.async { [weak self] in
            guard let self, !self.completedTaskIDs.isEmpty else { return }
            self.completedTaskIDs.removeAll()
            self.publishTaskActivityLocked()
        }
    }

    private func startLocked() {
        guard !stopped, process == nil else { return }
        guard let executable = Self.resolveCodexExecutable() else {
            publishState(.failed("找不到 Codex CLI。请先在终端运行 codex，确认已安装并登录。"))
            scheduleRestartLocked(after: 30)
            return
        }

        publishState(.connecting)
        initialized = false
        refreshInFlight = false
        outputBuffer.removeAll(keepingCapacity: true)
        initializationGeneration += 1
        let initializationGeneration = self.initializationGeneration

        let input = Pipe()
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server", "--stdio"]
        process.environment = Self.processEnvironment(forExecutable: executable)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.queue.async { [weak self] in self?.receiveLocked(data) }
        }

        process.terminationHandler = { [weak self] _ in
            self?.queue.async { [weak self] in self?.processTerminatedLocked() }
        }

        do {
            try process.run()
            self.process = process
            inputPipe = input
            outputPipe = output

            sendLocked([
                "id": 1,
                "method": "initialize",
                "params": [
                    "clientInfo": [
                        "name": "codex-quota-bar",
                        "title": "Codex 用量状态栏",
                        "version": "1.0.0"
                    ]
                ]
            ])
        } catch {
            cleanupLocked(terminate: false)
            publishState(.failed("无法启动 Codex 本地服务：\(error.localizedDescription)"))
            scheduleRestartLocked(after: 10)
        }

        // If the helper starts but never completes the initialize handshake,
        // do not leave the menu bar stuck in a permanent connecting state.
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self,
                  !self.stopped,
                  self.process != nil,
                  !self.initialized,
                  self.initializationGeneration == initializationGeneration
            else { return }
            self.publishState(.failed("Codex 本地服务初始化超时，正在重连…"))
            self.cleanupLocked(terminate: true)
            self.scheduleRestartLocked(after: 2)
        }
    }

    private func receiveLocked(_ data: Data) {
        outputBuffer.append(data)

        while let newline = outputBuffer.firstIndex(of: 0x0A) {
            let line = outputBuffer.prefix(upTo: newline)
            outputBuffer.removeSubrange(...newline)
            guard !line.isEmpty else { continue }
            handleLineLocked(Data(line))
        }
    }

    private func handleLineLocked(_ line: Data) {
        guard
            let object = try? JSONSerialization.jsonObject(with: line),
            let message = object as? [String: Any]
        else {
            return
        }

        if let id = (message["id"] as? NSNumber)?.intValue {
            if id == 1 {
                if let errorText = Self.errorText(in: message) {
                    publishState(.failed(errorText))
                    cleanupLocked(terminate: true)
                    scheduleRestartLocked(after: 2)
                    return
                }

                initialized = true
                guard sendLocked(["method": "initialized", "params": NSNull()]) else {
                    initialized = false
                    return
                }
                initializationGeneration += 1
                publishState(.connected)
                requestSnapshotLocked()
                requestTaskListLocked()
                requestLogTaskActivityLocked()
                return
            }

            if id == activeRefreshRequestID {
                refreshInFlight = false
                activeRefreshRequestID = nil
                if let errorText = Self.errorText(in: message) {
                    publishState(.failed(errorText))
                    scheduleSnapshotRetryLocked(after: 3)
                } else if let snapshot = UsageSnapshot.parse(response: message) {
                    publishSnapshot(snapshot)
                    publishState(.connected)
                } else {
                    publishState(.failed("Codex 返回了无法识别的用量数据。"))
                    scheduleSnapshotRetryLocked(after: 3)
                }
                return
            }

            if id == activeTaskListRequestID {
                taskListInFlight = false
                activeTaskListRequestID = nil
                guard Self.errorText(in: message) == nil else { return }
                guard let activity = Self.threadActivity(in: message) else { return }
                // The shared log below is the reliable source for turn
                // completion. `thread/list` can briefly report an idle
                // status while the desktop app is still streaming a turn, so
                // do not turn that transient response into a completion
                // reminder here.
                self.appServerActiveTaskIDs = activity.activeThreadIDs
                publishTaskActivityLocked()
            }
            return
        }

        handleNotificationLocked(message)
    }

    private func requestSnapshotLocked() {
        guard initialized, !refreshInFlight else { return }
        refreshInFlight = true
        let requestID = nextRequestID
        nextRequestID += 1
        activeRefreshRequestID = requestID
        sendLocked([
            "id": requestID,
            "method": "account/rateLimits/read",
            // Codex CLI 0.137+ models this request with an explicit nullable
            // params field. Omitting it leaves the request pending until our
            // timeout, which makes the menu bar stay in “重试中…”.
            "params": NSNull()
        ])

        queue.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.activeRefreshRequestID == requestID else { return }
            self.activeRefreshRequestID = nil
            self.refreshInFlight = false
            self.publishState(.failed("Codex 用量查询超时，正在重连…"))
            self.cleanupLocked(terminate: true)
            self.scheduleRestartLocked(after: 2)
        }
    }

    private func scheduleSnapshotRetryLocked(after delay: TimeInterval) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.initialized, !self.refreshInFlight else { return }
            self.requestSnapshotLocked()
        }
    }

    private func requestTaskListLocked() {
        guard initialized, !taskListInFlight else { return }
        taskListInFlight = true
        lastTaskListRequestAt = Date()
        let requestID = nextRequestID
        nextRequestID += 1
        activeTaskListRequestID = requestID
        sendLocked([
            "id": requestID,
            "method": "thread/list",
            "params": [
                "archived": false,
                "limit": 50,
                "sortKey": "updated_at",
                "sortDirection": "desc"
            ]
        ])

        queue.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.activeTaskListRequestID == requestID else { return }
            self.activeTaskListRequestID = nil
            self.taskListInFlight = false
        }
    }

    /// Read only rows added since the previous probe. The log can grow into
    /// gigabytes, so repeatedly scanning a time window is prohibitively costly.
    private func requestLogTaskActivityLocked() {
        guard let databasePath = Self.codexLogDatabasePath() else { return }

        let now = Date()
        guard now.timeIntervalSince(lastLogProbeAt) >= 1.5 else { return }
        lastLogProbeAt = now

        let cursor = lastLogRowID
        let query: String
        if let cursor {
            query = """
            WITH bounds AS (
                SELECT COALESCE(MAX(id), 0) AS max_id FROM logs
            ), events AS (
                SELECT
                id,
                thread_id,
                CASE
                    WHEN target = 'codex_core::session::handlers'
                      AND (
                           feedback_log_body LIKE '%Agent loop exited%'
                        OR feedback_log_body LIKE '%op: Interrupt%'
                        OR feedback_log_body LIKE '%op: Shutdown%'
                      ) THEN 0
                    WHEN target = 'codex_core::session::handlers'
                      AND feedback_log_body LIKE '%op: TurnInput%' THEN 1
                    WHEN target = 'codex_core::session::turn'
                      AND feedback_log_body LIKE '%post sampling token usage%'
                      AND (
                           feedback_log_body LIKE '%model_needs_follow_up=false%'
                        OR feedback_log_body LIKE '%needs_follow_up=false%'
                      ) THEN 0
                    WHEN target = 'codex_core::session::turn'
                      AND feedback_log_body LIKE '%post sampling token usage%'
                      AND (
                           feedback_log_body LIKE '%model_needs_follow_up=true%'
                        OR feedback_log_body LIKE '%needs_follow_up=true%'
                      ) THEN 1
                    ELSE NULL
                    END AS active
                FROM logs, bounds
                WHERE id > \(cursor)
                  AND id <= bounds.max_id
                  AND thread_id IS NOT NULL
                  AND thread_id <> ''
                  AND target IN (
                      'codex_core::session::handlers',
                      'codex_core::session::turn'
                  )
                  AND (
                       feedback_log_body LIKE '%Agent loop exited%'
                    OR feedback_log_body LIKE '%op: TurnInput%'
                    OR feedback_log_body LIKE '%op: Interrupt%'
                    OR feedback_log_body LIKE '%op: Shutdown%'
                    OR feedback_log_body LIKE '%post sampling token usage%'
                  )
            )
            SELECT id, thread_id, active
            FROM events
            WHERE active IS NOT NULL
            UNION ALL
            SELECT max_id, '', -1 FROM bounds
            ORDER BY 1, 3 DESC;
            """
        } else {
            // The initial thread/list request establishes the current state.
            // Start tailing at the end instead of replaying a large old log.
            query = "SELECT COALESCE(MAX(id), 0), '', -1 FROM logs;"
        }

        let probe = Process()
        let output = Pipe()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        probe.arguments = ["-readonly", "-batch", "-noheader", "-separator", "\t", databasePath, query]
        probe.standardOutput = output
        probe.standardError = FileHandle.nullDevice

        do {
            try probe.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            probe.waitUntilExit()
            guard probe.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8)
            else { return }

            for line in text.split(whereSeparator: { $0.isNewline }) {
                let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard columns.count >= 3,
                      let rowID = Int64(columns[0]),
                      let active = Int(columns[2])
                else { continue }

                if active == -1 {
                    if let cursor, rowID < cursor {
                        logActiveTaskIDs.removeAll()
                    }
                    lastLogRowID = rowID
                    continue
                }

                let threadID = String(columns[1])
                guard !threadID.isEmpty else { continue }
                if active == 1 {
                    logActiveTaskIDs.insert(threadID)
                } else {
                    let wasActive = logActiveTaskIDs.contains(threadID)
                        || appServerActiveTaskIDs.contains(threadID)
                    logActiveTaskIDs.remove(threadID)
                    appServerActiveTaskIDs.remove(threadID)
                    if wasActive {
                        completedTaskIDs.insert(
                            "log#\(threadID)#\(rowID)"
                        )
                    }
                }
            }
            publishTaskActivityLocked()
        } catch {
            // The app-server/thread-list path remains available if sqlite3 is
            // unavailable or the local log has not been created yet.
        }
    }

    private func handleNotificationLocked(_ message: [String: Any]) {
        guard let method = message["method"] as? String else { return }
        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "account/rateLimits/updated":
            requestSnapshotLocked()

        case "turn/started":
            guard let threadID = params["threadId"] as? String else { return }
            appServerActiveTaskIDs.insert(threadID)
            publishTaskActivityLocked()

        case "turn/completed":
            guard let threadID = params["threadId"] as? String else { return }
            let turn = params["turn"] as? [String: Any]
            let status = turn?["status"] as? String
            appServerActiveTaskIDs.remove(threadID)
            guard status == nil || status == "completed" else {
                publishTaskActivityLocked()
                return
            }
            let turnID = turn?["id"] as? String ?? "completed-\(completedTaskIDs.count + 1)"
            completedTaskIDs.insert("\(threadID)#\(turnID)")
            publishTaskActivityLocked()

        case "thread/status/changed":
            guard
                let threadID = params["threadId"] as? String,
                let status = params["status"] as? [String: Any],
                let type = status["type"] as? String
            else { return }

            if type == "active" {
                appServerActiveTaskIDs.insert(threadID)
            } else {
                appServerActiveTaskIDs.remove(threadID)
            }
            publishTaskActivityLocked()

        case "thread/closed", "thread/archived":
            if let threadID = params["threadId"] as? String {
                appServerActiveTaskIDs.remove(threadID)
                publishTaskActivityLocked()
            }

        default:
            break
        }
    }

    @discardableResult
    private func sendLocked(_ object: [String: Any]) -> Bool {
        guard let handle = inputPipe?.fileHandleForWriting else {
            return false
        }
        guard var data = try? JSONSerialization.data(withJSONObject: object) else {
            return false
        }
        data.append(0x0A)

        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            publishState(.failed("与 Codex 本地服务的连接已中断。"))
            cleanupLocked(terminate: true)
            scheduleRestartLocked(after: 5)
            return false
        }
    }

    private func processTerminatedLocked() {
        guard process != nil else { return }
        cleanupLocked(terminate: false)
        guard !stopped else { return }
        publishState(.failed("Codex 本地服务已退出，正在重连…"))
        scheduleRestartLocked(after: 5)
    }

    private func cleanupLocked(terminate: Bool) {
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        if terminate, process?.isRunning == true { process?.terminate() }
        try? inputPipe?.fileHandleForWriting.close()
        try? outputPipe?.fileHandleForReading.close()
        inputPipe = nil
        outputPipe = nil
        process = nil
        initialized = false
        initializationGeneration += 1
        refreshInFlight = false
        activeRefreshRequestID = nil
        taskListInFlight = false
        activeTaskListRequestID = nil
        lastTaskListRequestAt = .distantPast
        lastLogProbeAt = .distantPast
        appServerActiveTaskIDs.removeAll()
        publishTaskActivityLocked()
    }

    private func scheduleRestartLocked(after delay: TimeInterval) {
        restartGeneration += 1
        let generation = restartGeneration
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped, generation == self.restartGeneration else { return }
            self.startLocked()
        }
    }

    private func publishSnapshot(_ snapshot: UsageSnapshot) {
        DispatchQueue.main.async { [weak self] in self?.onSnapshot?(snapshot) }
    }

    private func publishState(_ state: CodexClientState) {
        DispatchQueue.main.async { [weak self] in self?.onStateChange?(state) }
    }

    private func publishTaskActivityLocked() {
        let activeTaskIDs = appServerActiveTaskIDs.union(logActiveTaskIDs)
        let snapshot = TaskActivitySnapshot(
            activeCount: activeTaskIDs.count,
            completedCount: completedTaskIDs.count
        )
        guard snapshot != taskActivity else { return }
        taskActivity = snapshot
        DispatchQueue.main.async { [weak self] in self?.onTaskActivity?(snapshot) }
    }

    private static func codexLogDatabasePath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            home + "/.codex/logs_2.sqlite",
            home + "/.codex/logs.sqlite"
        ]
        return candidates.first(where: FileManager.default.fileExists(atPath:))
    }

    private static func errorText(in message: [String: Any]) -> String? {
        guard let error = message["error"] as? [String: Any] else { return nil }
        if let text = error["message"] as? String { return text }
        return "Codex 用量查询失败。"
    }

    private static func threadActivity(
        in message: [String: Any]
    ) -> (activeThreadIDs: Set<String>, idleThreadIDs: Set<String>)? {
        guard
            let result = message["result"] as? [String: Any],
            let rawThreads = result["data"] as? [Any]
        else { return nil }

        var activeThreadIDs = Set<String>()
        var idleThreadIDs = Set<String>()
        for rawThread in rawThreads {
            guard
                let thread = rawThread as? [String: Any],
                let id = thread["id"] as? String,
                let status = thread["status"] as? [String: Any],
                let type = status["type"] as? String
            else { continue }

            if type == "active" {
                activeThreadIDs.insert(id)
            } else if type == "idle" {
                idleThreadIDs.insert(id)
            }
        }
        return (activeThreadIDs, idleThreadIDs)
    }

    private static func resolveCodexExecutable() -> String? {
        let fileManager = FileManager.default
        let environment = ProcessInfo.processInfo.environment

        if let override = environment["CODEX_CLI_PATH"], fileManager.isExecutableFile(atPath: override) {
            return override
        }

        if let path = environment["PATH"] {
            for directory in path.split(separator: ":") {
                let candidate = String(directory) + "/codex"
                if fileManager.isExecutableFile(atPath: candidate) { return candidate }
            }
        }

        let home = fileManager.homeDirectoryForCurrentUser.path
        let fixedCandidates = [
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            home + "/.local/bin/codex",
            home + "/.bun/bin/codex",
            home + "/Library/pnpm/codex"
        ]

        if let match = fixedCandidates.first(where: fileManager.isExecutableFile(atPath:)) {
            return match
        }

        let nodeVersions = home + "/.nvm/versions/node"
        if let versions = try? fileManager.contentsOfDirectory(atPath: nodeVersions) {
            for version in versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
                let candidate = nodeVersions + "/" + version + "/bin/codex"
                if fileManager.isExecutableFile(atPath: candidate) { return candidate }
            }
        }

        return nil
    }

    /// Ensure wrapper scripts like `#!/usr/bin/env node` (common with nvm/Homebrew)
    /// can always locate `node` even when launched from Finder, Spotlight, or a
    /// minimal login-item environment whose PATH lacks version-manager shims.
    private static func processEnvironment(forExecutable executable: String) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        var directories: [String] = []
        var seen = Set<String>()

        func appendDirectory(_ path: String) {
            guard !path.isEmpty, seen.insert(path).inserted else { return }
            directories.append(path)
        }

        let executableURL = URL(fileURLWithPath: executable)
        appendDirectory(executableURL.deletingLastPathComponent().path)
        appendDirectory(executableURL.resolvingSymlinksInPath().deletingLastPathComponent().path)

        if let existingPath = environment["PATH"] {
            for component in existingPath.split(separator: ":") {
                appendDirectory(String(component))
            }
        }

        for fallback in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"] {
            appendDirectory(fallback)
        }

        environment["PATH"] = directories.joined(separator: ":")
        return environment
    }
}
