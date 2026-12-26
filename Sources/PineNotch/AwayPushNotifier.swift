import CoreGraphics
import Foundation

enum PushChannelType: String, CaseIterable, Identifiable {
    case off = "关闭"
    case feishu = "飞书 Webhook"
    case bark = "Bark"
    case telegram = "Telegram"

    var id: String { rawValue }
}

/// 离桌推送事件类型
enum AwayPushEvent: Equatable {
    case completed
    case approval
    case question
}

struct AwayPushContent: Equatable {
    let title: String
    let body: String
}

/// 离桌手机推送引擎（事件驱动，零后台轮询）：
/// - 仅在任务完成 / 等待审批 / 等待回答时触发检测
/// - 人在电脑前操作时不打扰；锁屏或键鼠空闲 >= 阈值秒数时自动推送手机
enum AwayPushNotifier {
    /// 检测当前是否处于“离桌”状态（屏幕锁定 OR 键鼠空闲 >= thresholdSeconds）
    static func isUserAway(idleThresholdSeconds: TimeInterval) -> Bool {
        if isScreenLocked() { return true }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
        // macOS 上部分事件类型需结合鼠标/键盘综合判断
        let mouseIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
        let keyIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let clickIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        let effectiveIdle = min(idle, min(mouseIdle, min(keyIdle, clickIdle)))
        return effectiveIdle >= idleThresholdSeconds
    }

    static func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let locked = dict["CGSSessionScreenIsLocked"] as? Bool { return locked }
        if let lockedNum = dict["CGSSessionScreenIsLocked"] as? NSNumber { return lockedNum.boolValue }
        return false
    }

    static let maskedBody = "详情已隐藏，请回到电脑查看"

    /// 组装外发内容：默认只发送脱敏后的事件类型；仅当用户显式开启「推送附带详情」时才带任务标题 / 命令 / 题目
    static func composeContent(
        event: AwayPushEvent,
        vendor: String,
        detailTitle: String,
        detailBody: String,
        includeDetails: Bool
    ) -> AwayPushContent {
        let head: String
        switch event {
        case .completed: head = "\(vendor) 任务已完成"
        case .approval: head = "\(vendor) 等待审批"
        case .question: head = "\(vendor) 等待你回答"
        }
        guard includeDetails else {
            return AwayPushContent(title: head, body: maskedBody)
        }
        let t = detailTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = String(detailBody.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        return AwayPushContent(title: t.isEmpty ? head : "\(head)：\(t)", body: b.isEmpty ? maskedBody : b)
    }

    /// 按需推送；`force == true` 用于设置面板里的「测试推送」按钮
    static func notifyIfNeeded(
        title: String,
        body: String,
        channel: PushChannelType,
        endpoint: String,
        telegramChatId: String,
        idleThresholdSeconds: TimeInterval,
        force: Bool = false,
        completion: (@Sendable (Bool, String) -> Void)? = nil
    ) {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard channel != .off, !trimmedEndpoint.isEmpty else {
            completion?(false, "未配置推送通道或地址")
            return
        }
        if !force && !isUserAway(idleThresholdSeconds: idleThresholdSeconds) {
            completion?(false, "当前在电脑前，已自动静默")
            return
        }

        Task.detached(priority: .utility) {
            let (ok, msg) = await send(
                channel: channel,
                endpoint: trimmedEndpoint,
                telegramChatId: telegramChatId.trimmingCharacters(in: .whitespacesAndNewlines),
                title: title,
                body: body
            )
            completion?(ok, msg)
        }
    }

    private static func send(
        channel: PushChannelType,
        endpoint: String,
        telegramChatId: String,
        title: String,
        body: String
    ) async -> (Bool, String) {
        switch channel {
        case .off:
            return (false, "推送已关闭")

        case .feishu:
            guard let url = URL(string: endpoint) else { return (false, "飞书 Webhook 地址无效") }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload: [String: Any] = [
                "msg_type": "text",
                "content": ["text": "【松果灵动岛】\(title)\n\(body)"]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            return await execute(req)

        case .bark:
            // 支持用户填 https://api.day.app/<key> 或 https://api.day.app/<key>/
            let base = endpoint.hasSuffix("/") ? String(endpoint.dropLast()) : endpoint
            guard let url = URL(string: base) else { return (false, "Bark 地址无效") }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload: [String: Any] = [
                "title": "松果灵动岛 · \(title)",
                "body": body,
                "group": "PineNotch",
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            return await execute(req)

        case .telegram:
            // endpoint 可直接填 Bot Token（如 123456:ABC...）或完整 sendMessage URL
            let urlStr: String
            if endpoint.hasPrefix("http") {
                urlStr = endpoint
            } else {
                urlStr = "https://api.telegram.org/bot\(endpoint)/sendMessage"
            }
            guard let url = URL(string: urlStr), !telegramChatId.isEmpty else {
                return (false, "请填写 Telegram Bot Token 与 Chat ID")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload: [String: Any] = [
                "chat_id": telegramChatId,
                "text": "🤖 松果灵动岛 · \(title)\n\(body)",
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            return await execute(req)
        }
    }

    private static func execute(_ req: URLRequest) async -> (Bool, String) {
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(code) {
                return (true, "推送成功 (HTTP \(code))")
            }
            return (false, "推送失败 (HTTP \(code))")
        } catch {
            return (false, "网络异常: \(error.localizedDescription)")
        }
    }
}
