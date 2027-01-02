import Darwin
import Foundation

/// 线程安全的一次性 Socket 响应器（含客户端断连监听，彻底防止僵尸审批卡残留）
private final class OneShotSocketResponder: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var completed = false
    private var disconnectSource: DispatchSourceRead?

    init(fd: Int32) {
        self.fd = fd
    }

    /// 监听客户端 EOF / 异常断开（例如用户在应用窗口里手动回答/批准或按 Ctrl+C），含首检与 300s 绝对寿命兜底
    func watchClientDisconnect(onDisconnect: @escaping @Sendable () -> Void) {
        // 先立刻非阻塞探一次：防止在挂上 DispatchSource 前客户端就已经关闭导致漏触发 EOF
        var earlyProbe: UInt8 = 0
        let earlyN = recv(fd, &earlyProbe, 1, MSG_PEEK | MSG_DONTWAIT)
        if earlyN == 0 || (earlyN < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
            cancelAndClose()
            onDisconnect()
            return
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue.global(qos: .utility))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            var probe: UInt8 = 0
            let n = recv(self.fd, &probe, 1, MSG_PEEK | MSG_DONTWAIT)
            if n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
                self.cancelAndClose()
                onDisconnect()
            }
        }
        lock.lock()
        if completed {
            lock.unlock()
            source.cancel()
            return
        }
        disconnectSource = source
        lock.unlock()
        source.resume()

        // pinenotch-hook 客户端 socket 超时为 295s，超过 300s 必为死连接，强制自毁防僵尸卡残留
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 300) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let stillOpen = !self.completed
            self.lock.unlock()
            if stillOpen {
                self.cancelAndClose()
                onDisconnect()
            }
        }
    }

    func cancelAndClose() {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        let src = disconnectSource
        disconnectSource = nil
        lock.unlock()

        src?.cancel()
        close(fd)
    }

    func sendOnce(_ text: String) {
        lock.lock()
        guard !completed else {
            lock.unlock()
            return
        }
        completed = true
        let src = disconnectSource
        disconnectSource = nil
        lock.unlock()

        src?.cancel()
        let bytes = Array(text.utf8)
        bytes.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                _ = write(fd, base, bytes.count)
            }
        }
        close(fd)
    }
}

/// 极简本地 Unix Domain Socket 服务端（~/.pinenotch/hook.sock）
final class LocalHookServer: @unchecked Sendable {
    static var supportDir: URL { PineNotchPaths.supportDir }
    static var socketPath: String { supportDir.appendingPathComponent("hook.sock").path }
    static var bridgeScriptPath: String { supportDir.appendingPathComponent("pinenotch-hook").path }

    private var serverFD: Int32 = -1
    private var running = false
    private let acceptQueue = DispatchQueue(label: "ai.songguo.pinenotch.hookserver", qos: .userInitiated)

    var onActivity: (@Sendable (LiveHookActivity) -> Void)?
    var onApprovalRequest: (@Sendable (PendingApprovalRequest) -> Void)?
    var onQuestionRequest: (@Sendable (PendingQuestionRequest) -> Void)?
    var onPendingCancelled: (@Sendable (String) -> Void)?

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.supportDir, withIntermediateDirectories: true)
        unlink(Self.socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Self.socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            close(fd)
            return
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dest in
                for i in 0..<pathBytes.count {
                    dest[i] = pathBytes[i]
                }
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0, listen(fd, 16) == 0 else {
            close(fd)
            return
        }

        chmod(Self.socketPath, 0o600)
        serverFD = fd
        running = true

        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        running = false
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        unlink(Self.socketPath)
    }

    private func acceptLoop() {
        while running && serverFD >= 0 {
            let clientFD = accept(serverFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    private func handleClient(fd: Int32) {
        let responder = OneShotSocketResponder(fd: fd)
        // 读取首包阶段设置 2s 超时，防止异常半开连接长期阻塞工作线程
        var readTimeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &readTimeout, socklen_t(MemoryLayout<timeval>.size))

        var buffer = [UInt8](repeating: 0, count: 8192)
        var data = Data()
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n > 0 {
                data.append(buffer, count: n)
                if data.contains(0x0A) || data.count > 256_000 { break }
            } else {
                break
            }
        }

        // 首包读完后清零超时，避免干扰后续阻塞审批流的连接生命周期
        var zeroTimeout = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &zeroTimeout, socklen_t(MemoryLayout<timeval>.size))

        guard !data.isEmpty else {
            responder.cancelAndClose()
            return
        }

        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            responder.sendOnce("{}\n")
            return
        }

        let source = (obj["source"] as? String) ?? "claude"
        let vendor = AgentVendor.fromHookSource(source)
        let payload = (obj["payload"] as? [String: Any]) ?? obj
        let rawEventName = (obj["event"] as? String)
            ?? (payload["hook_event_name"] as? String)
            ?? (payload["hookEventName"] as? String)
            ?? (obj["hook_event_name"] as? String)
            ?? "PreToolUse"
        // Antigravity 的 PreInvocation 在每轮工具调用后都会再触发（invocationNum > 0），
        // 仅 invocationNum == 0 属于回合首启（0ms 亮灯），其余标记为 MidTurnInvocation 走中间态节流，防 CPU 飙升
        let invocationNum = (payload["invocationNum"] as? Int) ?? (payload["invocationNum"] as? NSNumber)?.intValue
        let eventName: String = (rawEventName == "PreInvocation" && (invocationNum ?? 0) > 0)
            ? "MidTurnInvocation"
            : rawEventName

        // 同时兼容 Claude/Codex 的 snake_case 与 Antigravity 官方 protojson 的 camelCase 字段
        let sessionId = (payload["session_id"] as? String)
            ?? (payload["sessionId"] as? String)
            ?? (payload["conversation_id"] as? String)
            ?? (payload["conversationId"] as? String)
            ?? (payload["thread_id"] as? String)
            ?? (payload["threadId"] as? String)
            ?? source
        let workspacePaths = payload["workspacePaths"] as? [String]
        let cwd = (payload["cwd"] as? String) ?? workspacePaths?.first
        let agyToolCall = payload["toolCall"] as? [String: Any]
        let toolName = (payload["tool_name"] as? String)
            ?? (payload["toolName"] as? String)
            ?? (agyToolCall?["name"] as? String)
        let toolInput = (payload["tool_input"] as? [String: Any])
            ?? (payload["toolInput"] as? [String: Any])
            ?? (agyToolCall?["args"] as? [String: Any])
        let toolSummary = Self.extractToolSummary(toolName: toolName, toolInput: toolInput, payload: payload)

        let activity = LiveHookActivity(
            sessionKey: "\(vendor.rawValue.lowercased()):\(sessionId)",
            vendor: vendor,
            cwd: cwd,
            eventName: eventName,
            toolName: toolName,
            toolSummary: toolSummary,
            timestamp: Date()
        )
        onActivity?(activity)

        // 阻塞式交互：Claude Code / Codex 的 PermissionRequest（含 AskUserQuestion 与普通工具审批）
        if (eventName == "PermissionRequest" || eventName == "AskUserQuestion") && (vendor == .claude || vendor == .codex) {
            if (toolName == "AskUserQuestion" || eventName == "AskUserQuestion"),
               let qReq = Self.buildQuestionRequest(
                vendor: vendor,
                sessionKey: activity.sessionKey,
                cwd: cwd,
                toolInput: toolInput,
                responder: responder
               ) {
                let qId = qReq.id
                responder.watchClientDisconnect { [weak self] in
                    self?.onPendingCancelled?(qId)
                }
                onQuestionRequest?(qReq)
                return
            }

            let resolvedTool = toolName ?? "Tool"
            let reqId = UUID().uuidString
            let req = PendingApprovalRequest(
                id: reqId,
                vendor: vendor,
                sessionKey: activity.sessionKey,
                cwd: cwd,
                toolName: resolvedTool,
                commandOrInput: toolSummary ?? "请求执行工具操作",
                createdAt: Date(),
                respond: { decision in
                    responder.sendOnce(Self.encodeApprovalResponse(toolName: resolvedTool, decision: decision))
                }
            )
            responder.watchClientDisconnect { [weak self] in
                self?.onPendingCancelled?(reqId)
            }
            onApprovalRequest?(req)
            return
        }

        if vendor == .antigravity && eventName == "Stop" {
            responder.sendOnce(#"{"decision":""}"# + "\n")
        } else {
            responder.sendOnce("{}\n")
        }
    }

    private static func encodeApprovalResponse(toolName: String, decision: ApprovalDecision) -> String {
        switch decision {
        case .allowOnce:
            return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"# + "\n"
        case .deny:
            return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny"}}}"# + "\n"
        case .allowAlways:
            var rule: [String: Any] = ["toolName": toolName]
            if !toolName.hasPrefix("mcp__") {
                rule["ruleContent"] = "*"
            }
            let obj: [String: Any] = [
                "hookSpecificOutput": [
                    "hookEventName": "PermissionRequest",
                    "decision": [
                        "behavior": "allow",
                        "updatedPermissions": [[
                            "type": "addRules",
                            "rules": [rule],
                            "behavior": "allow",
                            "destination": "session"
                        ]]
                    ] as [String: Any]
                ] as [String: Any]
            ]
            if let data = try? JSONSerialization.data(withJSONObject: obj),
               let str = String(data: data, encoding: .utf8) {
                return str + "\n"
            }
            return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"# + "\n"
        }
    }

    private static func buildQuestionRequest(
        vendor: AgentVendor,
        sessionKey: String,
        cwd: String?,
        toolInput: [String: Any]?,
        responder: OneShotSocketResponder
    ) -> PendingQuestionRequest? {
        guard let toolInput,
              let rawQuestions = toolInput["questions"] as? [[String: Any]],
              !rawQuestions.isEmpty else {
            return nil
        }

        let promptItems: [QuestionPromptItem] = rawQuestions.enumerated().compactMap { qIdx, qObj in
            guard let qText = qObj["question"] as? String, !qText.isEmpty else { return nil }
            let header = (qObj["header"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedHeader = (header?.isEmpty == false) ? header! : "第 \(qIdx + 1) 题"
            let multiSelect = (qObj["multiSelect"] as? Bool) ?? false
            let rawOptions = (qObj["options"] as? [[String: Any]]) ?? []
            let options: [QuestionOptionItem] = rawOptions.enumerated().compactMap { idx, opt in
                guard let label = opt["label"] as? String, !label.isEmpty else { return nil }
                return QuestionOptionItem(
                    id: "q\(qIdx)-opt-\(idx)",
                    label: label,
                    description: opt["description"] as? String
                )
            }
            return QuestionPromptItem(
                id: "q-\(qIdx)",
                header: resolvedHeader,
                questionText: qText,
                options: options,
                multiSelect: multiSelect
            )
        }
        guard !promptItems.isEmpty else { return nil }

        let originalInputData = try? JSONSerialization.data(withJSONObject: toolInput)

        return PendingQuestionRequest(
            id: UUID().uuidString,
            vendor: vendor,
            sessionKey: sessionKey,
            cwd: cwd,
            questions: promptItems,
            createdAt: Date(),
            answer: { answersByQuestionText in
                var updatedInput: [String: Any] = [:]
                if let originalInputData,
                   let parsed = try? JSONSerialization.jsonObject(with: originalInputData) as? [String: Any] {
                    updatedInput = parsed
                }
                // 严格对齐 Claude Code AskUserQuestion JSON Schema：
                // answers 字典的 key 必须是每道题完整的 `question` 原文（绝不是 header），value 为 String（多选以 ", " 拼接）
                updatedInput["answers"] = answersByQuestionText
                let obj: [String: Any] = [
                    "hookSpecificOutput": [
                        "hookEventName": "PermissionRequest",
                        "decision": [
                            "behavior": "allow",
                            "updatedInput": updatedInput
                        ] as [String: Any]
                    ] as [String: Any]
                ]
                if let data = try? JSONSerialization.data(withJSONObject: obj),
                   let str = String(data: data, encoding: .utf8) {
                    responder.sendOnce(str + "\n")
                } else {
                    responder.sendOnce("{}\n")
                }
            },
            skip: {
                // 返回空 JSON 放行给 Claude 客户端原生提问卡片作答，不再发送 deny 粗暴中止整组提问
                responder.sendOnce("{}\n")
            }
        )
    }

    private static func extractToolSummary(toolName: String?, toolInput: [String: Any]?, payload: [String: Any]) -> String? {
        if let input = toolInput ?? (payload["tool_input"] as? [String: Any]) {
            if let cmd = (input["command"] as? String) ?? (input["CommandLine"] as? String), !cmd.isEmpty {
                return cmd.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let path = (input["file_path"] as? String)
                ?? (input["path"] as? String)
                ?? (input["Path"] as? String)
                ?? (input["AbsolutePath"] as? String), !path.isEmpty {
                return URL(fileURLWithPath: path).lastPathComponent
            }
            if let pattern = (input["pattern"] as? String) ?? (input["Query"] as? String), !pattern.isEmpty {
                return pattern
            }
            if let desc = (input["description"] as? String) ?? (input["toolSummary"] as? String), !desc.isEmpty {
                return desc
            }
        }
        if let msg = (payload["message"] as? String) ?? (payload["title"] as? String), !msg.isEmpty {
            return msg.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return toolName
    }
}

/// 轻量非侵入式 Hook 安装器（安全合并 ~/.claude/settings.json 与 ~/.gemini/config/hooks.json）
enum HookBridgeInstaller {
    private static let marker = "pinenotch-hook"

    static func ensureBridgeScript() {
        let fm = FileManager.default
        try? fm.createDirectory(at: LocalHookServer.supportDir, withIntermediateDirectories: true)

        let script = """
        #!/usr/bin/env python3
        import json, os, socket, sys

        HOME_DIR = os.path.expanduser(os.environ.get("PINENOTCH_HOME") or "~/.pinenotch")
        SOCK = os.path.join(HOME_DIR, "hook.sock")
        source = "claude"
        event = ""
        args = sys.argv[1:]
        i = 0
        while i < len(args):
            if args[i] == "--source" and i + 1 < len(args):
                source = args[i + 1]; i += 2
            elif args[i] == "--event" and i + 1 < len(args):
                event = args[i + 1]; i += 2
            else:
                i += 1

        raw = ""
        try:
            raw = sys.stdin.read()
        except Exception:
            pass

        payload = {}
        if raw.strip():
            try:
                payload = json.loads(raw)
            except Exception:
                payload = {}

        if not event:
            event = payload.get("hook_event_name") or payload.get("hookEventName") or payload.get("event") or "PreToolUse"

        is_agy = source in ("google-antigravity", "antigravity", "agy")
        default_out = '{"decision":""}' if (is_agy and event == "Stop") else "{}"

        if not os.path.exists(SOCK):
            if is_agy:
                sys.stdout.write(default_out + "\\n")
            sys.exit(0)

        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            # 非阻塞事件设极短 0.35s 超时，确保绝不拖慢任何 Agent 主循环
            s.settimeout(295 if event == "PermissionRequest" else 0.35)
            s.connect(SOCK)
            msg = json.dumps({"source": source, "event": event, "payload": payload}, ensure_ascii=False) + "\\n"
            s.sendall(msg.encode("utf-8"))
            # 注意：不调用 shutdown(SHUT_WR)，保持连接半开以让服务端精准感知客户端异常断开/取消
            chunks = []
            while True:
                c = s.recv(4096)
                if not c:
                    break
                chunks.append(c)
            s.close()
            resp = b"".join(chunks).decode("utf-8", errors="ignore").strip()
            if resp and resp != "{}":
                sys.stdout.write(resp + "\\n")
            elif is_agy:
                sys.stdout.write(default_out + "\\n")
        except Exception:
            if is_agy:
                sys.stdout.write(default_out + "\\n")
        """

        let path = LocalHookServer.bridgeScriptPath
        try? script.write(toFile: path, atomically: true, encoding: .utf8)
        chmod(path, 0o755)
    }

    static func installHooks() {
        guard !PineNotchPaths.isHookInstallDisabled else { return }
        ensureBridgeScript()
        installClaudeHooks()
        installCodexHooks()
        installAntigravityHooks()
    }

    /// 安全写入 ~/.codex/hooks.json（Codex 官方嵌套钩子格式，与已有配置合并）
    private static func installCodexHooks() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        let url = dir.appendingPathComponent("hooks.json")

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = parsed
        }
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        let events: [(String, Int)] = [
            ("UserPromptSubmit", 5),
            ("PreToolUse", 5),
            ("PostToolUse", 5),
            ("Stop", 5),
        ]
        for (ev, timeout) in events {
            var arr = (hooks[ev] as? [[String: Any]]) ?? []
            arr.removeAll { entryContainsMarker($0) }
            let cmd = "\(LocalHookServer.bridgeScriptPath) --source codex --event \(ev)"
            arr.append([
                "hooks": [
                    ["type": "command", "command": cmd, "timeout": timeout]
                ]
            ])
            hooks[ev] = arr
        }
        root["hooks"] = hooks
        if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: url, options: .atomic)
        }
    }

    private static func installClaudeHooks() {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path) else { return }

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = parsed
        }
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        let events: [(String, Int)] = [
            ("UserPromptSubmit", 5),
            ("PreToolUse", 5),
            ("PostToolUse", 5),
            ("PermissionRequest", 300),
            ("Notification", 5),
            ("Stop", 5),
        ]

        for (ev, timeout) in events {
            var arr = (hooks[ev] as? [[String: Any]]) ?? []
            arr.removeAll { entryContainsMarker($0) }
            let cmd = "\(LocalHookServer.bridgeScriptPath) --source claude --event \(ev)"
            var item: [String: Any] = [
                "hooks": [
                    ["type": "command", "command": cmd, "timeout": timeout]
                ]
            ]
            if ev == "PreToolUse" || ev == "PostToolUse" || ev == "PermissionRequest" || ev == "Notification" {
                item["matcher"] = "*"
            }
            arr.append(item)
            hooks[ev] = arr
        }

        root["hooks"] = hooks
        if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: url, options: .atomic)
        }
    }

    private static func installAntigravityHooks() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config")
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        let url = dir.appendingPathComponent("hooks.json")

        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = parsed
        }

        // 严格遵循 Antigravity 官方 hooks.json 规范：
        // - PreToolUse / PostToolUse 为 Grouped 格式（matcher + hooks 包装）
        // - PreInvocation / Stop 为 Flat 格式（直接 handler 数组，禁止错套 hooks 包装）
        let block: [String: Any] = [
            "PreInvocation": [[
                "type": "command",
                "command": "\(LocalHookServer.bridgeScriptPath) --source google-antigravity --event PreInvocation",
                "timeout": 5
            ]],
            "PreToolUse": [[
                "matcher": "*",
                "hooks": [[
                    "type": "command",
                    "command": "\(LocalHookServer.bridgeScriptPath) --source google-antigravity --event PreToolUse",
                    "timeout": 5
                ]]
            ]],
            "PostToolUse": [[
                "matcher": "*",
                "hooks": [[
                    "type": "command",
                    "command": "\(LocalHookServer.bridgeScriptPath) --source google-antigravity --event PostToolUse",
                    "timeout": 5
                ]]
            ]],
            "Stop": [[
                "type": "command",
                "command": "\(LocalHookServer.bridgeScriptPath) --source google-antigravity --event Stop",
                "timeout": 5
            ]]
        ]

        root["pinenotch"] = block
        if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: url, options: .atomic)
        }
    }

    private static func entryContainsMarker(_ entry: [String: Any]) -> Bool {
        if let data = try? JSONSerialization.data(withJSONObject: entry),
           let s = String(data: data, encoding: .utf8) {
            return s.contains(marker)
        }
        return false
    }
}
