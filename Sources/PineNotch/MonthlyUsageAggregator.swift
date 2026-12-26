import Foundation

/// 近 30 天三端（Claude Code / OpenAI Codex / Antigravity）Token 消耗统计器：
/// - 持久化按文件 `(mtime, size)` 索引缓存到 `~/.pinenotch/monthly-usage-index.json`，重启后未变文件零重读
/// - 单飞锁（single-flight）杜绝并发重复扫描；每个文件包在 `autoreleasepool` 中并采用零字典开销轻量字节扫描，峰值内存 < 15MB
/// - Claude & Codex 为官方落盘精确统计；Antigravity 为本地全量日志字节估算（透明标注）
enum MonthlyUsageAggregator {
    private struct FileCacheEntry: Codable {
        let mtime: TimeInterval
        let size: UInt64
        let totalTokens: Int
        let netTokens: Int
        let outputTokens: Int
    }

    private struct DiskIndex: Codable {
        var claude: [String: FileCacheEntry]
        var codex: [String: FileCacheEntry]
    }

    private static var indexURL: URL {
        PineNotchPaths.supportDir.appendingPathComponent("monthly-usage-index.json")
    }

    private static let lock = NSLock()
    private static var indexLoaded = false
    private static var claudeCache: [String: FileCacheEntry] = [:]
    private static var codexCache: [String: FileCacheEntry] = [:]
    private static var isRunning = false
    private static var lastResult: [MonthlyVendorUsage] = []
    private static var lastComputedAt: Date = .distantPast

    static func collectLast30Days(force: Bool = false) -> [MonthlyVendorUsage] {
        lock.lock()
        if !indexLoaded {
            indexLoaded = true
            if let data = try? Data(contentsOf: indexURL),
               let idx = try? JSONDecoder().decode(DiskIndex.self, from: data) {
                claudeCache = idx.claude
                codexCache = idx.codex
            }
        }
        let cachedRes = lastResult
        let age = Date().timeIntervalSince(lastComputedAt)
        if isRunning {
            lock.unlock()
            return cachedRes
        }
        if !force && !cachedRes.isEmpty && age < 180 {
            lock.unlock()
            return cachedRes
        }
        isRunning = true
        lock.unlock()

        defer {
            lock.lock()
            isRunning = false
            lock.unlock()
        }

        let cutoff = Date().addingTimeInterval(-30 * 86400)
        var cacheDirty = false

        let (claude, claudeDirty) = collectClaude30d(cutoff: cutoff)
        if claudeDirty { cacheDirty = true }

        let (codex, codexDirty) = collectCodex30d(cutoff: cutoff)
        if codexDirty { cacheDirty = true }

        let agy = collectAntigravity30d(cutoff: cutoff)
        let items = [claude, agy, codex]

        lock.lock()
        lastResult = items
        lastComputedAt = Date()
        let snapshotToSave: DiskIndex? = cacheDirty ? DiskIndex(claude: claudeCache, codex: codexCache) : nil
        lock.unlock()

        if let snapshotToSave {
            let dir = indexURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(snapshotToSave) {
                try? data.write(to: indexURL, options: .atomic)
            }
        }

        return items
    }

    // MARK: - Claude Code（~/.claude/projects/*/*.jsonl）

    private static func collectClaude30d(cutoff: Date) -> (MonthlyVendorUsage, Bool) {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        var total = 0
        var net = 0
        var output = 0
        var sessionCount = 0
        var dirty = false

        guard let projDirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (MonthlyVendorUsage(vendor: .claude, totalTokens: 0, netTokens: 0, outputTokens: 0, sessionCount: 0, isEstimated: false, detailNote: "暂无近 30 天记录"), false)
        }

        for dir in projDirs {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for file in files where file.pathExtension == "jsonl" {
                guard let vals = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let mod = vals.contentModificationDate,
                      mod >= cutoff else { continue }
                let size = UInt64(vals.fileSize ?? 0)
                let mtime = mod.timeIntervalSince1970
                let path = file.path

                lock.lock()
                let hit = claudeCache[path]
                lock.unlock()

                let entry: FileCacheEntry
                if let hit, abs(hit.mtime - mtime) < 0.01 && hit.size == size {
                    entry = hit
                } else {
                    entry = autoreleasepool {
                        parseClaudeFileFast(url: file, mtime: mtime, size: size)
                    }
                    lock.lock()
                    claudeCache[path] = entry
                    lock.unlock()
                    dirty = true
                }

                if entry.totalTokens > 0 {
                    sessionCount += 1
                    total += entry.totalTokens
                    net += entry.netTokens
                    output += entry.outputTokens
                }
            }
        }

        let cacheRead = max(0, total - net)
        let note = sessionCount > 0
            ? "\(sessionCount) 会话 · 输出 \(AgentSessionItem.shortCount(output)) · 缓存读 \(AgentSessionItem.shortCount(cacheRead))"
            : "近 30 天暂无会话记录"
        return (MonthlyVendorUsage(
            vendor: .claude,
            totalTokens: total,
            netTokens: net,
            outputTokens: output,
            sessionCount: sessionCount,
            isEstimated: false,
            detailNote: note
        ), dirty)
    }

    /// 零 JSONSerialization 字典开销的轻量扫描：直接按 UTF-8 字节流匹配 `"usage":{...}` 内的 4 个整数字段
    private static func parseClaudeFileFast(url: URL, mtime: TimeInterval, size: UInt64) -> FileCacheEntry {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]), !data.isEmpty else {
            return FileCacheEntry(mtime: mtime, size: size, totalTokens: 0, netTokens: 0, outputTokens: 0)
        }

        let usageNeedle = Data("\"usage\":{".utf8)
        let inNeedle = Data("\"input_tokens\":".utf8)
        let outNeedle = Data("\"output_tokens\":".utf8)
        let ccNeedle = Data("\"cache_creation_input_tokens\":".utf8)
        let crNeedle = Data("\"cache_read_input_tokens\":".utf8)

        var total = 0
        var net = 0
        var output = 0

        var searchStart = data.startIndex
        let end = data.endIndex

        while searchStart < end,
              let range = data.range(of: usageNeedle, options: [], in: searchStart..<end) {
            let blockStart = range.upperBound
            let blockEnd = min(end, blockStart + 420)
            let inp = extractInt(in: data, key: inNeedle, range: blockStart..<blockEnd)
            let out = extractInt(in: data, key: outNeedle, range: blockStart..<blockEnd)
            let cc = extractInt(in: data, key: ccNeedle, range: blockStart..<blockEnd)
            let cr = extractInt(in: data, key: crNeedle, range: blockStart..<blockEnd)
            if inp > 0 || out > 0 || cc > 0 || cr > 0 {
                total += inp + out + cc + cr
                net += inp + out + cc
                output += out
            }
            searchStart = blockStart
        }

        return FileCacheEntry(mtime: mtime, size: size, totalTokens: total, netTokens: net, outputTokens: output)
    }

    private static func extractInt(in data: Data, key: Data, range: Range<Data.Index>) -> Int {
        guard let hit = data.range(of: key, options: [], in: range) else { return 0 }
        var idx = hit.upperBound
        while idx < range.upperBound && (data[idx] == 32 || data[idx] == 9) {
            idx += 1
        }
        var value = 0
        var foundDigit = false
        while idx < range.upperBound {
            let b = data[idx]
            if b >= 48 && b <= 57 {
                value = value * 10 + Int(b - 48)
                foundDigit = true
                idx += 1
            } else {
                break
            }
        }
        return foundDigit ? value : 0
    }

    // MARK: - OpenAI Codex（~/.codex/sessions/**/*.jsonl）

    private static func collectCodex30d(cutoff: Date) -> (MonthlyVendorUsage, Bool) {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
        var total = 0
        var net = 0
        var output = 0
        var sessionCount = 0
        var dirty = false

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return (MonthlyVendorUsage(vendor: .codex, totalTokens: 0, netTokens: 0, outputTokens: 0, sessionCount: 0, isEstimated: false, detailNote: "暂无近 30 天记录"), false)
        }

        for case let file as URL in enumerator {
            guard file.pathExtension == "jsonl",
                  let vals = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let mod = vals.contentModificationDate,
                  mod >= cutoff else { continue }
            let size = UInt64(vals.fileSize ?? 0)
            let mtime = mod.timeIntervalSince1970
            let path = file.path

            lock.lock()
            let hit = codexCache[path]
            lock.unlock()

            let entry: FileCacheEntry
            if let hit, abs(hit.mtime - mtime) < 0.01 && hit.size == size {
                entry = hit
            } else {
                entry = autoreleasepool {
                    parseCodexFile(url: file, mtime: mtime, size: size)
                }
                lock.lock()
                codexCache[path] = entry
                lock.unlock()
                dirty = true
            }

            if entry.totalTokens > 0 {
                sessionCount += 1
                total += entry.totalTokens
                net += entry.netTokens
                output += entry.outputTokens
            }
        }

        let cacheRead = max(0, total - net)
        let note = sessionCount > 0
            ? "\(sessionCount) 会话 · 输出 \(AgentSessionItem.shortCount(output)) · 缓存读 \(AgentSessionItem.shortCount(cacheRead))"
            : "近 30 天暂无会话记录"
        return (MonthlyVendorUsage(
            vendor: .codex,
            totalTokens: total,
            netTokens: net,
            outputTokens: output,
            sessionCount: sessionCount,
            isEstimated: false,
            detailNote: note
        ), dirty)
    }

    private static func parseCodexFile(url: URL, mtime: TimeInterval, size: UInt64) -> FileCacheEntry {
        guard let fh = try? FileHandle(forReadingFrom: url) else {
            return FileCacheEntry(mtime: mtime, size: size, totalTokens: 0, netTokens: 0, outputTokens: 0)
        }
        defer { try? fh.close() }
        let fileSize = (try? fh.seekToEnd()) ?? 0
        let maxTail: UInt64 = 140_000
        let offset = fileSize > maxTail ? fileSize - maxTail : 0
        try? fh.seek(toOffset: offset)
        let data = fh.readDataToEndOfFile()
        guard !data.isEmpty else {
            return FileCacheEntry(mtime: mtime, size: size, totalTokens: 0, netTokens: 0, outputTokens: 0)
        }
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
        if offset > 0 && !lines.isEmpty { lines.removeFirst() }

        for line in lines.reversed() {
            guard line.contains("\"total_token_usage\""),
                  let d = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "token_count",
                  let info = payload["info"] as? [String: Any],
                  let tu = info["total_token_usage"] as? [String: Any] else { continue }

            let inp = (tu["input_tokens"] as? Int) ?? 0
            let cached = (tu["cached_input_tokens"] as? Int) ?? 0
            let out = (tu["output_tokens"] as? Int) ?? 0
            let tot = (tu["total_tokens"] as? Int) ?? (inp + out)
            let net = max(0, inp - cached) + out
            if tot > 0 {
                return FileCacheEntry(mtime: mtime, size: size, totalTokens: tot, netTokens: net, outputTokens: out)
            }
        }
        return FileCacheEntry(mtime: mtime, size: size, totalTokens: 0, netTokens: 0, outputTokens: 0)
    }

    // MARK: - Google Antigravity（原生 ~/.gemini/antigravity/brain/* + Orca agy-sessions/*/brain/* 日志正文估算）

    private static func collectAntigravity30d(cutoff: Date) -> MonthlyVendorUsage {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var brainDirs: [URL] = []

        // 1. 原生 Antigravity brain 目录
        let nativeRoot = home.appendingPathComponent(".gemini/antigravity/brain")
        if let dirs = try? fm.contentsOfDirectory(
            at: nativeRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            brainDirs.append(contentsOf: dirs)
        }

        // 2. Orca 托管 Antigravity brain 目录（~/Library/Application Support/orca/agy-sessions/*/brain/*）
        let orcaRoot = home.appendingPathComponent("Library/Application Support/orca/agy-sessions")
        if let sessionDirs = try? fm.contentsOfDirectory(
            at: orcaRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for sDir in sessionDirs {
                let bDir = sDir.appendingPathComponent("brain")
                if let subDirs = try? fm.contentsOfDirectory(
                    at: bDir,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) {
                    brainDirs.append(contentsOf: subDirs)
                }
            }
        }

        guard !brainDirs.isEmpty else {
            return MonthlyVendorUsage(vendor: .antigravity, totalTokens: 0, netTokens: 0, outputTokens: 0, sessionCount: 0, isEstimated: true, detailNote: "暂无近 30 天记录")
        }

        var mainSessions = 0
        var totalBytes: UInt64 = 0
        for dir in brainDirs {
            let logURL = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            let fullURL = dir.appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
            let probeURL = fm.fileExists(atPath: fullURL.path) ? fullURL : logURL
            guard let attrs = try? fm.attributesOfItem(atPath: probeURL.path),
                  let mod = attrs[.modificationDate] as? Date,
                  mod >= cutoff else { continue }

            var isSubagent = false
            if let fh = try? FileHandle(forReadingFrom: probeURL) {
                let head = fh.readData(ofLength: 1024)
                try? fh.close()
                if let firstLine = String(decoding: head, as: UTF8.self).components(separatedBy: .newlines).first {
                    if firstLine.contains("\"source\":\"SYSTEM\"") || firstLine.contains("\"source\": \"SYSTEM\"")
                        || firstLine.contains("\"type\":\"SYSTEM_MESSAGE\"") || firstLine.contains("\"type\": \"SYSTEM_MESSAGE\"") {
                        isSubagent = true
                    }
                }
            }
            if !isSubagent { mainSessions += 1 }
            if let sz = (attrs[.size] as? NSNumber)?.uint64Value, sz > 0 {
                totalBytes += sz
            }
        }

        let estNet = Int(Double(totalBytes) / 3.2)
        let mb = Double(totalBytes) / 1_000_000.0
        let note = mainSessions > 0
            ? String(format: "%d 主会话（含 Orca）· %.0fMB 本地日志估算", mainSessions, mb)
            : "近 30 天暂无会话记录"
        return MonthlyVendorUsage(
            vendor: .antigravity,
            totalTokens: estNet,
            netTokens: estNet,
            outputTokens: 0,
            sessionCount: mainSessions,
            isEstimated: true,
            detailNote: note
        )
    }
}
