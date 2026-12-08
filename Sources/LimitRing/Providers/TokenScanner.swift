import Foundation

/// 增量扫描 Claude Code / Codex 的本地 JSONL 日志，统计 5 小时 / 今日 / 7 天的 token 用量。
/// 每个文件记住已读到的偏移量，只解析新增的行。
actor TokenScanner {
    static let shared = TokenScanner()

    struct Result {
        var claude: TokenStats
        var codex: TokenStats
        var codexLimits: CodexLocalLimits?
    }

    private struct Event {
        var date: Date
        var model: String
        var tokens: TokenBucket
    }

    private struct FileState {
        var offset: UInt64 = 0
        var events: [Event] = []
        // Codex：累计值，用来算增量
        var lastTotal: TokenBucket?
        var model = "unknown"
        var limits: (raw: [String: Any], date: Date)?
        // Claude：本文件贡献的去重键
        var keys: [String] = []
    }

    private var files: [String: FileState] = [:]
    /// Claude 去重键 → 所属文件（--resume 会把历史消息复制到新文件）。
    private var claudeSeen: [String: String] = [:]

    private let retention: TimeInterval = 8 * 86_400

    func scan() -> Result {
        let now = Date()
        let cutoff = now.addingTimeInterval(-retention)

        let home = FileManager.default.home
        var claudeRoots = [home.appendingPathComponent(".claude/projects"),
                           home.appendingPathComponent(".config/claude/projects")]
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] {
            claudeRoots.insert(URL(fileURLWithPath: dir).appendingPathComponent("projects"), at: 0)
        }
        let codexRoots = [CodexProvider.codexHome.appendingPathComponent("sessions"),
                          CodexProvider.codexHome.appendingPathComponent("archived_sessions")]

        var claudeEvents: [Event] = []
        for url in jsonlFiles(in: claudeRoots, modifiedAfter: cutoff) {
            update(url.path) { state, data in self.parseClaude(data, path: url.path, into: &state) }
            claudeEvents += files[url.path]?.events ?? []
        }

        var codexEvents: [Event] = []
        var latestLimits: (raw: [String: Any], date: Date)?
        for url in jsonlFiles(in: codexRoots, modifiedAfter: cutoff) {
            update(url.path) { state, data in self.parseCodex(data, into: &state) }
            guard let state = files[url.path] else { continue }
            codexEvents += state.events
            if let l = state.limits, l.date > (latestLimits?.date ?? .distantPast) { latestLimits = l }
        }

        prune(before: cutoff)
        return Result(claude: aggregate(claudeEvents, now: now),
                      codex: aggregate(codexEvents, now: now),
                      codexLimits: latestLimits.map { CodexLocalLimits(raw: $0.raw, capturedAt: $0.date) })
    }

    // MARK: - 文件遍历与增量读取

    private func jsonlFiles(in roots: [URL], modifiedAfter cutoff: Date) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for root in roots {
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                         options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in e where url.pathExtension == "jsonl" {
                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                guard (mtime ?? .distantPast) >= cutoff, seen.insert(url.resolvingSymlinksInPath().path).inserted else { continue }
                result.append(url)
            }
        }
        return result
    }

    private func update(_ path: String, parse: (inout FileState, Data) -> Void) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        var state = files[path] ?? FileState()
        if size < state.offset { // 文件被截断或替换：从头再来
            for key in state.keys where claudeSeen[key] == path { claudeSeen[key] = nil }
            state = FileState()
        }
        guard size > state.offset, (try? handle.seek(toOffset: state.offset)) != nil else {
            files[path] = state
            return
        }
        // 分块读取（Codex 单个会话文件可达数百 MB），只处理完整的行，未写完的最后一行留到下次。
        var carry = Data()
        var processed: UInt64 = 0
        while let chunk = try? handle.read(upToCount: 16 << 20), !chunk.isEmpty {
            carry.append(chunk)
            guard let nl = carry.lastIndex(of: 0x0A) else { continue }
            let complete = Data(carry[carry.startIndex...nl])
            parse(&state, complete)
            processed += UInt64(complete.count)
            carry = Data(carry[(nl + 1)...])
        }
        state.offset += processed
        files[path] = state
    }

    /// 只解析包含关键字的行：先在整块数据里找关键字，再扩展到所在行，避免逐行 JSON 解析。
    private func lines(_ data: Data, containing needles: String...) -> [[String: Any]] {
        var ranges: [Range<Int>] = []
        for needle in needles {
            let n = Data(needle.utf8)
            var from = data.startIndex
            while from < data.endIndex, let r = data.range(of: n, in: from..<data.endIndex) {
                let start = data[data.startIndex..<r.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
                let end = data[r.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
                ranges.append(start..<end)
                from = end
            }
        }
        var lastStart = -1
        return ranges.sorted { $0.lowerBound < $1.lowerBound }.compactMap { range in
            guard range.lowerBound != lastStart else { return nil }
            lastStart = range.lowerBound
            return (try? JSONSerialization.jsonObject(with: data[range])) as? [String: Any]
        }
    }

    // MARK: - Claude Code

    private func parseClaude(_ data: Data, path: String, into state: inout FileState) {
        for obj in lines(data, containing: "\"usage\"") {
            guard let message = JSON.dict(obj["message"]), let usage = JSON.dict(message["usage"]),
                  let date = Dates.parse(obj["timestamp"]) else { continue }
            // 同一条消息会按内容块拆成多行，用 message.id + requestId 去重。
            if let id = JSON.string(message["id"]) {
                let key = id + ":" + (JSON.string(obj["requestId"]) ?? "")
                if claudeSeen[key] != nil { continue }
                claudeSeen[key] = path
                state.keys.append(key)
            }
            let bucket = TokenBucket(input: JSON.int(usage["input_tokens"]) ?? 0,
                                     output: JSON.int(usage["output_tokens"]) ?? 0,
                                     cacheRead: JSON.int(usage["cache_read_input_tokens"]) ?? 0,
                                     cacheWrite: JSON.int(usage["cache_creation_input_tokens"]) ?? 0)
            guard !bucket.isEmpty else { continue }
            let model = JSON.string(message["model"]) ?? "unknown"
            if model == "<synthetic>" { continue }
            state.events.append(Event(date: date, model: model, tokens: bucket))
        }
    }

    // MARK: - Codex

    private func parseCodex(_ data: Data, into state: inout FileState) {
        for obj in lines(data, containing: "\"token_count\"", "\"turn_context\"") {
            let payload = JSON.dict(obj["payload"])
            switch JSON.string(obj["type"]) {
            case "turn_context":
                if let model = JSON.string(payload?["model"]) { state.model = model }
            case "event_msg" where JSON.string(payload?["type"]) == "token_count":
                guard let date = Dates.parse(obj["timestamp"]) else { continue }
                if let limits = JSON.dict(payload?["rate_limits"]) { state.limits = (limits, date) }
                guard let info = JSON.dict(payload?["info"]),
                      let total = JSON.dict(info["total_token_usage"]).map(codexBucket) else { continue }
                // 累计值做差得到这一次的增量；累计值变小说明会话重置，改用 last_token_usage。
                var delta: TokenBucket
                if let prev = state.lastTotal, total.total >= prev.total {
                    delta = TokenBucket(input: total.input - prev.input, output: total.output - prev.output,
                                        cacheRead: total.cacheRead - prev.cacheRead, cacheWrite: total.cacheWrite - prev.cacheWrite)
                } else if state.lastTotal == nil {
                    delta = total
                } else {
                    delta = JSON.dict(info["last_token_usage"]).map(codexBucket) ?? TokenBucket()
                }
                state.lastTotal = total
                delta.input = max(0, delta.input); delta.output = max(0, delta.output)
                delta.cacheRead = max(0, delta.cacheRead); delta.cacheWrite = max(0, delta.cacheWrite)
                if !delta.isEmpty { state.events.append(Event(date: date, model: state.model, tokens: delta)) }
            default:
                continue
            }
        }
    }

    /// Codex 的 input_tokens 包含缓存命中部分，这里拆开避免重复计数。
    private func codexBucket(_ u: [String: Any]) -> TokenBucket {
        let input = JSON.int(u["input_tokens"]) ?? 0
        let cached = JSON.int(u["cached_input_tokens"]) ?? 0
        return TokenBucket(input: max(0, input - cached),
                           output: JSON.int(u["output_tokens"]) ?? 0,
                           cacheRead: cached,
                           cacheWrite: JSON.int(u["cache_write_input_tokens"]) ?? 0)
    }

    // MARK: - 汇总

    private func aggregate(_ events: [Event], now: Date) -> TokenStats {
        let fiveHours = now.addingTimeInterval(-18_000)
        let today = Calendar.current.startOfDay(for: now)
        let week = now.addingTimeInterval(-7 * 86_400)
        var stats = TokenStats()
        var byModel: [String: TokenBucket] = [:]
        for e in events where e.date >= week {
            stats.week += e.tokens
            byModel[e.model, default: TokenBucket()] += e.tokens
            if e.date >= today { stats.today += e.tokens }
            if e.date >= fiveHours { stats.fiveHour += e.tokens }
        }
        stats.weekByModel = byModel.map { ($0.key, $0.value) }.sorted { $0.tokens.total > $1.tokens.total }
        return stats
    }

    private func prune(before cutoff: Date) {
        for (path, var state) in files {
            if !FileManager.default.fileExists(atPath: path) {
                for key in state.keys where claudeSeen[key] == path { claudeSeen[key] = nil }
                files[path] = nil
                continue
            }
            let before = state.events.count
            state.events.removeAll { $0.date < cutoff }
            if state.events.count != before { files[path] = state }
        }
    }
}
