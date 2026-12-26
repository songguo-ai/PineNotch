import AppKit
import Foundation
import Observation

struct ClipboardEntry: Identifiable, Equatable {
    let id: String
    let text: String
    let preview: String
    let copiedAt: Date
}

/// 零功耗轻量剪贴板历史（仅比对 NSPasteboard.changeCount 整数，无变化零读取）
@MainActor
@Observable
final class ClipboardStore {
    var entries: [ClipboardEntry] = []

    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private var timer: Timer?

    func start() {
        // 启动时自动把当前剪贴板有效文本作为首条入库，避免刚打开「暂存」一片空白
        lastChangeCount = NSPasteboard.general.changeCount - 1
        pollIfChanged()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 4.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollIfChanged()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func pollIfChanged() {
        let pb = NSPasteboard.general
        let current = pb.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current

        // 跳过密码管理器常见敏感类型（如 1Password / Keychain concealed marker）
        if let types = pb.types,
           types.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            || types.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) {
            return
        }

        guard let raw = pb.string(forType: .string) else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 20_000 else { return }

        // 去重并置顶
        entries.removeAll { $0.text == raw }
        let preview = Self.makePreview(trimmed)
        let entry = ClipboardEntry(
            id: UUID().uuidString,
            text: raw,
            preview: preview,
            copiedAt: Date()
        )
        entries.insert(entry, at: 0)
        if entries.count > 8 {
            entries = Array(entries.prefix(8))
        }
    }

    func copyBack(_ entry: ClipboardEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(entry.text, forType: .string)
        lastChangeCount = pb.changeCount
        // 置顶
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
    }

    func remove(_ entry: ClipboardEntry) {
        entries.removeAll { $0.id == entry.id }
    }

    func clearAll() {
        entries.removeAll()
    }

    private static func makePreview(_ text: String) -> String {
        let oneLine = text
            .replacingOccurrences(of: "\n", with: " ↵ ")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\t", with: " ")
        if oneLine.count <= 54 { return oneLine }
        return String(oneLine.prefix(53)) + "…"
    }
}
