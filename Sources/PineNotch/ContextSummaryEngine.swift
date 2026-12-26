import Foundation

/// 上下文水位通用建议（压缩优先，临界或多次压缩后建议摘要交接 / 换新会话）
enum SentinelRecommendation: String, Equatable {
    case compact        // 🟡 推荐压缩上下文
    case handoff        // 🟡/🔴 建议生成交接摘要
    case switchSession  // 🔴 或压缩>=2次 → 建议带摘要换新会话

    var badgeText: String {
        switch self {
        case .compact: return "推荐压缩"
        case .handoff: return "建议交接摘要"
        case .switchSession: return "建议换新会话"
        }
    }
}

/// 通用三层智能摘要解析器 + 上下文管理指令生成器（无任何私有目录或外部依赖）
enum ContextSummaryEngine {

    // MARK: - 通用上下文交接 / 压缩 / 续接指令模板

    static func handoffPrompt() -> String {
        return """
        Please output a concise Markdown handoff summary of our current session so we can cleanly compact or continue in a fresh session:
        1. Goal & constraints
        2. Completed work (with exact file paths & verification results)
        3. Key decisions and discarded approaches
        4. Exact next concrete action
        Do not continue executing the task right now.
        """
    }

    static func compactPrompt(vendor: AgentVendor) -> String {
        guard vendor == .claude else { return "/compact" }
        return "/compact Keep: the goal, constraints, key decisions, modified files with verification results, discarded approaches, and the exact next action. Drop verbose intermediate tool outputs."
    }

    static func continueSessionPrompt(title: String, summary: String?) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSummary = (summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSummary.isEmpty {
            return """
            Continue the previous session (\(cleanTitle.isEmpty ? "current project" : cleanTitle)).
            Latest checkpoint summary:
            \(cleanSummary)

            Verify against the real files first, then proceed with the next action without re-scanning unrelated code.
            """
        }
        return "Continue our work on \(cleanTitle.isEmpty ? "this project" : cleanTitle). Check the current git status and recent changes first, then confirm the next concrete step."
    }

    /// 礼貌客套收尾短语（与 AgentCollectors.needsUserReplyDecision 共享同一真源，避免把客套误判为待选择）
    static let politeClosingPhrases: [String] = [
        "随时告诉我", "随时发我", "随时叫我", "随时找我", "随时说", "随时联系",
        "有问题随时", "有需要随时", "需要时随时", "需要的话随时", "随时可以",
        "直接报数我再微调", "let me know anytime", "feel free to"
    ]

    /// 规范化剥离尾部纯参考/同步注脚块（如 `*(详见 XXX.md)*`、`*(已同步)*`）
    private static func isTrailingReferenceFootnote(_ blockText: String) -> Bool {
        let t = blockText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 140, !t.contains("\n") else { return false }
        let unwrapped = t.trimmingCharacters(in: CharacterSet(charactersIn: "*_（）()「」 "))
        let prefixes = [
            "已同步", "已更新", "详见", "参考：", "参考:", "完整文档见", "完整路径：", "完整路径:"
        ]
        if prefixes.contains(where: { unwrapped.hasPrefix($0) }) { return true }
        if (t.hasPrefix("*(") || t.hasPrefix("（") || t.hasPrefix("("))
            && (t.hasSuffix(")*") || t.hasSuffix("）") || t.hasSuffix(")"))
            && (unwrapped.contains("详见") || unwrapped.contains(".md")) {
            return true
        }
        return false
    }

    /// 识别孤立小节标题行（用于剥离摘要末尾“光杆标题断尾”）
    private static func looksLikeOrphanHeading(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return true }
        if t.hasPrefix("本轮总结：") || t.hasPrefix("本轮总结:") || t.hasPrefix("本轮结论：") || t.hasPrefix("本轮结论:")
            || t.hasPrefix("总结：") || t.hasPrefix("总结:") || t.hasPrefix("核心结论：") || t.hasPrefix("核心结论:") {
            return t.count <= 6
        }
        if t.hasPrefix("待你选择：") || t.hasPrefix("待你选择:") || t.hasPrefix("待你确认：") || t.hasPrefix("待你确认:")
            || t.hasPrefix("待你拍板：") || t.hasPrefix("待你拍板:") {
            return t.count <= 6
        }
        let sentenceEnds: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";"]
        if let last = t.last, sentenceEnds.contains(last), t.count > 20 { return false }
        if t.range(of: #"^[一二三四五六七八九十]+[、.．]\s*\S+"#, options: .regularExpression) != nil && t.count <= 42 {
            return true
        }
        if t.range(of: #"^第[一二三四五六七八九十0-9]+[步章节项部分]\s*"#, options: .regularExpression) != nil && t.count <= 42 {
            return true
        }
        if (t.hasSuffix("：") || t.hasSuffix(":")) && t.count <= 44 {
            return true
        }
        return false
    }

    private struct NormalizedLine {
        let text: String
        let isHeading: Bool
    }

    private struct NormalizedBlock {
        let lines: [NormalizedLine]
        var text: String { lines.map(\.text).joined(separator: "\n") }
        var isHeadingOnly: Bool { lines.allSatisfy { $0.isHeading || looksLikeOrphanHeading($0.text) } }
    }

    private static func normalizeSummaryLine(_ rawLine: String) -> NormalizedLine? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty && trimmed != "---" && trimmed != "***" && trimmed != "___" else { return nil }
        if trimmed.hasPrefix("|") && trimmed.range(of: #"^\|[\s:\-\|]+\|$"#, options: .regularExpression) != nil {
            return nil
        }

        let isMarkdownHeader = trimmed.range(of: #"^#{1,6}\s+"#, options: .regularExpression) != nil
        let isPureBoldHeading = trimmed.hasPrefix("**") && trimmed.hasSuffix("**")
            && trimmed.count >= 6 && trimmed.count <= 48
            && !trimmed.dropFirst(2).dropLast(2).contains("**")
            && !trimmed.contains("：") && !trimmed.contains(":")

        var s = trimmed
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\((https?://[^)]+)\)"#, with: "$1 ($2)", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
        if s.hasPrefix("> ") { s = String(s.dropFirst(2)) }
        if s.hasPrefix("|") && s.hasSuffix("|") {
            let cols = s.dropFirst().dropLast()
                .components(separatedBy: "|")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if cols.count >= 2 {
                s = "• \(cols[0])：" + cols.dropFirst().joined(separator: " · ")
            } else if let first = cols.first {
                s = "• \(first)"
            }
        }
        s = s.trimmingCharacters(in: .whitespaces)
        guard s.count >= 2 else { return nil }
        return NormalizedLine(text: s, isHeading: isMarkdownHeader || isPureBoldHeading)
    }

    /// 提取标准化尾段收尾块（`本轮总结` / `待你选择` / `待你确认` / `待你拍板` / `当前唯一动作`）
    private static func extractStructuredClosing(from blocks: [NormalizedBlock], maxChars: Int) -> String? {
        guard !blocks.isEmpty else { return nil }
        let summaryMarkers = [
            "本轮总结：", "本轮总结:", "本轮结论：", "本轮结论:",
            "核心结论：", "核心结论:", "总结：", "总结:"
        ]
        let summaryStandaloneHeaders: Set<String> = ["本轮总结", "本轮结论", "核心结论"]
        let choiceMarkers = [
            "待你选择：", "待你选择:", "待你确认：", "待你确认:",
            "待你拍板：", "待你拍板:", "需要你选择：", "需要你选择:",
            "需要你确认：", "需要你确认:", "当前唯一动作：", "当前唯一动作:",
            "🧭 当前唯一动作"
        ]
        let choiceStandaloneHeaders: Set<String> = ["待你选择", "待你确认", "待你拍板", "需要你选择", "需要你确认", "当前唯一动作"]

        func matchKind(_ line: String) -> (isSummary: Bool, isChoice: Bool) {
            let t = line.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: #"^[•\-\*🧭✅👉\s]+"#, with: "", options: .regularExpression)
            let isSum = summaryStandaloneHeaders.contains(t) || summaryMarkers.contains { t.hasPrefix($0) }
            let isChoice = choiceStandaloneHeaders.contains(t) || choiceMarkers.contains { t.hasPrefix($0) }
            return (isSum, isChoice)
        }

        let searchStart = max(0, blocks.count - 4)
        var hitBlockIdx: Int? = nil
        var hitLineIdx: Int = 0
        var hasSummary = false
        var hasChoice = false

        for bIdx in searchStart..<blocks.count {
            for (lIdx, line) in blocks[bIdx].lines.enumerated() {
                let kind = matchKind(line.text)
                if kind.isSummary || kind.isChoice {
                    if hitBlockIdx == nil {
                        hitBlockIdx = bIdx
                        hitLineIdx = lIdx
                    }
                    if kind.isSummary { hasSummary = true }
                    if kind.isChoice { hasChoice = true }
                }
            }
        }

        guard let startB = hitBlockIdx else { return nil }
        var tailBlocks: [String] = []
        let firstSlice = blocks[startB].lines[hitLineIdx...].map(\.text).joined(separator: "\n")
        if !firstSlice.isEmpty { tailBlocks.append(firstSlice) }
        if startB + 1 < blocks.count {
            for b in blocks[(startB + 1)...] {
                tailBlocks.append(b.text)
            }
        }
        let combined = tailBlocks.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty, combined.count <= 1100 else { return nil }
        if tailBlocks.count == 1 && !combined.contains("\n") && looksLikeOrphanHeading(combined) {
            return nil
        }

        if hasChoice && !hasSummary && startB > 0 {
            if let lead = extractOpeningLeadSentence(from: blocks, maxChars: 96),
               !combined.contains(lead),
               lead.count + combined.count + 5 <= maxChars {
                return "\(lead)\n\n\(combined)"
            }
        }
        return trimCleanlyAtBoundary(combined, maxChars: maxChars, fromEnd: false)
    }

    private static func extractOpeningLeadSentence(from blocks: [NormalizedBlock], maxChars: Int) -> String? {
        for b in blocks.prefix(3) {
            for line in b.lines {
                if line.isHeading || looksLikeOrphanHeading(line.text) { continue }
                let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard t.count >= 6 else { continue }
                return trimCleanlyAtBoundary(t, maxChars: maxChars, fromEnd: false)
            }
        }
        return nil
    }

    private static func stripTrailingOrphanHeadings(_ lines: [NormalizedLine]) -> [NormalizedLine] {
        var result = lines
        while result.count > 1 {
            guard let last = result.last else { break }
            if last.text.isEmpty || last.isHeading || looksLikeOrphanHeading(last.text) {
                result.removeLast()
            } else {
                break
            }
        }
        return result
    }

    /// 智能结论优先摘要（三层优先级）：
    /// 1) 优先确定性提取标准收尾块（`本轮总结` / `待你选择` / `待你确认` / `待你拍板`），自动跳过尾部 `*(详见…)*` 注脚；
    /// 2) 启发式识别末尾待选择/行动段，组合开篇核心结论 + 完整待选尾段；
    /// 3) 纯汇报长文按行吃满 `maxChars` 预算，并自动剥离末尾孤立小标题。
    static func extractLastParagraphSummary(_ raw: String, maxChars: Int = 560) -> String {
        let strippedCode = raw.replacingOccurrences(
            of: "```[\\s\\S]*?```",
            with: "\n（含代码/配置片段，点「看全文」查看）\n",
            options: .regularExpression
        )
        let normalized = strippedCode
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let rawBlocks: [NormalizedBlock] = normalized
            .components(separatedBy: "\n\n")
            .compactMap { block -> NormalizedBlock? in
                let lines = block.components(separatedBy: .newlines).compactMap(normalizeSummaryLine)
                guard !lines.isEmpty else { return nil }
                return NormalizedBlock(lines: lines)
            }

        guard !rawBlocks.isEmpty else {
            return trimCleanlyAtBoundary(normalized, maxChars: maxChars, fromEnd: false)
        }

        var meaningfulBlocks = rawBlocks
        while meaningfulBlocks.count > 1, let last = meaningfulBlocks.last, isTrailingReferenceFootnote(last.text) {
            meaningfulBlocks.removeLast()
        }

        let fullJoined = meaningfulBlocks.map(\.text).joined(separator: "\n\n")
        if fullJoined.count <= maxChars {
            return fullJoined
        }

        if let structured = extractStructuredClosing(from: meaningfulBlocks, maxChars: maxChars) {
            return structured
        }

        let lastTwoRaw = meaningfulBlocks.suffix(2).map(\.text).joined(separator: "\n")
        var lastTwoCleaned = lastTwoRaw
        for polite in politeClosingPhrases {
            lastTwoCleaned = lastTwoCleaned.replacingOccurrences(of: polite, with: " ", options: .caseInsensitive)
        }
        let lowerTail = lastTwoCleaned.lowercased()
        let decisionMarkers = [
            "当前唯一动作", "🧭", "拍板下一步", "请拍板", "条目拍板", "拍板",
            "请确认", "请你确认", "等你确认",
            "请选择", "请你选择", "待你选择", "待你确认", "待你拍板",
            "是否需要", "是否同意", "要不要", "请回复", "等你回复", "直接回复",
            "需要你", "下一步", "选定下面", "选定以下", "请选", "点选", "回复序号",
            "贴回来", "贴给我", "发回来", "粘贴给我", "粘给我", "回执贴",
            "方案 a", "方案 b", "方案一", "方案二", "选哪", "你倾向",
            "告诉我一声", "告诉我", "如需", "若需要", "如果希望", "需要我现在帮你",
            "请告知", "？", "?"
        ]
        let hasTailDecision = decisionMarkers.contains { lowerTail.contains($0) }

        if hasTailDecision && meaningfulBlocks.count >= 2 {
            let lastBlock = meaningfulBlocks[meaningfulBlocks.count - 1]
            var tailText = lastBlock.text
            if meaningfulBlocks.count >= 3 {
                let prevBlock = meaningfulBlocks[meaningfulBlocks.count - 2]
                let lastIsListOrShort = tailText.count < 55
                    || tailText.hasPrefix("1.") || tailText.hasPrefix("1、")
                    || tailText.hasPrefix("- ") || tailText.hasPrefix("• ")
                    || tailText.hasPrefix("①")
                let prevIntroducesChoice = prevBlock.text.hasSuffix("：") || prevBlock.text.hasSuffix(":")
                    || decisionMarkers.contains { prevBlock.text.lowercased().contains($0) }
                if lastIsListOrShort && prevIntroducesChoice && prevBlock.text.count + tailText.count + 2 <= maxChars {
                    tailText = "\(prevBlock.text)\n\n\(tailText)"
                }
            }

            let lead = extractOpeningLeadSentence(from: meaningfulBlocks, maxChars: 112)
            if let lead, !tailText.contains(lead) {
                let budgetForTail = max(220, maxChars - lead.count - 6)
                let clippedTail = trimCleanlyAtBoundary(tailText, maxChars: budgetForTail, fromEnd: true)
                if clippedTail.count <= 260 {
                    return "\(lead)\n\n\(clippedTail)"
                } else {
                    return "\(clippedTail)\n\n背景：\(lead)"
                }
            }
            return trimCleanlyAtBoundary(tailText, maxChars: maxChars, fromEnd: true)
        }

        var keptLines: [NormalizedLine] = []
        var totalLen = 0
        for (bIdx, block) in meaningfulBlocks.enumerated() {
            let blockSep = keptLines.isEmpty ? 0 : 2
            let blockText = block.text
            if totalLen + blockSep + blockText.count <= maxChars {
                if !keptLines.isEmpty {
                    keptLines.append(NormalizedLine(text: "", isHeading: false))
                    totalLen += 2
                }
                keptLines.append(contentsOf: block.lines)
                totalLen += blockText.count
                if totalLen >= maxChars - 24 { break }
            } else {
                let remaining = maxChars - totalLen - blockSep
                guard remaining >= 44 || keptLines.isEmpty else { break }
                if !keptLines.isEmpty {
                    keptLines.append(NormalizedLine(text: "", isHeading: false))
                    totalLen += 2
                }
                var addedFromBlock = 0
                for line in block.lines {
                    let lineSep = addedFromBlock == 0 ? 0 : 1
                    let rem = maxChars - totalLen - lineSep
                    if rem <= 0 { break }
                    if line.text.count <= rem {
                        keptLines.append(line)
                        totalLen += lineSep + line.text.count
                        addedFromBlock += 1
                    } else if rem >= 36 && !line.isHeading {
                        let sliced = trimCleanlyAtBoundary(line.text, maxChars: rem, fromEnd: false)
                        if !sliced.isEmpty {
                            keptLines.append(NormalizedLine(text: sliced, isHeading: false))
                            totalLen += lineSep + sliced.count
                            addedFromBlock += 1
                        }
                        break
                    } else if addedFromBlock == 0 && bIdx == 0 {
                        let sliced = trimCleanlyAtBoundary(line.text, maxChars: max(40, maxChars), fromEnd: false)
                        keptLines.append(NormalizedLine(text: sliced, isHeading: false))
                        break
                    } else {
                        break
                    }
                }
                break
            }
        }

        let cleanedLines = stripTrailingOrphanHeadings(keptLines)
        let joined = cleanedLines.map(\.text).joined(separator: "\n")
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else {
            return trimCleanlyAtBoundary(fullJoined, maxChars: maxChars, fromEnd: false)
        }
        return trimCleanlyAtBoundary(joined, maxChars: maxChars, fromEnd: false)
    }

    /// 提炼 1 行精炼 AI 结论速览（供会话卡片副标题与纯汇报通知条展示）
    static func extractConciseOneLineSummary(_ raw: String, maxChars: Int = 46) -> String? {
        let stripped = raw
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        let lines = stripped.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard line.count >= 4 else { return false }
                if line == "---" || line == "***" || line.hasPrefix("|") { return false }
                if line.hasPrefix("#") && line.count <= 14 { return false }
                if isTrailingReferenceFootnote(line) { return false }
                return true
            }

        let structuredPrefixes = ["本轮总结：", "本轮总结:", "本轮结论：", "本轮结论:", "核心结论：", "核心结论:", "总结：", "总结:"]
        var preferred: String? = nil
        for line in lines.reversed().prefix(8) {
            let cleaned = line
                .replacingOccurrences(of: #"^#{1,6}\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^[>\-•*]\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let prefix = structuredPrefixes.first(where: { cleaned.hasPrefix($0) }) {
                let body = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if body.count >= 4 {
                    preferred = body
                    break
                }
            }
        }
        if preferred == nil {
            preferred = lines.first(where: {
                !looksLikeOrphanHeading($0)
                && ($0.contains("当前唯一动作") || $0.contains("已完成") || $0.contains("已就绪") || $0.contains("结论"))
            }) ?? lines.first(where: { !looksLikeOrphanHeading($0) }) ?? lines.first
        }
        guard var best = preferred else { return nil }
        best = best
            .replacingOccurrences(of: #"^#{1,6}\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^[>\-•*]\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !best.isEmpty else { return nil }
        if best.count <= maxChars { return best }
        return String(best.prefix(maxChars - 1)) + "…"
    }

    private static func trimCleanlyAtBoundary(_ text: String, maxChars: Int, fromEnd: Bool) -> String {
        guard text.count > maxChars, maxChars > 20 else { return text }
        let separators: Set<Character> = ["\n", "。", "！", "？", "；", ".", "!", "?"]
        if fromEnd {
            let slice = String(text.suffix(maxChars))
            if let cut = slice.firstIndex(where: { separators.contains($0) }),
               slice.distance(from: slice.startIndex, to: cut) < maxChars / 3 {
                let after = slice.index(after: cut)
                let cleaned = String(slice[after...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.count >= maxChars / 2 { return "…" + cleaned }
            }
            return "…" + slice.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            let slice = String(text.prefix(maxChars))
            if let cut = slice.lastIndex(where: { separators.contains($0) }),
               slice.distance(from: slice.startIndex, to: cut) > maxChars / 2 {
                return String(slice[...cut]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return slice.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
    }

    /// 按模型名推断真实上下文上限（Gemini 3/4/2.5 与 Claude 1M 均为 1,000,000）
    static func inferContextWindow(vendor: AgentVendor, model: String?, usedTokens: Int = 0) -> Int {
        let lower = (model ?? "").lowercased()
        switch vendor {
        case .antigravity:
            if lower.contains("200k") { return 200_000 }
            if lower.contains("128k") { return 128_000 }
            if lower.isEmpty || lower.contains("gemini") || lower.contains("neon") || lower.contains("carbon") || lower.contains("hydrogen") || lower.contains("1m") {
                return 1_000_000
            }
            return 1_000_000
        case .claude:
            if usedTokens > 200_000 || lower.contains("opus-5") || lower.contains("opus-4-6") || lower.contains("sonnet-5") || lower.contains("sonnet-4-6") || lower.contains("1m") {
                return 1_000_000
            }
            return 200_000
        case .codex:
            if lower.contains("1m") { return 1_000_000 }
            if usedTokens > 400_000 { return 1_000_000 }
            return 400_000
        }
    }
}
