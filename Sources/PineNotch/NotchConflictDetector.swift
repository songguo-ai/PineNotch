import AppKit

/// 同位冲突检测：另一款刘海 / 灵动岛类应用同时运行时，两者会叠在同一位置互相挡住点击。
/// 只用通用规则（应用名或 Bundle ID 含 notch / 灵动岛），不写死任何具体应用。
enum NotchConflictDetector {
    static let notice = "检测到另一款灵动岛同时运行，可能重叠挡住点击，建议先退出旧版后再体验松果灵动岛"

    struct AppInfo: Equatable {
        var bundleId: String?
        var name: String?
    }

    /// 纯函数：从运行中的应用里挑出疑似同位冲突的（排除自身）
    static func conflicts(in apps: [AppInfo], selfBundleId: String) -> [String] {
        var out: [String] = []
        for a in apps {
            let bid = (a.bundleId ?? "").lowercased()
            if !bid.isEmpty && bid == selfBundleId.lowercased() { continue }
            let name = a.name ?? ""
            let hit = bid.contains("notch") || name.lowercased().contains("notch") || name.contains("灵动岛")
            if hit {
                let label = name.isEmpty ? (a.bundleId ?? "") : name
                if !label.isEmpty && !out.contains(label) { out.append(label) }
            }
        }
        return out
    }

    @MainActor
    static func currentConflicts() -> [String] {
        let selfBid = Bundle.main.bundleIdentifier ?? PineNotchPaths.standardDomain
        let apps = NSWorkspace.shared.runningApplications
            .filter { !$0.isTerminated && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .map { AppInfo(bundleId: $0.bundleIdentifier, name: $0.localizedName) }
        return conflicts(in: apps, selfBundleId: selfBid)
    }
}
