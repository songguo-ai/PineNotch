import Foundation
import Security

/// 推送凭据（Webhook / Bot Token / Chat ID）存取协议：
/// - 有正式 Apple TeamID 签名：系统钥匙串
/// - 开源自签 / ad-hoc 构建：`PINENOTCH_HOME/credentials.json`（目录 0700、文件 0600）
///   ad-hoc 签名每次升级 CDHash 都会变，钥匙串 ACL 会因此弹系统密码框，故不用钥匙串
/// - 单测：内存实现
protocol CredentialStore: AnyObject {
    func read(_ key: String) -> String?
    func write(_ key: String, value: String)
    func delete(_ key: String)
}

/// 系统钥匙串实现（kSecClassGenericPassword，仅本机、解锁后可读，不随 iCloud 同步；只给有 TeamID 的正式签名版用）
final class KeychainCredentialStore: CredentialStore {
    private let service: String

    init(service: String = "ai.songguo.pinenotch.push") {
        self.service = service
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    func read(_ key: String) -> String? {
        var q = baseQuery(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func write(_ key: String, value: String) {
        if value.isEmpty {
            delete(key)
            return
        }
        let data = Data(value.utf8)
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery(key) as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(key)
            add.merge(attrs) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func delete(_ key: String) {
        SecItemDelete(baseQuery(key) as CFDictionary)
    }
}

/// 仅当前用户可读写的本地凭证文件：目录强制 0700，文件原子写入并 chmod 0600
final class FileCredentialStore: CredentialStore {
    let fileURL: URL
    private var cache: [String: String]?

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    private func load() -> [String: String] {
        if let cache { return cache }
        var dict: [String: String] = [:]
        if let data = try? Data(contentsOf: fileURL),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            dict = obj
        }
        cache = dict
        return dict
    }

    func read(_ key: String) -> String? {
        let v = load()[key]
        return (v?.isEmpty == false) ? v : nil
    }

    func write(_ key: String, value: String) {
        var dict = load()
        if value.isEmpty { dict.removeValue(forKey: key) } else { dict[key] = value }
        cache = dict
        persist(dict)
    }

    func delete(_ key: String) { write(key, value: "") }

    private func persist(_ dict: [String: String]) {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        if dict.isEmpty {
            try? fm.removeItem(at: fileURL)
            return
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]) else { return }
        let tmp = dir.appendingPathComponent(".\(fileURL.lastPathComponent).tmp.\(getpid())")
        try? fm.removeItem(at: tmp)
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        chmod(tmp.path, 0o600)
        if rename(tmp.path, fileURL.path) != 0 {
            try? fm.removeItem(at: tmp)
            return
        }
        chmod(fileURL.path, 0o600)
    }
}

enum CredentialBackend: Equatable {
    case keychain
    case file

    /// 只有带有效 TeamID 的正式签名才走钥匙串
    static func choose(teamIdentifier: String?) -> CredentialBackend {
        let t = teamIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? .file : .keychain
    }

    /// 读取当前进程自身签名里的 TeamID；ad-hoc / 未签名返回 nil
    static func currentTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
        return (team?.isEmpty == false) ? team : nil
    }

    static var credentialsFileURL: URL {
        PineNotchPaths.supportDir.appendingPathComponent("credentials.json")
    }

    /// 当前构建的凭证后端（进程内只判定一次）
    static let resolved: CredentialBackend = choose(teamIdentifier: currentTeamIdentifier())

    static func makeDefault() -> CredentialStore {
        switch resolved {
        case .keychain: return KeychainCredentialStore()
        case .file: return FileCredentialStore(fileURL: credentialsFileURL)
        }
    }
}

/// 内存实现：单测与隔离验真使用，绝不落盘
final class InMemoryCredentialStore: CredentialStore {
    private(set) var storage: [String: String] = [:]

    init(_ initial: [String: String] = [:]) {
        storage = initial
    }

    func read(_ key: String) -> String? { storage[key] }
    func write(_ key: String, value: String) {
        if value.isEmpty { storage.removeValue(forKey: key) } else { storage[key] = value }
    }
    func delete(_ key: String) { storage.removeValue(forKey: key) }
}

enum PushCredentialKeys {
    static let endpoint = "pinenotch.pushEndpoint"
    static let telegramChatId = "pinenotch.pushTelegramChatId"
    static let all = [endpoint, telegramChatId]

    static func hasLegacy(in defaults: UserDefaults) -> Bool {
        all.contains { defaults.object(forKey: $0) != nil }
    }

    /// 旧版把凭据明文存在 UserDefaults：迁移进凭据库后立即清除旧值（凭据库已有值时以凭据库为准）
    static func migrateLegacy(from defaults: UserDefaults, to store: CredentialStore) {
        for key in all {
            guard let legacy = defaults.string(forKey: key) else { continue }
            let trimmed = legacy.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, (store.read(key) ?? "").isEmpty {
                store.write(key, value: trimmed)
            }
            defaults.removeObject(forKey: key)
        }
    }
}
