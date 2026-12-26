import AppKit
import Foundation
import Observation

struct ShelfFileItem: Identifiable, Equatable {
    let id: String
    let url: URL
    let name: String
    let sizeText: String
    let addedAt: Date
}

/// 零后台功耗刘海文件暂存架：
/// - 仅在用户拖入文件时记录引用路径，不复制大文件、不轮询磁盘
/// - 支持从刘海直接拖出到企业微信、微信、浏览器、编辑器等任意 App
@MainActor
@Observable
final class ShelfStore {
    var items: [ShelfFileItem] = []

    private static var persistURL: URL {
        PineNotchPaths.supportDir.appendingPathComponent("shelf.json")
    }

    init() {
        loadPersisted()
    }

    func add(urls: [URL]) {
        let fm = FileManager.default
        for url in urls {
            guard fm.fileExists(atPath: url.path) else { continue }
            if items.contains(where: { $0.url.path == url.path }) { continue }
            let sizeText = Self.formattedSize(for: url)
            let item = ShelfFileItem(
                id: url.path,
                url: url,
                name: url.lastPathComponent,
                sizeText: sizeText,
                addedAt: Date()
            )
            items.insert(item, at: 0)
        }
        if items.count > 16 {
            items = Array(items.prefix(16))
        }
        savePersisted()
    }

    func remove(_ item: ShelfFileItem) {
        items.removeAll { $0.id == item.id }
        savePersisted()
    }

    func clearAll() {
        items.removeAll()
        savePersisted()
    }

    func pruneMissing() {
        let fm = FileManager.default
        let before = items.count
        items.removeAll { !fm.fileExists(atPath: $0.url.path) }
        if items.count != before { savePersisted() }
    }

    private func savePersisted() {
        let paths = items.map(\.url.path)
        let dir = Self.persistURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(paths) {
            try? data.write(to: Self.persistURL, options: .atomic)
        }
    }

    private func loadPersisted() {
        guard let data = try? Data(contentsOf: Self.persistURL),
              let paths = try? JSONDecoder().decode([String].self, from: data) else { return }
        let fm = FileManager.default
        items = paths.compactMap { p in
            guard fm.fileExists(atPath: p) else { return nil }
            let url = URL(fileURLWithPath: p)
            return ShelfFileItem(
                id: p,
                url: url,
                name: url.lastPathComponent,
                sizeText: Self.formattedSize(for: url),
                addedAt: Date()
            )
        }
    }

    func revealInFinder(_ item: ShelfFileItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func copyFileToPasteboard(_ item: ShelfFileItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([item.url as NSURL])
    }

    private static func formattedSize(for url: URL) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return "" }
        if (attrs[.type] as? FileAttributeType) == .typeDirectory { return "文件夹" }
        guard let bytes = attrs[.size] as? Int64 else { return "" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
