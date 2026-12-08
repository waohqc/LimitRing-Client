import AppKit
import Combine
import StoreKit
import WidgetKit
import SwiftUI

@MainActor
final class UsageStore: ObservableObject {
    static let shared = UsageStore()

    @Published private(set) var manualOnly = RegionPolicy.macManualOnly
    @Published private(set) var snapshots: [ProviderSnapshot] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var menuBarImage = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent",
                                                       accessibilityDescription: "LimitRing")!

    private let settings = AppSettings.shared
    private var timer: Timer?
    private var refreshRequested = false
    private var bag = Set<AnyCancellable>()
    private var lastResult: [String: ProviderSnapshot] = [:]

    private init() {
        #if APPSTORE
        // Resolve the current account before enabling any built-in integration.
        SyncStore.defaults.removeObject(forKey: RegionPolicy.macStorefrontKey)
        manualOnly = RegionPolicy.macManualOnly
        Task { await watchStorefront() }
        #endif
        // 设置变化：重排快照 / 重画菜单栏；刷新间隔变化时重建定时器。
        settings.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in self?.rebuild() }
            .store(in: &bag)
        settings.$refreshMinutes.removeDuplicates()
            .sink { [weak self] _ in self?.scheduleTimer() }
            .store(in: &bag)
        // 切换接入方式后立即重新拉取。
        settings.$providers.map { $0.mapValues(\.mode) }.removeDuplicates().dropFirst()
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { await self?.refresh() } }
            .store(in: &bag)
        // 每分钟重画一次，让倒计时和手动条目的自动重置保持最新。
        Timer.publish(every: 60, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &bag)
        // 深浅色切换时重画（彩色模式下文字颜色要跟着变）。
        DistributedNotificationCenter.default()
            .publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))
            .delay(for: .milliseconds(500), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &bag)
        // 登录账户后立即上传一次。
        NotificationCenter.default.publisher(for: .limitRingSignedIn)
            .sink { [weak self] _ in
                guard let self, !self.snapshots.isEmpty else { return }
                SyncService.shared.uploadIfEnabled(self.snapshots)
            }
            .store(in: &bag)
        Task { await refresh() }
    }

    #if APPSTORE
    private func watchStorefront() async {
        #if DEBUG
        if let code = ProcessInfo.processInfo.environment["LIMITRING_STOREFRONT"] {
            applyStorefront(code)
            return
        }
        #endif
        applyStorefront(await Storefront.current?.countryCode)
        for await storefront in Storefront.updates { applyStorefront(storefront.countryCode) }
    }

    private func applyStorefront(_ code: String?) {
        let previous = RegionPolicy.macManualOnly
        SyncStore.defaults.set(code, forKey: RegionPolicy.macStorefrontKey)
        manualOnly = RegionPolicy.macManualOnly
        guard previous != manualOnly else { return }
        lastResult = [:]
        lastRefresh = Date()
        rebuild()
        WidgetCenter.shared.reloadAllTimelines()
        Task { await refresh() }
    }
    #endif

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = TimeInterval(max(1, settings.refreshMinutes) * 60)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { await self?.refresh() }
        }
    }

    /// 弹出面板时调用：数据超过 1 分钟才重新拉取。
    func refreshIfStale() {
        guard !isRefreshing else { return }
        if let last = lastRefresh, Date().timeIntervalSince(last) < 60 { return }
        Task { await refresh() }
    }

    func refresh() async {
        // A folder grant or provider change during a fetch needs a fresh discovery pass.
        guard !isRefreshing else {
            refreshRequested = true
            return
        }
        #if DEBUG
        if Self.isDemo {
            lastResult = Self.demoResults()
            lastRefresh = Date()
            rebuild()
            return
        }
        #endif
        isRefreshing = true
        defer {
            isRefreshing = false
            if refreshRequested {
                refreshRequested = false
                Task { await refresh() }
            }
        }

        var results = await Self.fetchAll(settings: settings)

        // 刷新失败但之前有数据：保留上次结果，只附加一条提示，避免偶发网络错误把卡片清空。
        for (id, var snap) in results where snap.error != nil && snap.windows.isEmpty {
            guard let previous = lastResult[id], !previous.windows.isEmpty else { continue }
            let when = previous.updatedAt.formatted(date: .omitted, time: .shortened)
            snap.error = String(localized: "刷新失败，显示 \(when) 的数据：\(snap.error!)")
            snap.windows = previous.windows
            snap.plan = snap.plan ?? previous.plan
            snap.account = snap.account ?? previous.account
            snap.extras = previous.extras
            snap.updatedAt = previous.updatedAt
            results[id] = snap
        }
        lastResult = RegionPolicy.macManualOnly ? [:] : results
        lastRefresh = Date()
        rebuild()
        SyncService.shared.uploadIfEnabled(snapshots)
    }

    /// 拉取所有未关闭的服务商（含本地 Token 统计）；skip 用于诊断模式跳过个别服务。
    static func fetchAll(settings s: AppSettings, skip: Set<ProviderKind> = []) async -> [String: ProviderSnapshot] {
        guard !RegionPolicy.macManualOnly else { return [:] }
        let hasHomeAccess = HomeAccess.shared.isGranted
        s.detectProviders { kind in
            guard hasHomeAccess, !skip.contains(kind) else { return false }
            switch kind {
            case .claude: return ClaudeProvider.hasLocalCredentials
            case .codex: return CodexProvider.hasLocalCredentials
            case .gemini: return GeminiProvider.hasLocalCredentials
            case .grok: return GrokProvider.hasLocalCredentials
            case .antigravity: return AntigravityProvider.hasLocalConnection
            }
        }
        let on = Set(ProviderKind.allCases.filter { s.config($0).mode != .off && !skip.contains($0) })
        let scan = await TokenScanner.shared.scan(providers: on)
        var results: [String: ProviderSnapshot] = [:]

        async let codex: ProviderSnapshot? = !on.contains(.codex) ? nil
            : CodexProvider.fetch(config: s.config(.codex), manualSecret: s.manualSecret(.codex), localLimits: scan.codexLimits)
        async let grok: ProviderSnapshot? = !on.contains(.grok) ? nil
            : GrokProvider.fetch(config: s.config(.grok), manualSecret: s.manualSecret(.grok))
        async let gemini: ProviderSnapshot? = !on.contains(.gemini) ? nil
            : GeminiProvider.fetch(config: s.config(.gemini), manualSecret: s.manualSecret(.gemini))
        async let antigravity: ProviderSnapshot? = !on.contains(.antigravity) ? nil
            : AntigravityProvider.fetch(config: s.config(.antigravity))
        if on.contains(.claude) {
            var snap = await ClaudeProvider.fetch(config: s.config(.claude), manualSecret: s.manualSecret(.claude))
            snap.tokens = scan.claude
            results[snap.id] = snap
        }
        if var c = await codex {
            c.tokens = scan.codex
            results[c.id] = c
        }
        if let g = await gemini { results[g.id] = g }
        if let a = await antigravity { results[a.id] = a }
        if let g = await grok { results[g.id] = g }
        return results
    }

    /// 合并在线结果与手动条目，按设置排序并刷新菜单栏图标。
    private func rebuild() {
        let list = Self.compose(lastResult, settings: settings)
        snapshots = list
        menuBarImage = MenuBarRenderer.render(list.filter(\.showInMenuBar), settings: settings, dark: MenuBarRenderer.menuBarIsDark)
        // 内容有变化才写入并刷新小组件（每分钟的重画通常不会触发）。
        #if DEBUG
        if Self.isDemo { return }
        #endif
        if let lastRefresh { WidgetBridge.publish(list, capturedAt: lastRefresh) }
    }

    /// 在线结果按设置过滤、套用自定义名称，再追加手动条目。
    static func compose(_ results: [String: ProviderSnapshot], settings: AppSettings) -> [ProviderSnapshot] {
        if RegionPolicy.macManualOnly {
            let demo = results.values.filter { $0.kind == nil && $0.id.hasPrefix("sample-") }.sorted { $0.id < $1.id }
            return demo + settings.manualEntries.map { snapshot(for: $0) }
        }
        var list: [ProviderSnapshot] = []
        for kind in ProviderKind.allCases {
            let config = settings.config(kind)
            guard config.mode != .off, var snap = results[kind.rawValue] else { continue }
            snap.showInMenuBar = config.showInMenuBar
            let custom = config.symbol.trimmingCharacters(in: .whitespaces)
            if !custom.isEmpty { snap.symbol = String(custom.prefix(8)) }
            list.append(snap)
        }
        return list + settings.manualEntries.map { UsageStore.snapshot(for: $0) }
    }

    private static func snapshot(for entry: ManualEntry, now: Date = Date()) -> ProviderSnapshot {
        let windows = entry.windows.map { w -> UsageWindow in
            var used = w.usedPercent
            var reset: Date? = w.hasReset ? w.resetsAt : nil
            // 过了重置时间：按周期顺延并视为已清零。
            if let r = reset, r < now {
                used = 0
                if w.periodSeconds > 0 {
                    var next = r
                    while next < now { next.addTimeInterval(TimeInterval(w.periodSeconds)) }
                    reset = next
                } else {
                    reset = nil
                }
            }
            return UsageWindow(label: w.label, usedPercent: used, resetsAt: reset,
                               windowSeconds: w.periodSeconds > 0 ? w.periodSeconds : nil)
        }
        var tokens: TokenStats?
        if entry.tokensToday > 0 || entry.tokensWeek > 0 {
            tokens = TokenStats(today: TokenPeriodUsage(tokens: TokenBucket(input: entry.tokensToday)),
                                week: TokenPeriodUsage(tokens: TokenBucket(input: entry.tokensWeek)))
        }
        return ProviderSnapshot(id: entry.id.uuidString, name: entry.name,
                                symbol: String(entry.symbol.prefix(8)), kind: nil,
                                plan: entry.plan.isEmpty ? nil : entry.plan, account: nil,
                                source: String(localized: "手动录入"), windows: windows,
                                extras: entry.note.isEmpty ? [] : [entry.note], tokens: tokens,
                                updatedAt: now, showInMenuBar: entry.showInMenuBar)
    }

    #if DEBUG
    /// 仅调试：`--demo` 用内置演示数据截图，不读取本机凭据、不上传、不写小组件。
    static let isDemo = CommandLine.arguments.contains("--demo")

    #endif

    static func demoResults(now: Date = Date()) -> [String: ProviderSnapshot] {
        func w(_ label: String, _ used: Double, _ resetIn: TimeInterval, _ seconds: Int) -> UsageWindow {
            UsageWindow(label: label, usedPercent: used, resetsAt: now.addingTimeInterval(resetIn), windowSeconds: seconds)
        }
        func sampleUsage(input: Int, output: Int, model: String) -> TokenPeriodUsage {
            let bucket = TokenBucket(input: input, output: output)
            return TokenPeriodUsage(tokens: bucket, byModel: [model: bucket])
        }
        if RegionPolicy.macManualOnly {
            let list = ["A", "B", "C"].enumerated().map { index, label in
                ProviderSnapshot(id: "sample-" + label, name: String(localized: "额度") + " " + label,
                                 symbol: label, kind: nil, source: String(localized: "演示模式"),
                                 windows: [w(String(localized: "5 小时"), Double(18 + index * 15), 3780, 18_000),
                                           w(String(localized: "每周"), Double(46 + index * 12), 195_000, 604_800)],
                                 tokens: TokenStats(fiveHour: sampleUsage(input: 1200, output: 350, model: label),
                                                    today: sampleUsage(input: 5400, output: 1100, model: label),
                                                    week: sampleUsage(input: 41200, output: 8700, model: label)))
            }
            return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        }
        let list = [
            ProviderSnapshot(id: "claude", name: "Claude", symbol: "Claude", kind: .claude, plan: "Max 5x",
                             account: "alex@example.com", source: "Claude Code",
                             windows: [w(String(localized: "5 小时"), 18, 3780, 18_000), w(String(localized: "每周"), 46, 195_000, 604_800), w(String(localized: "每周 · Opus"), 71, 195_000, 604_800)],
                             tokens: TokenStats(fiveHour: sampleUsage(input: 1200, output: 350, model: "Opus"),
                                                today: sampleUsage(input: 5400, output: 1100, model: "Opus"),
                                                week: sampleUsage(input: 41200, output: 8700, model: "Opus"))),
            ProviderSnapshot(id: "codex", name: "ChatGPT / Codex", symbol: "GPT", kind: .codex, plan: CodexProvider.planName("pro"),
                             account: "alex.work@example.com", source: "Codex CLI",
                             windows: [w(String(localized: "5 小时"), 63, 9480, 18_000), w(String(localized: "每周"), 34, 414_000, 604_800)]),
            ProviderSnapshot(id: "gemini", name: "Gemini", symbol: "Gemini", kind: .gemini, plan: "Free",
                             account: "alex@example.com", source: "Gemini CLI",
                             windows: [w("Pro", 40, 32_340, 86_400), w("Flash", 12, 32_340, 86_400)]),
            ProviderSnapshot(id: "grok", name: "Grok", symbol: "Grok", kind: .grok, plan: "SuperGrok",
                             account: nil, source: "Grok CLI",
                             windows: [w(String(localized: "每周"), 86, 68_340, 604_800)]),
            ProviderSnapshot(id: "antigravity", name: "Antigravity", symbol: "Antigravity", kind: .antigravity, plan: "Pro",
                             account: "alex@example.com", source: String(localized: "自动 · Antigravity 本地服务"),
                             windows: [w("Gemini · " + String(localized: "5 小时"), 32, 12_340, 18_000),
                                       w("Claude / GPT · " + String(localized: "5 小时"), 15, 14_340, 18_000),
                                       w("Gemini · " + String(localized: "每周"), 46, 414_000, 604_800),
                                       w("Claude / GPT · " + String(localized: "每周"), 20, 414_000, 604_800)]),
        ]
        return Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
    }
}
