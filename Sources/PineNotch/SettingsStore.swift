import AppKit
import CryptoKit
import Foundation
import Observation

/// PineNotch 运行时本地目录与隔离配置（默认 `~/.pinenotch`，支持通过 `PINENOTCH_HOME` 重定向）
enum PineNotchPaths {
    static var supportDir: URL {
        if let custom = ProcessInfo.processInfo.environment["PINENOTCH_HOME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".pinenotch", isDirectory: true)
    }

    nonisolated static let standardDomain = "ai.songguo.pinenotch"

    /// 显式指定 PINENOTCH_HOME 时，偏好也按该目录哈希隔离到独立域，绝不读写本机默认偏好
    nonisolated static func defaultsSuiteName(home: String?) -> String? {
        guard let raw = home?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let path = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        return "\(standardDomain).isolated.\(digest)"
    }

    /// 全应用唯一的偏好入口（默认 = 标准域；隔离模式 = 独立 suite）
    nonisolated(unsafe) static let defaults: UserDefaults = {
        if let suite = defaultsSuiteName(home: ProcessInfo.processInfo.environment["PINENOTCH_HOME"]),
           let d = UserDefaults(suiteName: suite) {
            return d
        }
        return .standard
    }()

    static var isHookInstallDisabled: Bool {
        ProcessInfo.processInfo.environment["PINENOTCH_DISABLE_HOOK_INSTALL"] == "1"
    }
}

/// 轻量持久化偏好设置 + 登录自启 LaunchAgent 管理
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()
    static let launchAgentLabel = "ai.songguo.pinenotch"
    static let installedAppPath = "/Applications/PineNotch.app"

    var soundEnabled: Bool {
        didSet { defaults.set(soundEnabled, forKey: "pinenotch.soundEnabled") }
    }
    var hideInFullscreen: Bool {
        didSet {
            defaults.set(hideInFullscreen, forKey: "pinenotch.hideInFullscreen")
            NotificationCenter.default.post(name: .notchVisibilitySettingsChanged, object: nil)
        }
    }
    /// 多屏显示策略："notch" = 优先物理刘海屏，"main" = 跟随当前主屏（外接高分屏主力办公推荐）
    var displayScreenMode: String {
        didSet {
            defaults.set(displayScreenMode, forKey: "pinenotch.displayScreenMode")
            NotificationCenter.default.post(name: .notchDisplayTargetChanged, object: nil)
        }
    }
    var hoverDelaySeconds: Double {
        didSet { defaults.set(hoverDelaySeconds, forKey: "pinenotch.hoverDelaySeconds") }
    }
    var contextWarnPercent: Int {
        didSet { defaults.set(contextWarnPercent, forKey: "pinenotch.contextWarnPercent") }
    }
    var contextCriticalPercent: Int {
        didSet { defaults.set(contextCriticalPercent, forKey: "pinenotch.contextCriticalPercent") }
    }
    /// 水位跨入黄/红档时自动轻弹上下文预警弹窗
    var contextCompanionPopupEnabled: Bool {
        didSet { defaults.set(contextCompanionPopupEnabled, forKey: "pinenotch.contextCompanionPopupEnabled") }
    }
    /// 切应用/切会话时即使处于健康低水位也弹伴随卡（默认关闭，避免低水位频繁遮挡顶栏）
    var contextPopupOnHealthySwitch: Bool {
        didSet { defaults.set(contextPopupOnHealthySwitch, forKey: "pinenotch.contextPopupOnHealthySwitch") }
    }
    /// 同步展示 Orca Bots（含「需要你」待拍板）与跨天未读/多引擎会话
    var orcaShowBotsAndUnread: Bool {
        didSet { defaults.set(orcaShowBotsAndUnread, forKey: "pinenotch.orcaShowBotsAndUnread") }
    }
    /// 「待处理」中间态：看过标签页不自动消掉，直到你回复或手动点「✓ 确认」才移出待办
    var requireManualReviewConfirm: Bool {
        didSet { defaults.set(requireManualReviewConfirm, forKey: "pinenotch.requireManualReviewConfirm") }
    }
    /// 岛内点击发送执行后，确认目标输入框提交完毕即刻切回发送前正在看的应用（极速闪切归位，默认开启）
    var returnToPreviousAppAfterSend: Bool {
        didSet { defaults.set(returnToPreviousAppAfterSend, forKey: "pinenotch.returnToPreviousAppAfterSend.v2") }
    }
    /// 纯文字回复 Codex / 终端会话时，优先走官方 CLI 后台续跑或终端静默写入（0 切窗、0 剪贴板占用）
    var preferSilentBackgroundSend: Bool {
        didSet { defaults.set(preferSilentBackgroundSend, forKey: "pinenotch.preferSilentBackgroundSend") }
    }
    /// 一键「演示 / 隐私脱敏模式」：界面与交互 100% 真实运行，展示层自动脱敏真实项目名/路径/邮箱/账号
    var demoPrivacyMode: Bool {
        didSet { defaults.set(demoPrivacyMode, forKey: "pinenotch.demoPrivacyMode") }
    }
    /// 事件触发「刘海横向轻通知」：后台完成/待拍板时先横向轻弹 2.3s 提示再温柔缩回，减少遮挡顶栏
    var whisperNotificationsEnabled: Bool {
        didSet { defaults.set(whisperNotificationsEnabled, forKey: "pinenotch.whisperNotificationsEnabled") }
    }
    /// 全局盲操呼出快捷键方案："cmdShiftSpace" / "optionSpace" / "ctrlShiftSpace" / "off"
    var globalHotKeyPreset: String {
        didSet { defaults.set(globalHotKeyPreset, forKey: "pinenotch.globalHotKeyPreset") }
    }
    /// 松鼠挂件（PinePet）：倒挂在刘海下的像素松鼠；关闭后彻底隐藏并停掉动画定时器
    var petEnabled: Bool {
        didSet {
            defaults.set(petEnabled, forKey: "pinenotch.pet.enabled")
            NotificationCenter.default.post(name: .pinePetSettingsChanged, object: nil)
        }
    }
    /// 挂件尺寸："compact" = 1:1 紧凑（默认）/ "large" = 1.5× 清晰（录屏出片）
    var petScale: String {
        didSet {
            defaults.set(petScale, forKey: "pinenotch.pet.scale")
            NotificationCenter.default.post(name: .pinePetSettingsChanged, object: nil)
        }
    }
    /// 鼠标互动："full" = 可拽松果 / 戳松鼠，空白区穿透；"passthrough" = 纯视觉，绝不拦截鼠标
    var petInteraction: String {
        didSet {
            defaults.set(petInteraction, forKey: "pinenotch.pet.interaction")
            NotificationCenter.default.post(name: .pinePetSettingsChanged, object: nil)
        }
    }
    var launchAtLogin: Bool {
        didSet { applyLaunchAgent(enabled: launchAtLogin) }
    }
    /// 自动检查 GitHub Releases 新版本（启动延迟后静默检查，24 小时冷却，绝不自动覆盖）
    var autoCheckUpdates: Bool {
        didSet { defaults.set(autoCheckUpdates, forKey: UpdateCheckerKeys.autoCheckEnabled) }
    }
    /// 离桌手机推送配置（飞书 Webhook / Bark / Telegram）
    var pushChannelRaw: String {
        didSet {
            defaults.set(pushChannelRaw, forKey: "pinenotch.pushChannel")
            // 用户刚开启推送：此时才首次加载凭证
            if pushChannel != .off { ensureCredentialsLoaded() }
        }
    }
    /// 推送凭证：正式签名版存钥匙串，开源自签版存仅当前用户可读的 credentials.json（0600），绝不写 UserDefaults 明文。
    /// 冷启动不读取；推送开启、打开推送设置或真正推送时才懒加载。
    var pushEndpoint: String = "" {
        didSet { persistCredential(PushCredentialKeys.endpoint, pushEndpoint) }
    }
    var pushTelegramChatId: String = "" {
        didSet { persistCredential(PushCredentialKeys.telegramChatId, pushTelegramChatId) }
    }
    @ObservationIgnored private var credentialsLoaded = false
    @ObservationIgnored private var suppressCredentialWrite = false
    @ObservationIgnored private var credentialStoreCache: CredentialStore?

    /// 首次需要时才创建凭证库并迁移旧版 UserDefaults 明文
    private func credentialStore() -> CredentialStore {
        if let s = credentialStoreCache { return s }
        let s = CredentialBackend.makeDefault()
        PushCredentialKeys.migrateLegacy(from: defaults, to: s)
        credentialStoreCache = s
        return s
    }

    /// 把凭证读进内存（幂等）；推送开启 / 打开推送设置 / 真正推送前调用
    func ensureCredentialsLoaded() {
        guard !credentialsLoaded else { return }
        credentialsLoaded = true
        let s = credentialStore()
        suppressCredentialWrite = true
        pushEndpoint = s.read(PushCredentialKeys.endpoint) ?? ""
        pushTelegramChatId = s.read(PushCredentialKeys.telegramChatId) ?? ""
        suppressCredentialWrite = false
    }

    private func persistCredential(_ key: String, _ value: String) {
        guard !suppressCredentialWrite else { return }
        credentialStore().write(key, value: value.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    /// 离桌推送是否附带任务标题 / 命令 / 题目等详情（默认关闭：只推送脱敏后的事件类型）
    var pushIncludeDetails: Bool {
        didSet { defaults.set(pushIncludeDetails, forKey: "pinenotch.pushIncludeDetails") }
    }
    var pushAwayIdleSeconds: Int {
        didSet { defaults.set(pushAwayIdleSeconds, forKey: "pinenotch.pushAwayIdleSeconds") }
    }

    var pushChannel: PushChannelType {
        get { PushChannelType(rawValue: pushChannelRaw) ?? .off }
        set { pushChannelRaw = newValue.rawValue }
    }

    private let defaults = PineNotchPaths.defaults

    private init() {
        self.soundEnabled = defaults.object(forKey: "pinenotch.soundEnabled") == nil ? true : defaults.bool(forKey: "pinenotch.soundEnabled")
        self.hideInFullscreen = defaults.object(forKey: "pinenotch.hideInFullscreen") == nil ? true : defaults.bool(forKey: "pinenotch.hideInFullscreen")
        self.displayScreenMode = defaults.string(forKey: "pinenotch.displayScreenMode") ?? "notch"
        let savedDelay = defaults.double(forKey: "pinenotch.hoverDelaySeconds")
        self.hoverDelaySeconds = savedDelay > 0 ? savedDelay : 0.11
        let savedWarn = defaults.integer(forKey: "pinenotch.contextWarnPercent")
        self.contextWarnPercent = savedWarn > 0 ? savedWarn : 65
        let savedCrit = defaults.integer(forKey: "pinenotch.contextCriticalPercent")
        self.contextCriticalPercent = savedCrit > 0 ? savedCrit : 82
        self.contextCompanionPopupEnabled = defaults.object(forKey: "pinenotch.contextCompanionPopupEnabled") == nil ? true : defaults.bool(forKey: "pinenotch.contextCompanionPopupEnabled")
        self.contextPopupOnHealthySwitch = defaults.bool(forKey: "pinenotch.contextPopupOnHealthySwitch")
        self.orcaShowBotsAndUnread = defaults.object(forKey: "pinenotch.orcaShowBotsAndUnread") == nil ? true : defaults.bool(forKey: "pinenotch.orcaShowBotsAndUnread")
        self.requireManualReviewConfirm = defaults.object(forKey: "pinenotch.requireManualReviewConfirm") == nil ? true : defaults.bool(forKey: "pinenotch.requireManualReviewConfirm")
        self.returnToPreviousAppAfterSend = defaults.object(forKey: "pinenotch.returnToPreviousAppAfterSend.v2") == nil ? true : defaults.bool(forKey: "pinenotch.returnToPreviousAppAfterSend.v2")
        self.preferSilentBackgroundSend = defaults.object(forKey: "pinenotch.preferSilentBackgroundSend") == nil ? true : defaults.bool(forKey: "pinenotch.preferSilentBackgroundSend")
        self.demoPrivacyMode = defaults.bool(forKey: "pinenotch.demoPrivacyMode")
        self.whisperNotificationsEnabled = defaults.object(forKey: "pinenotch.whisperNotificationsEnabled") == nil ? true : defaults.bool(forKey: "pinenotch.whisperNotificationsEnabled")
        self.globalHotKeyPreset = defaults.string(forKey: "pinenotch.globalHotKeyPreset") ?? "cmdShiftSpace"
        self.petEnabled = defaults.object(forKey: "pinenotch.pet.enabled") == nil ? true : defaults.bool(forKey: "pinenotch.pet.enabled")
        let savedPetScale = defaults.string(forKey: "pinenotch.pet.scale") ?? "compact"
        self.petScale = ["compact", "large"].contains(savedPetScale) ? savedPetScale : "compact"
        let savedPetInteraction = defaults.string(forKey: "pinenotch.pet.interaction") ?? "full"
        self.petInteraction = ["full", "passthrough"].contains(savedPetInteraction) ? savedPetInteraction : "full"
        self.launchAtLogin = FileManager.default.fileExists(atPath: Self.launchAgentURL.path)
        self.autoCheckUpdates = defaults.object(forKey: UpdateCheckerKeys.autoCheckEnabled) == nil
            ? true
            : defaults.bool(forKey: UpdateCheckerKeys.autoCheckEnabled)
        self.pushChannelRaw = defaults.string(forKey: "pinenotch.pushChannel") ?? PushChannelType.off.rawValue
        self.pushIncludeDetails = defaults.bool(forKey: "pinenotch.pushIncludeDetails")
        let savedIdle = defaults.integer(forKey: "pinenotch.pushAwayIdleSeconds")
        self.pushAwayIdleSeconds = savedIdle > 0 ? savedIdle : 90
        // 冷启动零凭证 I/O：推送关闭且无旧明文时完全不碰凭证；否则推迟到首帧之后再加载，绝不阻塞窗口创建
        if pushChannel != .off || PushCredentialKeys.hasLegacy(in: defaults) {
            DispatchQueue.main.async { [weak self] in self?.ensureCredentialsLoaded() }
        }
    }

    nonisolated static func currentThresholds() -> (warn: Int, critical: Int) {
        let d = PineNotchPaths.defaults
        let w = d.integer(forKey: "pinenotch.contextWarnPercent")
        let c = d.integer(forKey: "pinenotch.contextCriticalPercent")
        return (w > 0 ? w : 65, c > 0 ? c : 82)
    }

    nonisolated static func currentOrcaShowBotsAndUnread() -> Bool {
        let d = PineNotchPaths.defaults
        return d.object(forKey: "pinenotch.orcaShowBotsAndUnread") == nil ? true : d.bool(forKey: "pinenotch.orcaShowBotsAndUnread")
    }

    func syncLaunchAtLoginStatus() {
        let actual = FileManager.default.fileExists(atPath: Self.launchAgentURL.path)
        if launchAtLogin != actual {
            launchAtLogin = actual
        }
    }

    static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    private func applyLaunchAgent(enabled: Bool) {
        let fm = FileManager.default
        let url = Self.launchAgentURL

        if !enabled {
            try? fm.removeItem(at: url)
            return
        }

        let execPath: String = {
            let appExec = "\(Self.installedAppPath)/Contents/MacOS/PineNotch"
            if fm.isExecutableFile(atPath: appExec) { return appExec }
            return Bundle.main.executablePath ?? appExec
        }()

        let plist: [String: Any] = [
            "Label": Self.launchAgentLabel,
            "ProgramArguments": [execPath],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 3,
            "ProcessType": "Interactive",
        ]

        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
