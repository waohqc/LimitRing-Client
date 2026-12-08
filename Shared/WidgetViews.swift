import SwiftUI
import WidgetKit

/// 小组件一条时间线条目里要展示的数据（App 里的预览导出也用它）。
struct QuotaWidgetData {
    var date: Date
    var device: DeviceSnapshot?
    var message: String?
    /// 小组件里单独选的服务（按选择顺序）；为空时跟随 App 设置里的顺序和显隐。
    var providerIds: [String] = []
    /// 没有可用订阅时显示专门的提示，而不是空白。
    var lock: WidgetLock?

    /// 数据采集超过 1 小时显示灰色“数据过期”。
    var isStale: Bool {
        guard let device else { return false }
        return date.timeIntervalSince(device.updatedAt) > QuotaFormat.staleAfter
    }

    /// 按条目时间换算：过了重置点的窗口视为已清零。
    var providers: [ProviderUsage] {
        let all = device?.providers ?? []
        let list = providerIds.isEmpty ? SyncStore.arrange(all) : providerIds.compactMap { id in all.first { $0.id == id } }
        return list.filter { !$0.windows.isEmpty }.map { $0.asOf(date) }
    }

    /// 指定 id 时直接取（即使在 App 里隐藏了）；nil 或没有数据时选剩余最少的那个。
    func provider(_ id: String?) -> ProviderUsage? {
        if let id, let p = device?.providers.first(where: { $0.id == id && !$0.windows.isEmpty }) { return p.asOf(date) }
        let list = providers
        return list.min { ($0.tightestWindow?.remainingPercent ?? 100) < ($1.tightestWindow?.remainingPercent ?? 100) }
    }
}

/// 小组件因为订阅不可用而不能显示额度的原因。
enum WidgetLock: Equatable {
    case expired(Date?)
    case notSubscribed

    var title: String {
        switch self {
        case .expired: String(localized: "订阅已到期")
        case .notSubscribed: String(localized: "未开通 Pro")
        }
    }

    var detail: String {
        switch self {
        case .expired(let date?):
            String(localized: "\(date.formatted(date: .abbreviated, time: .omitted)) 到期，点按打开 App 续订")
        case .expired(nil): String(localized: "点按打开 App 续订")
        case .notSubscribed: String(localized: "点按打开 App 订阅")
        }
    }
}

/// 订阅不可用时各尺寸小组件的内容。
struct WidgetLockedView: View {
    var lock: WidgetLock
    @Environment(\.widgetFamily) private var family

    private var symbol: String {
        if case .expired = lock { return "clock.badge.exclamationmark.fill" }
        return "lock.fill"
    }

    var body: some View {
        switch family {
        #if os(iOS)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                    if case .expired = lock { Text("到期").font(.system(size: 10, weight: .semibold)) }
                }
            }
        case .accessoryInline:
            Label("LimitRing \(lock.title)", systemImage: symbol)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(lock.title, systemImage: symbol).font(.system(size: 13, weight: .semibold))
                Text(lock.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        #endif
        default:
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.orange)
                Text(lock.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(lock.detail).font(.caption2).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct StaleBadge: View {
    var body: some View {
        Text("数据过期")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.primary.opacity(0.12)))
    }
}

struct WidgetEmptyView: View {
    var message: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.title2).foregroundStyle(.secondary)
            Text(message).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - systemSmall：单个服务，大环 + 每周小字

struct SmallQuotaView: View {
    var data: QuotaWidgetData
    var providerId: String?

    var body: some View {
        if let p = data.provider(providerId) {
            let main = p.primaryWindow
            let weekly = p.shortWindow != nil ? p.longWindow : nil
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ProviderBadge(provider: p, size: 20)
                    Text(p.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    if data.isStale { StaleBadge() }
                }
                ZStack {
                    QuotaRing(remaining: main?.remainingPercent, lineWidth: 11, dimmed: data.isStale, weekly: main?.isShort == false)
                    VStack(spacing: 0) {
                        PercentLabel(value: main?.remainingPercent, size: 26, dimmed: data.isStale)
                        Text(main?.shortLabel ?? "").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 4) {
                    if let weekly {
                        Text("每周 \(QuotaFormat.percent(weekly.remainingPercent))")
                            .foregroundStyle(data.isStale ? .secondary : QuotaLevel(remaining: weekly.remainingPercent).color(weekly: true))
                        Text("·").foregroundStyle(.tertiary)
                    }
                    Text(QuotaFormat.compactCountdown(to: main?.resetsAt, now: data.date)).foregroundStyle(.secondary)
                }
                .font(.system(size: 11, weight: .medium)).monospacedDigit()
                .frame(maxWidth: .infinity)
            }
        } else {
            WidgetEmptyView(message: data.message ?? String(localized: "暂无数据"))
        }
    }
}

// MARK: - systemMedium：三个服务并排的双层环

struct MediumQuotaView: View {
    var data: QuotaWidgetData

    var body: some View {
        let list = Array(data.providers.prefix(3))
        if list.isEmpty {
            WidgetEmptyView(message: data.message ?? String(localized: "暂无数据"))
        } else {
            VStack(spacing: 6) {
                // 只在数据过期时占一行提示，平时把空间都留给圆环。
                if data.isStale, let d = data.device {
                    HStack(spacing: 6) {
                        Spacer()
                        Text(QuotaFormat.ago(d.updatedAt, now: data.date)).font(.system(size: 10)).foregroundStyle(.secondary)
                        StaleBadge()
                    }
                }
                HStack(spacing: 10) {
                    ForEach(list) { p in
                        VStack(spacing: 5) {
                            ZStack {
                                DualRing(outer: p.primaryWindow?.remainingPercent,
                                         inner: p.shortWindow != nil ? p.longWindow?.remainingPercent : nil,
                                         lineWidth: 9, dimmed: data.isStale, outerWeekly: p.shortWindow == nil)
                                PercentLabel(value: p.primaryWindow?.remainingPercent, size: 17, dimmed: data.isStale)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            HStack(spacing: 4) {
                                ProviderLogoMark(provider: p, size: 11)
                                Text(p.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            }
                            Text(subtitle(p)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    private func subtitle(_ p: ProviderUsage) -> String {
        if p.shortWindow != nil, let w = p.longWindow { return String(localized: "周 \(QuotaFormat.percent(w.remainingPercent))") }
        return QuotaFormat.compactCountdown(to: p.primaryWindow?.resetsAt, now: data.date)
    }
}

// MARK: - systemLarge：服务卡片 + 重置时间

struct LargeQuotaView: View {
    var data: QuotaWidgetData

    var body: some View {
        // 3 个以内用详细行，更多时改成 3 列圆环网格（最多 6 个）。
        let all = data.providers
        let list = Array(all.prefix(all.count > 3 ? 6 : 3))
        VStack(alignment: .leading, spacing: 10) {
            if let d = data.device {
                HStack(spacing: 6) {
                    Text("\(d.displayName) · \(QuotaFormat.ago(d.updatedAt, now: data.date))")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if data.isStale { StaleBadge() }
                }
            }
            if list.isEmpty {
                WidgetEmptyView(message: data.message ?? String(localized: "暂无数据"))
            } else if all.count > 3 {
                Spacer(minLength: 0)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 14) {
                    ForEach(list) { p in tile(p) }
                }
                Spacer(minLength: 0)
            } else {
                ForEach(list) { p in row(p) }
                Spacer(minLength: 0)
            }
        }
    }

    private func tile(_ p: ProviderUsage) -> some View {
        let main = p.primaryWindow
        return VStack(spacing: 6) {
            ZStack {
                DualRing(outer: main?.remainingPercent,
                         inner: p.shortWindow != nil ? p.longWindow?.remainingPercent : nil,
                         lineWidth: 6, dimmed: data.isStale, outerWeekly: p.shortWindow == nil)
                PercentLabel(value: main?.remainingPercent, size: 15, dimmed: data.isStale).padding(.horizontal, 14)
            }
            .frame(width: 70, height: 70)
            HStack(spacing: 4) {
                ProviderLogoMark(provider: p, size: 11)
                Text(p.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            Text(QuotaFormat.compactCountdown(to: main?.resetsAt, now: data.date))
                .font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func row(_ p: ProviderUsage) -> some View {
        HStack(spacing: 12) {
            ZStack {
                DualRing(outer: p.primaryWindow?.remainingPercent,
                         inner: p.shortWindow != nil ? p.longWindow?.remainingPercent : nil,
                         lineWidth: 7, dimmed: data.isStale, outerWeekly: p.shortWindow == nil)
                ProviderBadge(provider: p, size: 20)
            }
            .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.name).font(.system(size: 14, weight: .semibold))
                ForEach([p.shortWindow, p.longWindow].compactMap { $0 }) { w in
                    HStack(spacing: 4) {
                        Text(w.shortLabel).foregroundStyle(.secondary)
                        Text("剩 \(QuotaFormat.percent(w.remainingPercent))")
                            .foregroundStyle(data.isStale ? .secondary : QuotaLevel(remaining: w.remainingPercent).color(weekly: !w.isShort))
                            .fontWeight(.semibold)
                        Text(QuotaFormat.countdown(to: w.resetsAt, now: data.date)).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11)).monospacedDigit().lineLimit(1)
                }
                if let tip = QuotaReminder.message(for: p, now: data.date), !data.isStale {
                    Label(tip, systemImage: "flame.fill")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(.orange).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.07)))
    }
}

// MARK: - 锁屏

struct CircularQuotaView: View {
    var data: QuotaWidgetData
    var providerId: String?

    var body: some View {
        let p = data.provider(providerId)
        let w = p?.primaryWindow
        if p == nil {
            // 没有数据（未登录、无网络等）：空仪表盘看起来像坏了，给个明确的图标。
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "exclamationmark.circle").font(.system(size: 20, weight: .semibold))
            }
        } else {
        Gauge(value: (w?.remainingPercent ?? 0) / 100) {
            Text(p?.name ?? "LimitRing")
        } currentValueLabel: {
            VStack(spacing: 0) {
                if let p { ProviderLogoMark(provider: p, size: 10) }
                Text(w.map { "\(Int($0.remainingPercent.rounded()))" } ?? "—")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .opacity(data.isStale ? 0.5 : 1)
        }
    }
}

/// 锁屏时间上方的一行文字。
struct InlineQuotaView: View {
    var data: QuotaWidgetData
    var providerId: String?

    var body: some View {
        if let p = data.provider(providerId), let w = p.primaryWindow {
            let percent = QuotaFormat.percent(w.remainingPercent)
            let reset = QuotaFormat.compactCountdown(to: w.resetsAt, now: data.date)
            ViewThatFits {
                Text("\(p.name) \(w.shortLabel) \(percent) · \(reset)")
                Text("\(p.name) \(percent) · \(reset)")
                Text("\(p.name) \(percent)")
            }
        } else {
            Text(data.message ?? String(localized: "LimitRing 暂无数据"))
        }
    }
}

struct RectangularQuotaView: View {
    var data: QuotaWidgetData

    var body: some View {
        let list = Array(data.providers.prefix(3))
        VStack(alignment: .leading, spacing: 1) {
            if list.isEmpty {
                Text(data.message ?? String(localized: "LimitRing 暂无数据")).font(.system(size: 12))
            }
            ForEach(list) { p in
                // 名字可以截断，数字优先完整显示：主窗口（5 小时）在前，每周跟在后面用次要色。
                HStack(spacing: 4) {
                    ProviderLogoMark(provider: p, size: 10)
                    Text(p.name).fontWeight(.semibold).lineLimit(1)
                    Spacer(minLength: 2)
                    HStack(spacing: 3) {
                        if let w = p.primaryWindow { Text(QuotaFormat.percent(w.remainingPercent)).fontWeight(.semibold) }
                        if p.shortWindow != nil, let l = p.longWindow {
                            Text("周\(QuotaFormat.percent(l.remainingPercent))").foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize()
                }
                .font(.system(size: 12)).monospacedDigit()
            }
            if data.isStale { Text("数据过期").font(.system(size: 10)).foregroundStyle(.secondary) }
        }
        .opacity(data.isStale ? 0.6 : 1)
    }
}

// MARK: - 背景

/// 主屏小组件用 App 总览卡同款深蓝底，内容固定按深色绘制；锁屏和着色模式交给系统。
struct QuotaWidgetBackground: ViewModifier {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    func body(content: Content) -> some View {
        let home = [.systemSmall, .systemMedium, .systemLarge].contains(family)
        if home && renderingMode == .fullColor {
            content
                .environment(\.colorScheme, .dark)
                .containerBackground(for: .widget) { QuotaPalette.night }
        } else if home {
            content.containerBackground(.fill.tertiary, for: .widget)
        } else {
            // 锁屏：透明底，由系统按壁纸着色。
            content.containerBackground(.clear, for: .widget)
        }
    }
}

extension View {
    func quotaWidgetBackground() -> some View { modifier(QuotaWidgetBackground()) }
}
