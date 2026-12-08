import AppIntents
import SwiftUI
import WidgetKit

@main
struct LimitRingWidgetBundle: WidgetBundle {
    var body: some Widget {
        SingleProviderWidget()
        OverviewWidget()
    }
}

// MARK: - 配置：服务和 Mac（从最近一次同步的数据里动态列出，包括手动条目）

struct ProviderEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "服务"
    static let defaultQuery = ProviderQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation {
        let title = RegionPolicy.macManualOnly && id != "auto" && !id.hasPrefix("manual-") ? String(localized: "额度") : name
        return DisplayRepresentation(title: "\(title)")
    }
}

struct ProviderQuery: EntityQuery {
    /// 还没有同步数据时也能先选这几个内置服务。
    private static let builtIn = [("claude", "Claude"), ("codex", "GPT"), ("gemini", "Gemini"), ("grok", "Grok")]

    static func all() -> [ProviderEntity] {
        var seen = Set<String>(), list: [ProviderUsage] = []
        for d in SyncStore.loadCache()?.response.devices ?? [] {
            for p in d.providers where seen.insert(p.id).inserted { list.append(p) }
        }
        let hidden = SyncStore.hiddenProviders
        SyncStore.hiddenProviders = []
        let ordered = SyncStore.arrange(list)
        SyncStore.hiddenProviders = hidden
        // 中国大陆版不预置第三方服务，只列出已同步的服务。
        let presets = RegionPolicy.isChinaStorefront ? [] : builtIn
        return ordered.map { ProviderEntity(id: $0.id, name: $0.name) }
            + presets.filter { !seen.contains($0.0) }.map { ProviderEntity(id: $0.0, name: $0.1) }
    }

    func entities(for identifiers: [String]) async throws -> [ProviderEntity] {
        let all = Self.all()
        return identifiers.map { id in all.first { $0.id == id } ?? ProviderEntity(id: id, name: RegionPolicy.macManualOnly ? String(localized: "额度") : id) }
    }

    func suggestedEntities() async throws -> [ProviderEntity] { Self.all() }
}

/// 单个服务小组件用：比总览多一个“剩余最少的”选项，并作为默认值。
struct SingleProviderEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "服务"
    static let defaultQuery = SingleProviderQuery()
    static let auto = SingleProviderEntity(id: "auto", name: String(localized: "剩余最少的"))

    var id: String
    var name: String

    var providerId: String? { id == Self.auto.id ? nil : id }
    var displayRepresentation: DisplayRepresentation {
        let title = RegionPolicy.macManualOnly && id != "auto" && !id.hasPrefix("manual-") ? String(localized: "额度") : name
        return DisplayRepresentation(title: "\(title)")
    }
}

struct SingleProviderQuery: EntityQuery {
    static func all() -> [SingleProviderEntity] {
        [SingleProviderEntity.auto] + ProviderQuery.all().map { SingleProviderEntity(id: $0.id, name: $0.name) }
    }

    func entities(for identifiers: [String]) async throws -> [SingleProviderEntity] {
        let all = Self.all()
        return identifiers.map { id in all.first { $0.id == id } ?? SingleProviderEntity(id: id, name: RegionPolicy.macManualOnly ? String(localized: "额度") : id) }
    }

    func suggestedEntities() async throws -> [SingleProviderEntity] { Self.all() }
    func defaultResult() async -> SingleProviderEntity? { .auto }
}

struct DeviceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static let defaultQuery = DeviceQuery()

    static let followApp = DeviceEntity(id: "app", name: String(localized: "跟随 App"))

    var id: String
    var name: String

    var deviceId: String? { id == Self.followApp.id ? nil : id }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct DeviceQuery: EntityQuery {
    static func all() -> [DeviceEntity] {
        [DeviceEntity.followApp]
            + (SyncStore.loadCache()?.response.devices ?? []).map { DeviceEntity(id: $0.deviceId, name: $0.displayName) }
    }

    func entities(for identifiers: [String]) async throws -> [DeviceEntity] {
        let all = Self.all()
        return identifiers.map { id in all.first { $0.id == id } ?? DeviceEntity(id: id, name: "Mac") }
    }

    func suggestedEntities() async throws -> [DeviceEntity] { Self.all() }
    func defaultResult() async -> DeviceEntity? { .followApp }
}

struct SelectProviderIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "单个服务"
    static let description = IntentDescription("选择小组件显示哪个服务的额度。")

    @Parameter(title: "服务")
    var provider: SingleProviderEntity?

    @Parameter(title: "Mac")
    var device: DeviceEntity?
}

struct OverviewIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "额度总览"
    static let description = IntentDescription("选择总览里显示哪些服务、哪台 Mac。")

    @Parameter(title: "服务", description: "不选时跟随 App 设置里的顺序和显示",
               size: [.systemMedium: 3, .systemLarge: 6, .accessoryRectangular: 3])
    var providers: [ProviderEntity]?

    @Parameter(title: "Mac")
    var device: DeviceEntity?
}

// MARK: - 时间线

struct QuotaEntry: TimelineEntry {
    var date: Date
    var data: QuotaWidgetData
    var providerId: String?
}

/// 一个小组件实例的配置。
struct QuotaSelection {
    var providerId: String?
    var providerIds: [String] = []
    var deviceId: String?

    var wanted: [String] { providerId.map { [$0] } ?? providerIds }
}

enum QuotaTimeline {
    /// 请求服务器，失败时退回 App Group 里的缓存。
    /// deviceId 为 nil 时跟随 App；这时如果小组件单独选了服务，改用包含这些服务最多的那台 Mac。
    static func load(deviceId: String? = nil, wants: [String] = []) async -> (device: DeviceSnapshot?, message: String?, lock: WidgetLock?) {
        #if os(macOS)
        // Mac：菜单栏 App 每次刷新后把本机数据写进 App Group，这里直接读，不需要登录或联网。
        let response = SyncStore.loadCache()?.response
        let message: String? = String(localized: "打开菜单栏里的 LimitRing")
        #else
        guard SyncStore.isSignedIn else { return (nil, String(localized: "打开 LimitRing 登录"), nil) }
        var response: SnapshotResponse?
        var message: String?
        do {
            response = try await fetchWithDeadline()
        } catch APIError.subscriptionRequired {
            return (nil, nil, currentLock())
        } catch APIError.unauthorized {
            return (nil, String(localized: "打开 LimitRing 重新登录"), nil)
        } catch {
            // 上次已确认没有订阅（缓存也已清掉）时，断网也要显示到期提示。
            if SyncStore.entitlement?.active == false { return (nil, nil, currentLock()) }
            response = SyncStore.loadCache()?.response
            message = error.localizedDescription
        }
        #endif
        let devices = response?.devices ?? []
        let preferred = devices.first { $0.deviceId == (deviceId ?? SyncStore.selectedDeviceId) } ?? response?.latestDevice
        var device = preferred
        if deviceId == nil, !wants.isEmpty, let p = preferred {
            func hits(_ d: DeviceSnapshot) -> Int { d.providers.filter { wants.contains($0.id) && !$0.windows.isEmpty }.count }
            if let best = devices.max(by: { hits($0) < hits($1) }), hits(best) > hits(p) { device = best }
        }
        return (device, device == nil ? (message ?? String(localized: "还没有数据")) : nil, nil)
    }

    #if !os(macOS)
    private static func currentLock() -> WidgetLock {
        let entitlement = SyncStore.entitlement
        return entitlement?.isExpired == true ? .expired(entitlement?.expiresAt) : .notSubscribed
    }

    /// 系统给小组件的刷新时间很短，超时被杀掉就会显示空白；APIClient 的重试可能超过一分钟，这里限时，超时走缓存。
    private static func fetchWithDeadline() async throws -> SnapshotResponse {
        try await withThrowingTaskGroup(of: SnapshotResponse.self) { group in
            group.addTask { try await APIClient.fetch() }
            group.addTask {
                try await Task.sleep(for: .seconds(12))
                throw APIError.message(String(localized: "连接服务器超时"))
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
    #endif

    /// 每 15 分钟一个条目（共 1 小时），重置时间点再各加一个；iPhone 15 分钟后重新请求，
    /// Mac 读本机文件很便宜，5 分钟重读一次（菜单栏 App 有新数据时也会主动刷新）。
    static func entries(device: DeviceSnapshot?, message: String?, lock: WidgetLock? = nil, selection: QuotaSelection, now: Date = Date()) -> Timeline<QuotaEntry> {
        var dates = (0..<5).map { now.addingTimeInterval(Double($0) * 900) }
        let horizon = now.addingTimeInterval(6 * 3600)
        for p in device?.providers ?? [] {
            for w in p.windows {
                if let r = w.resetsAt, r > now, r < horizon { dates.append(r.addingTimeInterval(1)) }
            }
        }
        let entries = dates.sorted().map { entry($0, device: device, message: message, lock: lock, selection: selection) }
        #if os(macOS)
        let reload: TimeInterval = 300
        #else
        let reload: TimeInterval = 900
        #endif
        return Timeline(entries: entries, policy: .after(now.addingTimeInterval(reload)))
    }

    static var sample: DeviceSnapshot {
        let now = Date()
        func w(_ id: String, _ label: String, _ used: Double, _ reset: TimeInterval, _ seconds: Int) -> QuotaWindow {
            QuotaWindow(id: id, label: label, usedPercent: used, resetsAt: now.addingTimeInterval(reset), windowSeconds: seconds)
        }
        // 小组件库里的预览；中国大陆版用国产模型的示例。
        if RegionPolicy.macManualOnly {
            let quotas = ["A", "B", "C"].enumerated().map { index, label in
                ProviderUsage(id: "sample-" + label, name: String(localized: "额度") + " " + label,
                              windows: [w("fiveHour", String(localized: "5 小时"), Double(22 + index * 16), 4200, 18_000),
                                        w("weekly", String(localized: "每周"), Double(41 + index * 11), 260_000, 604_800)])
            }
            return DeviceSnapshot(deviceId: "sample", deviceName: "Mac", capturedAt: now, providers: quotas)
        }
        if RegionPolicy.isChinaStorefront {
            return DeviceSnapshot(deviceId: "sample", deviceName: "MacBook", capturedAt: now, receivedAt: now,
                                  providers: Array(SampleProviders.china(now: now).prefix(3)))
        }
        return DeviceSnapshot(deviceId: "sample", deviceName: "MacBook", capturedAt: now, receivedAt: now, providers: [
            ProviderUsage(id: "claude", name: "Claude", error: nil,
                          windows: [w("fiveHour", String(localized: "5 小时"), 22, 4200, 18_000), w("weekly", String(localized: "每周"), 41, 260_000, 604_800)]),
            ProviderUsage(id: "codex", name: "GPT", error: nil,
                          windows: [w("fiveHour", String(localized: "5 小时"), 64, 9000, 18_000), w("weekly", String(localized: "每周"), 30, 400_000, 604_800)]),
            ProviderUsage(id: "grok", name: "Grok", error: nil, windows: [w("weekly", String(localized: "每周"), 85, 90_000, 604_800)]),
        ])
    }

    static func entry(_ date: Date, device: DeviceSnapshot?, message: String?, lock: WidgetLock? = nil, selection: QuotaSelection) -> QuotaEntry {
        QuotaEntry(date: date,
                   data: QuotaWidgetData(date: date, device: device, message: message, providerIds: selection.providerIds, lock: lock),
                   providerId: selection.providerId)
    }

    static func current(_ selection: QuotaSelection) async -> QuotaEntry {
        let (device, message, lock) = await load(deviceId: selection.deviceId, wants: selection.wanted)
        return entry(Date(), device: device, message: message, lock: lock, selection: selection)
    }

    static func timeline(_ selection: QuotaSelection) async -> Timeline<QuotaEntry> {
        let (device, message, lock) = await load(deviceId: selection.deviceId, wants: selection.wanted)
        return entries(device: device, message: message, lock: lock, selection: selection)
    }

    static func placeholder(_ selection: QuotaSelection = QuotaSelection()) -> QuotaEntry {
        entry(Date(), device: sample, message: nil, selection: QuotaSelection(providerId: selection.providerId))
    }
}

struct SingleProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry { QuotaTimeline.placeholder() }

    func snapshot(for configuration: SelectProviderIntent, in context: Context) async -> QuotaEntry {
        if context.isPreview { return QuotaTimeline.placeholder(selection(configuration)) }
        return await QuotaTimeline.current(selection(configuration))
    }

    func timeline(for configuration: SelectProviderIntent, in context: Context) async -> Timeline<QuotaEntry> {
        await QuotaTimeline.timeline(selection(configuration))
    }

    private func selection(_ c: SelectProviderIntent) -> QuotaSelection {
        QuotaSelection(providerId: c.provider?.providerId, deviceId: c.device?.deviceId)
    }
}

struct OverviewProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry { QuotaTimeline.placeholder() }

    func snapshot(for configuration: OverviewIntent, in context: Context) async -> QuotaEntry {
        if context.isPreview { return QuotaTimeline.placeholder() }
        return await QuotaTimeline.current(selection(configuration))
    }

    func timeline(for configuration: OverviewIntent, in context: Context) async -> Timeline<QuotaEntry> {
        await QuotaTimeline.timeline(selection(configuration))
    }

    private func selection(_ c: OverviewIntent) -> QuotaSelection {
        QuotaSelection(providerIds: (c.providers ?? []).map(\.id), deviceId: c.device?.deviceId)
    }
}

// MARK: - 小组件

struct SingleProviderWidget: Widget {
    /// macOS 没有锁屏小组件，只提供主屏尺寸。
    static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .accessoryCircular, .accessoryInline]
        #else
        [.systemSmall]
        #endif
    }

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "LimitRingSingle", intent: SelectProviderIntent.self, provider: SingleProvider()) { entry in
            SingleProviderEntryView(entry: entry)
                .quotaWidgetBackground()
        }
        .configurationDisplayName("单个服务")
        .description("一个服务的剩余额度；也可以放在锁屏上。")
        .supportedFamilies(Self.families)
    }
}

struct SingleProviderEntryView: View {
    var entry: QuotaEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let lock = entry.data.lock {
            WidgetLockedView(lock: lock)
        } else {
            content
        }
    }

    @ViewBuilder private var content: some View {
        switch family {
        #if os(iOS)
        case .accessoryCircular: CircularQuotaView(data: entry.data, providerId: entry.providerId)
        case .accessoryInline: InlineQuotaView(data: entry.data, providerId: entry.providerId)
        #endif
        default: SmallQuotaView(data: entry.data, providerId: entry.providerId)
        }
    }
}

struct OverviewWidget: Widget {
    /// macOS 没有锁屏小组件，只提供主屏尺寸。
    static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemMedium, .systemLarge, .accessoryRectangular]
        #else
        [.systemMedium, .systemLarge]
        #endif
    }

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "LimitRingOverview", intent: OverviewIntent.self, provider: OverviewProvider()) { entry in
            OverviewEntryView(entry: entry)
                .quotaWidgetBackground()
        }
        .configurationDisplayName("额度总览")
        .description("多个服务的剩余额度，可选择显示哪些服务。")
        .supportedFamilies(Self.families)
    }
}

struct OverviewEntryView: View {
    var entry: QuotaEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let lock = entry.data.lock {
            WidgetLockedView(lock: lock)
        } else {
            content
        }
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .systemLarge: LargeQuotaView(data: entry.data)
        #if os(iOS)
        case .accessoryRectangular: RectangularQuotaView(data: entry.data)
        #endif
        default: MediumQuotaView(data: entry.data)
        }
    }
}
