import Foundation
import Testing
@testable import PineNotch

@Suite("P0-1 录屏脱敏展示守卫")
struct PrivacyGuardTests {
    private let samples = [
        "/Users/alice/Projects/secret-app/Sources/Keys.swift",
        "rm -rf /Users/alice/Library && curl https://internal.example.com/x",
        "请把报价发到 alice.private@example.com 并抄送 bob@sub.example.org",
        "选项：直接合并到 main 并发布内部版本",
        "gh" + "p_" + String(repeating: "A1", count: 18),
    ]

    @Test func sensitiveBodiesNeverLeak() {
        for raw in samples {
            let out = PrivacyMasker.guardSensitive(raw, enabled: true)
            #expect(out == PrivacyMasker.sensitivePlaceholder)
            #expect(!out.contains("/Users/"))
            #expect(!out.contains("@"))
            #expect(!out.contains("rm -rf"))
            #expect(PrivacyMasker.guardSensitive(raw, enabled: false) == raw)
        }
    }

    @Test func optionsAndHeadersNeverLeak() {
        for (i, raw) in samples.enumerated() {
            let label = PrivacyMasker.guardOptionLabel(raw, index: i, enabled: true)
            #expect(label == "选项 \(i + 1)")
            #expect(PrivacyMasker.guardOptionDescription(raw, enabled: true) == nil)
            let header = PrivacyMasker.guardQuestionHeader(raw, index: i, enabled: true)
            #expect(!header.contains(raw))
        }
    }

    @Test func pathsAndToastsNeverLeakUserOrEmail() {
        let p = PrivacyMasker.guardPath("/Users/alice/Projects/secret-app/main.swift", enabled: true) ?? ""
        #expect(!p.contains("alice"))
        #expect(!p.contains("secret-app"))
        let t = PrivacyMasker.maskToast("已复制 /Users/alice/x.txt 给 alice@example.com", enabled: true)
        #expect(!t.contains("alice"))

        let longTitle = String(repeating: "非常私密的客户合同审阅与内部财务定价策略复盘", count: 14) // > 240 字
        let longToast = PrivacyMasker.maskToast("已切回 Orca 工作区，「\(longTitle)」标签页已关闭，请在右侧「智能体会话历史」中重新打开", enabled: true)
        #expect(!longToast.contains("客户合同"))
        #expect(!longToast.contains("内部财务"))
        #expect(longToast.contains("「智能体会话历史」"))

        // 单字标题与带嵌套引号的标题同样必须完整脱敏
        let singleChar = PrivacyMasker.maskToast("已切回 Orca，请在左侧栏点选「秘」", enabled: true)
        #expect(!singleChar.contains("「秘」"))
        let nestedRaw = OrcaBridge.sanitizeTitleForQuotedHint("内部「甲方」底价")
        let nestedToast = PrivacyMasker.maskToast("已切回 Orca 工作区，若标签页未切到位请点击顶栏「\(nestedRaw)」", enabled: true)
        #expect(!nestedToast.contains("甲方"))
        #expect(!nestedToast.contains("底价"))
        let pinToast = PrivacyMasker.maskToast("已钉入「待处理」：「甲方报价草案」", enabled: true)
        #expect(pinToast.contains("「待处理」"))
        #expect(!pinToast.contains("甲方报价"))
    }

    @Test func blindApprovalAndAnswerBlocked() {
        #expect(PrivacyMasker.allowsInlineApproval(privacyEnabled: true) == false)
        #expect(PrivacyMasker.allowsInlineAnswer(privacyEnabled: true) == false)
        #expect(PrivacyMasker.allowsInlineApproval(privacyEnabled: false))
        #expect(PrivacyMasker.blindApprovalBlockedNotice.contains("拦截盲批"))
    }
}

@Suite("P1-6 离桌推送脱敏与凭据存储")
struct AwayPushPrivacyTests {
    @Test func defaultSendsOnlyEventType() {
        let c = AwayPushNotifier.composeContent(
            event: .approval, vendor: "Claude",
            detailTitle: "Bash", detailBody: "cat /Users/alice/.ssh/id_rsa",
            includeDetails: false
        )
        #expect(c.title == "Claude 等待审批")
        #expect(c.body == AwayPushNotifier.maskedBody)
        #expect(!c.title.contains("Bash"))
        #expect(!c.body.contains("/Users/"))

        let q = AwayPushNotifier.composeContent(event: .question, vendor: "Codex", detailTitle: "", detailBody: "发给 carol@example.net 吗", includeDetails: false)
        #expect(!q.body.contains("@"))
        let d = AwayPushNotifier.composeContent(event: .completed, vendor: "Claude", detailTitle: "secret-app", detailBody: "done", includeDetails: false)
        #expect(!d.title.contains("secret-app"))
    }

    @Test func optInIncludesDetails() {
        let c = AwayPushNotifier.composeContent(event: .completed, vendor: "Claude", detailTitle: "demo", detailBody: "已完成", includeDetails: true)
        #expect(c.title.contains("demo"))
        #expect(c.body == "已完成")
    }

    @Test func legacyCredentialsMigratedAndCleared() throws {
        let suite = "pinenotch.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://hooks.example.com/abc", forKey: PushCredentialKeys.endpoint)
        defaults.set("12345", forKey: PushCredentialKeys.telegramChatId)
        let store = InMemoryCredentialStore()
        PushCredentialKeys.migrateLegacy(from: defaults, to: store)
        #expect(store.read(PushCredentialKeys.endpoint) == "https://hooks.example.com/abc")
        #expect(store.read(PushCredentialKeys.telegramChatId) == "12345")
        #expect(defaults.string(forKey: PushCredentialKeys.endpoint) == nil)
        #expect(defaults.string(forKey: PushCredentialKeys.telegramChatId) == nil)
    }

    @Test func existingKeychainValueWinsAndLegacyStillCleared() throws {
        let suite = "pinenotch.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("old", forKey: PushCredentialKeys.endpoint)
        let store = InMemoryCredentialStore([PushCredentialKeys.endpoint: "new"])
        PushCredentialKeys.migrateLegacy(from: defaults, to: store)
        #expect(store.read(PushCredentialKeys.endpoint) == "new")
        #expect(defaults.string(forKey: PushCredentialKeys.endpoint) == nil)
        store.write(PushCredentialKeys.endpoint, value: "")
        #expect(store.read(PushCredentialKeys.endpoint) == nil)
    }
}

@Suite("P2-1 统一显隐协调")
struct VisibilityPolicyTests {
    private func inputs(hide: Bool = true, menuBar: Bool = true, blocking: Bool = false, pet: Bool = true) -> NotchVisibilityInputs {
        NotchVisibilityInputs(hideInFullscreen: hide, menuBarVisible: menuBar, hasBlockingInteraction: blocking, petEnabled: pet)
    }

    @Test func fullscreenHidesPanelAndPetTogether() {
        let d = NotchVisibilityPolicy.decide(.spaceChange, inputs: inputs(menuBar: false), sleeping: false)
        #expect(d.panelShown == false)
        #expect(d.petShown == false)
        #expect(d.petHardReset)
    }

    @Test func blockingInteractionKeepsPanelInFullscreen() {
        let d = NotchVisibilityPolicy.decide(.spaceChange, inputs: inputs(menuBar: false, blocking: true), sleeping: false)
        #expect(d.panelShown)
        #expect(d.petShown)
    }

    @Test func sleepHidesPetButNotPanelDecision() {
        let d = NotchVisibilityPolicy.decide(.sleep, inputs: inputs(), sleeping: true)
        #expect(d.panelShown)
        #expect(d.petShown == false)
    }

    @Test func screenWakeLaunchRebuildGeometry() {
        for e in [NotchVisibilityEvent.launch, .screenChange, .wake] {
            #expect(NotchVisibilityPolicy.decide(e, inputs: inputs(), sleeping: false).rebuildGeometry)
        }
        for e in [NotchVisibilityEvent.spaceChange, .settingsChange, .panelOrdered, .sleep] {
            #expect(!NotchVisibilityPolicy.decide(e, inputs: inputs(), sleeping: false).rebuildGeometry)
        }
    }

    @Test func petDisabledNeverShown() {
        let d = NotchVisibilityPolicy.decide(.settingsChange, inputs: inputs(pet: false), sleeping: false)
        #expect(d.panelShown && !d.petShown && !d.petHardReset)
    }

    @Test func hideSettingOffAlwaysShowsPanel() {
        let d = NotchVisibilityPolicy.decide(.settingsChange, inputs: inputs(hide: false, menuBar: false), sleeping: false)
        #expect(d.panelShown && d.petShown)
    }
}

@Suite("R2 第 2 轮复测收口")
struct RoundTwoFixTests {
    @Test func maskedApprovalHeaderHidesToolName() {
        let masked = PrivacyMasker.approvalHeader(vendor: "Claude", toolName: "mcp__internal_billing__export", enabled: true)
        #expect(masked == "Claude 请求批准")
        #expect(!masked.contains("mcp__"))
        let plain = PrivacyMasker.approvalHeader(vendor: "Claude", toolName: "Bash", enabled: false)
        #expect(plain.contains("Bash"))
    }

    @Test func maskedSubtitleHidesToolName() {
        let s = PrivacyMasker.maskSubtitle("正在调用 mcp__internal_crm__lookup…", seed: "x", enabled: true)
        #expect(s == "正在调用工具…")
        #expect(!s.contains("mcp__"))
    }

    @MainActor @Test func storeBlocksBlindAnswerWhenMasked() {
        // 只构造不 start()：不起 hook 服务与轮询；路径重定向到临时目录，绝不读写真实 ~/.pinenotch
        setenv("PINENOTCH_HOME", FileManager.default.temporaryDirectory.appendingPathComponent("pn-store-\(UUID().uuidString)").path, 1)
        let store = NotchStore()
        let old = store.settings.demoPrivacyMode
        defer { store.settings.demoPrivacyMode = old }
        store.settings.demoPrivacyMode = true
        final class Box: @unchecked Sendable { var answered = false }
        let box = Box()
        let q = PendingQuestionRequest(
            id: "test-q-\(UUID().uuidString)", vendor: .claude, sessionKey: "claude:test", cwd: nil,
            questions: [QuestionPromptItem(id: "1", header: "发送", questionText: "发吗", options: [], multiSelect: false)],
            createdAt: Date(), answer: { _ in box.answered = true }, skip: {}
        )
        store.pendingQuestions = [q]
        store.answerQuestion(q, answers: ["发吗": "发"])
        #expect(box.answered == false)
        #expect(store.pendingQuestions.contains { $0.id == q.id })
    }

    @Test func backendChoiceFollowsTeamIdentifier() {
        #expect(CredentialBackend.choose(teamIdentifier: nil) == .file)
        #expect(CredentialBackend.choose(teamIdentifier: "  ") == .file)
        #expect(CredentialBackend.choose(teamIdentifier: "ABCDE12345") == .keychain)
        // 注：测试宿主进程由 Apple 签名（有 TeamID），故此处不断言当前进程；ad-hoc 构建走文件在真机隔离启动中验证
    }

    @Test func fileStorePermissionsAndPersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pn-cred-\(UUID().uuidString)/home")
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
        let url = dir.appendingPathComponent("credentials.json")
        let a = FileCredentialStore(fileURL: url)
        #expect(a.read(PushCredentialKeys.endpoint) == nil)
        a.write(PushCredentialKeys.endpoint, value: "https://hooks.example.com/abc")
        a.write(PushCredentialKeys.telegramChatId, value: "42")

        let fileMode = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
        let dirMode = try #require(try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber).intValue
        #expect(fileMode & 0o777 == 0o600)
        #expect(dirMode & 0o777 == 0o700)

        // 模拟重启：新实例从磁盘读回
        let b = FileCredentialStore(fileURL: url)
        #expect(b.read(PushCredentialKeys.endpoint) == "https://hooks.example.com/abc")
        #expect(b.read(PushCredentialKeys.telegramChatId) == "42")

        // 无临时文件残留
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains(".tmp.") }
        #expect(leftovers.isEmpty)

        b.write(PushCredentialKeys.endpoint, value: "")
        b.delete(PushCredentialKeys.telegramChatId)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func legacyMigratesIntoFileStoreAndClears() throws {
        let suite = "pinenotch.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("https://hooks.example.com/legacy", forKey: PushCredentialKeys.endpoint)
        #expect(PushCredentialKeys.hasLegacy(in: defaults))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pn-cred-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("credentials.json")
        PushCredentialKeys.migrateLegacy(from: defaults, to: FileCredentialStore(fileURL: url))
        #expect(!PushCredentialKeys.hasLegacy(in: defaults))
        #expect(FileCredentialStore(fileURL: url).read(PushCredentialKeys.endpoint) == "https://hooks.example.com/legacy")
    }
}

@Suite("隔离试玩与同位冲突")
struct IsolationAndConflictTests {
    @Test func homeIsolatesDefaultsDomain() throws {
        #expect(PineNotchPaths.defaultsSuiteName(home: nil) == nil)
        #expect(PineNotchPaths.defaultsSuiteName(home: "  ") == nil)
        let a = try #require(PineNotchPaths.defaultsSuiteName(home: "/tmp/pn-a/home"))
        let b = try #require(PineNotchPaths.defaultsSuiteName(home: "/tmp/pn-b/home"))
        #expect(a.hasPrefix("ai.songguo.pinenotch.isolated."))
        #expect(a != PineNotchPaths.standardDomain && a != b)
        #expect(a == PineNotchPaths.defaultsSuiteName(home: "/tmp/pn-a/home/"), "同一目录哈希稳定")

        // 写进隔离域的值绝不出现在默认域
        let suite = try #require(UserDefaults(suiteName: a))
        defer { suite.removePersistentDomain(forName: a) }
        let key = "pinenotch.test.isolation.\(UUID().uuidString)"
        suite.set(true, forKey: key)
        #expect(suite.bool(forKey: key))
        #expect(UserDefaults(suiteName: PineNotchPaths.standardDomain)?.object(forKey: key) == nil)
        // 全新隔离域：脱敏关、尺寸默认紧凑
        #expect(suite.object(forKey: "pinenotch.demoPrivacyMode") == nil)
        #expect(suite.object(forKey: "pinenotch.pet.scale") == nil)
    }

    @Test func conflictDetectorUsesGenericRule() {
        typealias A = NotchConflictDetector.AppInfo
        let apps = [
            A(bundleId: "ai.songguo.pinenotch", name: "松果灵动岛"),
            A(bundleId: "com.example.othernotch", name: "Other Notch"),
            A(bundleId: "com.example.editor", name: "Editor"),
            A(bundleId: nil, name: "某某灵动岛"),
        ]
        let found = NotchConflictDetector.conflicts(in: apps, selfBundleId: "ai.songguo.pinenotch")
        #expect(found == ["Other Notch", "某某灵动岛"])
        #expect(NotchConflictDetector.conflicts(in: [A(bundleId: "com.example.editor", name: "Editor")], selfBundleId: "ai.songguo.pinenotch").isEmpty)
    }
}
