import Foundation
import Testing
@testable import PineNotch

@Suite("GitHub Releases 更新检测核心测试")
struct UpdateCheckerTests {

    // MARK: - Helpers

    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suite = "pinenotch.update.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, suite)
    }

    private func makeReleaseJSON(
        tag: String,
        htmlURL: String = "https://github.com/songguo-ai/PineNotch/releases/tag/v1.2.0",
        name: String? = "PineNotch Release",
        body: String? = "## 更新内容\n- 新增 GitHub Releases 轻量版本检测\n- 优化设置页交互",
        draft: Bool = false,
        prerelease: Bool = false
    ) throws -> Data {
        var obj: [String: Any] = [
            "tag_name": tag,
            "html_url": htmlURL,
            "draft": draft,
            "prerelease": prerelease,
        ]
        if let name { obj["name"] = name }
        if let body { obj["body"] = body }
        return try JSONSerialization.data(withJSONObject: obj)
    }

    private final class RequestRecorder: @unchecked Sendable {
        var requests: [URLRequest] = []
        var nextHandler: (@Sendable (URLRequest) throws -> UpdateHTTPResponse)?

        func handle(_ req: URLRequest) throws -> UpdateHTTPResponse {
            requests.append(req)
            guard let nextHandler else {
                throw URLError(.notConnectedToInternet)
            }
            return try nextHandler(req)
        }
    }

    private final class ClockBox: @unchecked Sendable {
        var current: Date
        init(_ date: Date) { self.current = date }
    }

    private final class BoolBox: @unchecked Sendable {
        var value: Bool
        init(_ value: Bool) { self.value = value }
    }

    private final class StringBox: @unchecked Sendable {
        var value: String
        init(_ value: String) { self.value = value }
    }

    // MARK: - 1. SemVer 解析与数字比较

    @Test("SemVer 严格数字比较覆盖 v/V 前缀、双位数段、缺省 patch 与同版本")
    func semVerComparisons() throws {
        let v1_10_0 = try #require(SemanticVersion("1.10.0"))
        let v1_2_0 = try #require(SemanticVersion("1.2.0"))
        #expect(v1_10_0 > v1_2_0)

        let v1_1_2 = try #require(SemanticVersion("v1.1.2"))
        let v1_1_1 = try #require(SemanticVersion("v1.1.1"))
        let plain1_1_1 = try #require(SemanticVersion("1.1.1"))
        let upper1_1_2 = try #require(SemanticVersion("V1.1.2"))
        #expect(v1_1_2 > v1_1_1)
        #expect(v1_1_1 == plain1_1_1)
        #expect(v1_1_2 == upper1_1_2)
        #expect(!(v1_1_1 > plain1_1_1))
        #expect(!(v1_1_1 < plain1_1_1))

        let short1_2 = try #require(SemanticVersion("1.2"))
        let v1_1_9 = try #require(SemanticVersion("1.1.9"))
        #expect(short1_2 > v1_1_9)
        #expect(short1_2 == v1_2_0)
        #expect(short1_2.displayTag == "v1.2.0")

        let v2_0_0 = try #require(SemanticVersion("2.0.0"))
        let v1_99_99 = try #require(SemanticVersion("1.99.99"))
        #expect(v2_0_0 > v1_99_99)
    }

    @Test("SemVer 预发布后缀、构建元数据与非法字符串安全降级不崩溃")
    func semVerPrereleaseBuildAndMalformedInputs() throws {
        let beta1 = try #require(SemanticVersion("v1.2.0-beta.1"))
        let beta2 = try #require(SemanticVersion("v1.2.0-beta.2"))
        let beta10 = try #require(SemanticVersion("v1.2.0-beta.10"))
        let stable = try #require(SemanticVersion("1.2.0"))
        let withBuild = try #require(SemanticVersion("1.2.0+build.42"))
        let nonStandard = try #require(SemanticVersion("v1.2.0rc1"))

        #expect(beta1.isPrerelease)
        #expect(beta1 < beta2)
        #expect(beta2 < beta10)
        #expect(beta10 < stable)
        #expect(nonStandard < stable)
        #expect(withBuild == stable)
        #expect(!withBuild.isPrerelease)

        let invalidSamples = [
            "",
            "   ",
            "v",
            "vv1.0.0",
            "not-a-version",
            "2026",
            "1..2",
            ".1.2",
            "1.2.",
            "1.2.3.4",
            "-1.0.0",
            "1.-2.0",
            "v1.a.0",
            "1.2.3-",
            "1.2.3+",
            "999999999999999999999999999.0.0",
        ]
        for sample in invalidSamples {
            #expect(SemanticVersion(sample) == nil, "非法版本串应返回 nil: \(sample)")
        }
    }

    // MARK: - 2. 当前版本号真源与 URL 安全白名单

    @Test("AppVersionProvider 仅认 PineNotch 自身 Bundle 与 Info.plist 回退")
    func appVersionProviderResolution() throws {
        let ownDict: [String: Any] = [
            "CFBundleIdentifier": "ai.songguo.pinenotch",
            "CFBundleShortVersionString": "1.1.2",
        ]
        #expect(AppVersionProvider.resolve(infoDictionary: ownDict) == "1.1.2")

        // 非 PineNotch 宿主（如 swiftpm-testing-helper）的版本号必须被忽略
        let foreignDict: [String: Any] = [
            "CFBundleIdentifier": "com.apple.dt.xctest",
            "CFBundleShortVersionString": "15.4",
        ]
        #expect(AppVersionProvider.resolve(infoDictionary: foreignDict) == nil)

        // CLI / 无 .app bundle 时回退读取指定 Info.plist
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pn-ver-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plistURL = dir.appendingPathComponent("Info.plist")
        let plistData = try PropertyListSerialization.data(fromPropertyList: ownDict, format: .xml, options: 0)
        try plistData.write(to: plistURL)

        #expect(AppVersionProvider.resolve(infoDictionary: foreignDict, fallbackPlistURLs: [plistURL]) == "1.1.2")
        #expect(AppVersionProvider.currentVersion(override: "2.3.4") == "2.3.4")
    }

    @Test("下载链接安全校验严格限定 https://github.com/songguo-ai/PineNotch/...")
    func releaseURLAllowlistValidation() throws {
        let validURLs = [
            "https://github.com/songguo-ai/PineNotch/releases/tag/v1.1.3",
            "https://GITHUB.COM/songguo-ai/pinenotch/releases/latest",
        ]
        for raw in validURLs {
            let url = try #require(URL(string: raw))
            #expect(GitHubReleaseParser.isAllowedReleaseURL(url), "合法仓库链接应放行: \(raw)")
        }

        let invalidURLs = [
            "http://github.com/songguo-ai/PineNotch/releases/tag/v1.1.3",
            "https://github.com.evil.com/songguo-ai/PineNotch/releases/tag/v1.1.3",
            "https://github.com/songguo-ai/PineNotch-evil/releases/tag/v1.1.3",
            "https://github.com/other-org/PineNotch/releases/tag/v1.1.3",
            "https://github.com/songguo-ai/PineNotch/../../other/repo/releases",
            "https://github.com:8443/songguo-ai/PineNotch/releases/tag/v1.1.3",
            "https://github.com/songguo-ai/PineNotch/",
            "file:///Applications/PineNotch.app",
            "javascript:alert(1)",
        ]
        for raw in invalidURLs {
            if let url = URL(string: raw) {
                #expect(!GitHubReleaseParser.isAllowedReleaseURL(url), "非法链接必须被拦截: \(raw)")
            }
        }

        // userinfo 伪装链接（使用 URLComponents 构造，避免触发邮箱正则误报）
        var userInfoComp = URLComponents()
        userInfoComp.scheme = "https"
        userInfoComp.user = "tester"
        userInfoComp.host = "github.com"
        userInfoComp.path = "/songguo-ai/PineNotch/releases/tag/v1.1.3"
        let userInfoURL = try #require(userInfoComp.url)
        #expect(!GitHubReleaseParser.isAllowedReleaseURL(userInfoURL))
    }

    // MARK: - 3. GitHub Release JSON 解析

    @Test("Release JSON 解析覆盖正常新版、draft/prerelease 过滤、非法 URL 与畸形 JSON")
    func releaseJSONParsingCases() throws {
        // 正常 Release
        let okData = try makeReleaseJSON(tag: "v1.2.0")
        let parsed = try GitHubReleaseParser.parse(data: okData)
        guard case .release(let info) = parsed else {
            Issue.record("预期解析出正式 Release")
            return
        }
        #expect(info.version == SemanticVersion(major: 1, minor: 2, patch: 0))
        #expect(info.displayTag == "v1.2.0")
        #expect(info.htmlURL.absoluteString == "https://github.com/songguo-ai/PineNotch/releases/tag/v1.2.0")
        #expect(info.notesSummary?.contains("新增 GitHub Releases 轻量版本检测") == true)

        // draft == true 跳过
        let draftData = try makeReleaseJSON(tag: "v1.2.0", draft: true)
        #expect(try GitHubReleaseParser.parse(data: draftData) == .ignoredPreOrDraft)

        // prerelease == true 跳过
        let preData = try makeReleaseJSON(tag: "v1.2.0", prerelease: true)
        #expect(try GitHubReleaseParser.parse(data: preData) == .ignoredPreOrDraft)

        // tag 自带预发布后缀即使 prerelease == false 也安全跳过
        let preTagData = try makeReleaseJSON(tag: "v1.2.0-rc.1", prerelease: false)
        #expect(try GitHubReleaseParser.parse(data: preTagData) == .ignoredPreOrDraft)

        // 非法下载 URL 拒绝
        let badURLData = try makeReleaseJSON(tag: "v1.2.0", htmlURL: "https://evil.example.com/PineNotch.dmg")
        #expect(throws: UpdateCheckError.invalidResponse) {
            try GitHubReleaseParser.parse(data: badURLData)
        }

        // 畸形 JSON 容错
        let malformedData = Data("{not-valid-json".utf8)
        #expect(throws: UpdateCheckError.invalidResponse) {
            try GitHubReleaseParser.parse(data: malformedData)
        }
    }

    // MARK: - 4. 状态机、ETag/304、限流与错误降级

    @MainActor
    @Test("正常发现新版、同版、旧版以及请求头与 ETag/304 复用")
    func checkForUpdatesHappyPathsAndETag304() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let clock = ClockBox(Date(timeIntervalSince1970: 1_700_000_000))
        let versionBox = StringBox("1.1.2")
        let recorder = RequestRecorder()

        let checker = UpdateChecker(
            defaults: defaults,
            currentVersionProvider: { versionBox.value },
            now: { clock.current },
            fetch: { try recorder.handle($0) },
            autoCheckEnabled: { true }
        )

        // 1) 200 OK 返回新版本 v1.1.3，附带 ETag
        let newData = try makeReleaseJSON(
            tag: "v1.1.3",
            htmlURL: "https://github.com/songguo-ai/PineNotch/releases/tag/v1.1.3"
        )
        recorder.nextHandler = { _ in
            UpdateHTTPResponse(statusCode: 200, data: newData, etag: "\"etag-113\"")
        }

        let r1 = await checker.checkForUpdates(manual: true)
        guard case .updateAvailable(let rel1) = r1 else {
            Issue.record("预期发现新版本 v1.1.3，实际: \(r1)")
            return
        }
        #expect(rel1.version == SemanticVersion(major: 1, minor: 1, patch: 3))
        #expect(checker.hasUnacknowledgedUpdate)
        #expect(recorder.requests.count == 1)
        #expect(recorder.requests[0].value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
        #expect(recorder.requests[0].value(forHTTPHeaderField: "User-Agent") == "PineNotch/1.1.2")
        #expect(recorder.requests[0].value(forHTTPHeaderField: "If-None-Match") == nil)

        // 2) 下次手动检查必须携带 If-None-Match，收到 304 后仍能从缓存还原 v1.1.3
        clock.current = clock.current.addingTimeInterval(600)
        recorder.nextHandler = { _ in
            UpdateHTTPResponse(statusCode: 304, data: Data(), etag: nil)
        }
        let r2 = await checker.checkForUpdates(manual: true)
        guard case .updateAvailable(let rel2) = r2 else {
            Issue.record("304 应还原缓存的新版 v1.1.3，实际: \(r2)")
            return
        }
        #expect(rel2.displayTag == "v1.1.3")
        #expect(recorder.requests[1].value(forHTTPHeaderField: "If-None-Match") == "\"etag-113\"")

        // 3) 模拟用户升级到 v1.1.3 后再收到 304：应转为已是最新版本
        versionBox.value = "1.1.3"
        let r3 = await checker.checkForUpdates(manual: true)
        #expect(r3 == .upToDate(latestVersion: SemanticVersion(major: 1, minor: 1, patch: 3)))
        #expect(!checker.hasUnacknowledgedUpdate)

        // 4) 远端返回旧版本 v1.1.1：绝不误报更新
        let oldData = try makeReleaseJSON(
            tag: "v1.1.1",
            htmlURL: "https://github.com/songguo-ai/PineNotch/releases/tag/v1.1.1"
        )
        recorder.nextHandler = { _ in
            UpdateHTTPResponse(statusCode: 200, data: oldData, etag: "\"etag-111\"")
        }
        let r4 = await checker.checkForUpdates(manual: true)
        #expect(r4 == .upToDate(latestVersion: SemanticVersion(major: 1, minor: 1, patch: 1)))
        #expect(!checker.hasUnacknowledgedUpdate)
    }

    @MainActor
    @Test("403 限流、500 服务异常与断网：自动检查静默吞错，手动检查展示简洁中文提示")
    func errorDegradationAutoVsManual() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let recorder = RequestRecorder()
        let checker = UpdateChecker(
            defaults: defaults,
            currentVersionProvider: { "1.1.2" },
            fetch: { try recorder.handle($0) },
            autoCheckEnabled: { true }
        )

        // 403 限流：自动检查静默保持 idle
        recorder.nextHandler = { _ in UpdateHTTPResponse(statusCode: 403, data: Data(), etag: nil) }
        let auto403 = await checker.checkForUpdates(manual: false)
        #expect(auto403 == .failed(.rateLimited))
        #expect(checker.status == .idle)

        // 403 限流：手动检查展示限流中文提示
        let manual403 = await checker.checkForUpdates(manual: true)
        #expect(manual403 == .failed(.rateLimited))
        #expect(checker.status == .failed(UpdateCheckError.rateLimited.userFriendlyMessage))

        // 500 服务端错误
        recorder.nextHandler = { _ in UpdateHTTPResponse(statusCode: 500, data: Data(), etag: nil) }
        let manual500 = await checker.checkForUpdates(manual: true)
        #expect(manual500 == .failed(.httpError(500)))
        if case .failed(let msg) = checker.status {
            #expect(!msg.isEmpty)
        } else {
            Issue.record("预期手动检查 500 展示失败提示")
        }

        // 断网异常：自动检查不覆盖原状态，手动检查展示网络提示
        let statusBeforeAutoNet = checker.status
        recorder.nextHandler = { _ in throw URLError(.timedOut) }
        let autoNet = await checker.checkForUpdates(manual: false)
        #expect(autoNet == .failed(.networkError))
        #expect(checker.status == statusBeforeAutoNet)

        let manualNet = await checker.checkForUpdates(manual: true)
        #expect(manualNet == .failed(.networkError))
        #expect(checker.status == .failed("暂时无法连接 GitHub，请稍后重试"))
    }

    // MARK: - 5. 冷却节流、自动开关与忽略版本

    @MainActor
    @Test("24 小时冷却节流与自动检查开关关闭跳过")
    func cooldownAndAutoSwitchPolicy() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let clock = ClockBox(Date(timeIntervalSince1970: 1_700_000_000))
        let autoOn = BoolBox(false)
        let recorder = RequestRecorder()
        let sameData = try makeReleaseJSON(
            tag: "v1.1.2",
            htmlURL: "https://github.com/songguo-ai/PineNotch/releases/tag/v1.1.2"
        )
        recorder.nextHandler = { _ in UpdateHTTPResponse(statusCode: 200, data: sameData, etag: "\"etag-112\"") }

        let checker = UpdateChecker(
            defaults: defaults,
            currentVersionProvider: { "1.1.2" },
            now: { clock.current },
            fetch: { try recorder.handle($0) },
            autoCheckEnabled: { autoOn.value }
        )

        // 自动开关关闭：自动检查直接跳过，不发网络请求
        #expect(await checker.checkForUpdates(manual: false) == .throttled)
        #expect(recorder.requests.isEmpty)

        // 自动开关关闭：手动检查不受影响，正常请求
        #expect(await checker.checkForUpdates(manual: true) == .upToDate(latestVersion: SemanticVersion(major: 1, minor: 1, patch: 2)))
        #expect(recorder.requests.count == 1)

        // 开启自动检查，但刚检查过（处于 24h 冷却期内）-> 自动检查节流
        autoOn.value = true
        clock.current = clock.current.addingTimeInterval(23 * 3600 + 59 * 60)
        #expect(await checker.checkForUpdates(manual: false) == .throttled)
        #expect(recorder.requests.count == 1)

        // 冷却期内手动检查不受冷却限制
        _ = await checker.checkForUpdates(manual: true)
        #expect(recorder.requests.count == 2)

        // 超过 24 小时后自动检查放行
        clock.current = clock.current.addingTimeInterval(24 * 3600 + 5)
        #expect(await checker.checkForUpdates(manual: false) == .upToDate(latestVersion: SemanticVersion(major: 1, minor: 1, patch: 2)))
        #expect(recorder.requests.count == 3)
    }

    @MainActor
    @Test("忽略指定版本后自动检查静默，更高版本重新唤醒，手动检查仍正常展示")
    func skipVersionBehaviorAndHigherVersionWakeup() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let clock = ClockBox(Date(timeIntervalSince1970: 1_700_000_000))
        let recorder = RequestRecorder()
        let v113Data = try makeReleaseJSON(
            tag: "v1.1.3",
            htmlURL: "https://github.com/songguo-ai/PineNotch/releases/tag/v1.1.3"
        )
        let v114Data = try makeReleaseJSON(
            tag: "v1.1.4",
            htmlURL: "https://github.com/songguo-ai/PineNotch/releases/tag/v1.1.4"
        )

        let checker = UpdateChecker(
            defaults: defaults,
            currentVersionProvider: { "1.1.2" },
            now: { clock.current },
            fetch: { try recorder.handle($0) },
            autoCheckEnabled: { true }
        )

        // 发现 v1.1.3 后用户点击「忽略此版本」
        recorder.nextHandler = { _ in UpdateHTTPResponse(statusCode: 200, data: v113Data, etag: "\"e113\"") }
        _ = await checker.checkForUpdates(manual: false)
        #expect(checker.hasUnacknowledgedUpdate)

        checker.skipCurrentAvailableUpdate()
        #expect(!checker.hasUnacknowledgedUpdate)
        #expect(checker.isVersionSkipped(SemanticVersion(major: 1, minor: 1, patch: 3)))

        // 超过 24h 后再次自动检查仍是 v1.1.3：不再提醒
        clock.current = clock.current.addingTimeInterval(25 * 3600)
        let autoSameSkipped = await checker.checkForUpdates(manual: false)
        if case .skipped(let rel) = autoSameSkipped {
            #expect(rel.displayTag == "v1.1.3")
        } else {
            Issue.record("预期自动检查静默忽略 v1.1.3，实际: \(autoSameSkipped)")
        }
        #expect(!checker.hasUnacknowledgedUpdate)

        // 但用户手动点「检查更新」仍会正常展示 v1.1.3
        let manualSkipped = await checker.checkForUpdates(manual: true)
        if case .updateAvailable(let rel) = manualSkipped {
            #expect(rel.displayTag == "v1.1.3")
        } else {
            Issue.record("预期手动检查仍展示被忽略的版本 v1.1.3，实际: \(manualSkipped)")
        }
        #expect(checker.hasUnacknowledgedUpdate)

        // 再次忽略 v1.1.3，随后远端发布更高版本 v1.1.4 -> 自动检查重新唤醒提醒
        checker.skipCurrentAvailableUpdate()
        #expect(!checker.hasUnacknowledgedUpdate)
        clock.current = clock.current.addingTimeInterval(25 * 3600)
        recorder.nextHandler = { _ in UpdateHTTPResponse(statusCode: 200, data: v114Data, etag: "\"e114\"") }
        let autoNewer = await checker.checkForUpdates(manual: false)
        if case .updateAvailable(let rel) = autoNewer {
            #expect(rel.displayTag == "v1.1.4")
        } else {
            Issue.record("预期更高版本 v1.1.4 重新唤醒提醒，实际: \(autoNewer)")
        }
        #expect(checker.hasUnacknowledgedUpdate)
    }

    @MainActor
    @Test("前往下载、复制一键升级命令与冷启动缓存恢复")
    func actionsAndColdStartCacheHydration() async throws {
        let (defaults, suite) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        var openedURL: URL?
        var copiedText: String?
        let v115Data = try makeReleaseJSON(
            tag: "v1.1.5",
            htmlURL: "https://github.com/songguo-ai/PineNotch/releases/tag/v1.1.5"
        )

        let checker = UpdateChecker(
            defaults: defaults,
            currentVersionProvider: { "1.1.2" },
            fetch: { _ in UpdateHTTPResponse(statusCode: 200, data: v115Data, etag: "\"e115\"") },
            autoCheckEnabled: { true },
            openURL: { url in
                openedURL = url
                return true
            },
            copyText: { text in
                copiedText = text
            }
        )

        _ = await checker.checkForUpdates(manual: true)
        #expect(checker.openDownloadPage() == true)
        #expect(openedURL?.absoluteString == "https://github.com/songguo-ai/PineNotch/releases/tag/v1.1.5")

        checker.copyInstallCommand()
        #expect(copiedText == "curl -fsSL https://raw.githubusercontent.com/songguo-ai/PineNotch/main/scripts/install.sh | bash")
        #expect(checker.copiedInstallCommand == true)

        // 重建实例（模拟重启）：开启自动检查时从本地缓存零网络恢复新版角标
        let restarted = UpdateChecker(
            defaults: defaults,
            currentVersionProvider: { "1.1.2" },
            fetch: { _ in Issue.record("冷启动缓存恢复不应发起网络请求"); throw URLError(.cancelled) },
            autoCheckEnabled: { true }
        )
        #expect(restarted.hasUnacknowledgedUpdate)
        #expect(restarted.availableRelease?.displayTag == "v1.1.5")

        // 若用户已升级到 v1.1.5，重启后缓存不再误报角标
        let upgraded = UpdateChecker(
            defaults: defaults,
            currentVersionProvider: { "1.1.5" },
            autoCheckEnabled: { true }
        )
        #expect(!upgraded.hasUnacknowledgedUpdate)
    }
}
