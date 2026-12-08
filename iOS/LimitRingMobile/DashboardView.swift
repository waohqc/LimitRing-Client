import SwiftUI

struct DashboardView: View {
    @EnvironmentObject var model: AppModel
    @State private var showSettings = false
    @State private var showPaywall = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if model.isPreview { previewBanner }
                    if let device = model.device {
                        TimelineView(.periodic(from: .now, by: 30)) { ctx in
                            content(SyncStore.arrange(device.providers).map { $0.asOf(ctx.date) }, now: ctx.date)
                        }
                    } else if model.isLoading {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                    } else {
                        emptyState
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            // 刷新时 isLoading 等状态变化会让 SwiftUI 取消下拉刷新的任务，请求随之被取消（-999）。
            // 放进独立的 Task 里，下拉只负责等它完成，请求不受界面重绘影响。
            .refreshable { await Task { await model.refresh() }.value }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showPaywall) { PaywallView(store: model.store) }
        }
        .overlay(alignment: .top) { IslandNameplate() }
    }

    @ViewBuilder private func content(_ providers: [ProviderUsage], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            let reminder = providers.lazy.compactMap { p in QuotaReminder.message(for: p, now: now, compact: true).map { (p, $0) } }.first
            OverviewCard(providers: providers.filter { !$0.windows.isEmpty }, now: now, reminder: reminder)
            VStack(alignment: .leading, spacing: 10) {
                Text("详情").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
                ForEach(providers) { ProviderDetailCard(provider: $0, now: now) }
            }
        }
    }

    /// 标题和设置按钮同一行（不用导航栏，省掉顶部空白）；下面一行是设备（多台时可切换）· 同步时间。
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if model.devices.count > 1 {
                        Menu {
                            Picker("设备", selection: Binding(
                                get: { model.device?.deviceId ?? "" },
                                set: { model.selectDevice($0) })) {
                                ForEach(model.devices) { Text($0.displayName).tag($0.deviceId) }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                deviceLabel
                                Image(systemName: "chevron.down").font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                            }
                        }
                        .tint(.primary)
                    } else {
                        deviceLabel
                    }
                    HStack(spacing: 6) {
                        if let device = model.device {
                            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                                Text("\(QuotaFormat.ago(device.updatedAt, now: ctx.date))同步")
                            }
                        }
                        if model.isLoading { ProgressView().controlSize(.mini) }
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape").font(.title3.weight(.medium))
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color(.secondarySystemGroupedBackground)))
                }
                .tint(.primary)
                .accessibilityLabel("设置")
            }
            .padding(.top, 8)
            if model.isOffline, let error = model.error {
                Label(model.fetchedAt.map { String(localized: "离线（\(error)），显示 \(QuotaFormat.ago($0))的数据") }
                      ?? String(localized: "离线（\(error)）"),
                      systemImage: "icloud.slash")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 4)
    }

    private var deviceLabel: some View {
        HStack(spacing: 8) {
            Image(systemName: "laptopcomputer").font(.title3).foregroundStyle(.secondary)
            Text(model.device?.displayName ?? String(localized: "等待 Mac 上传数据")).font(.title3.weight(.bold)).minimumScaleFactor(0.8)
        }
    }

    /// 没订阅 / 订阅过期时：说明下面是示例数据，并给出订阅入口。
    private var previewBanner: some View {
        let expired = model.entitlement?.isExpired == true
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: expired ? "exclamationmark.circle.fill" : "eye.fill")
                    .font(.title3).foregroundStyle(expired ? .orange : .green)
                VStack(alignment: .leading, spacing: 4) {
                    if expired, let date = model.entitlement?.expiresAt {
                        Text("订阅已于 \(date.formatted(date: .abbreviated, time: .omitted)) 到期").font(.headline).foregroundStyle(.primary)
                        Text("下面是示例数据。续订后，这里和主屏小组件会恢复显示你 Mac 同步的额度。")
                    } else {
                        Text("正在查看示例数据").font(.headline).foregroundStyle(.primary)
                        Text("订阅 LimitRing Pro 后，这里和主屏小组件会显示你 Mac 同步的真实额度。")
                    }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            Button { showPaywall = true } label: {
                Text(expired ? String(localized: "续订") : String(localized: "查看订阅方案")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.13, green: 0.68, blue: 0.40))
            .controlSize(.large)
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "laptopcomputer.and.arrow.down").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("还没有数据").font(.headline)
            Text("在 Mac 上打开 LimitRing → 设置 → 账户，用同一个 Apple 账号登录，额度就会同步过来。")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let error = model.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}

// MARK: - 总览：深色卡片，每家一个双层环（外圈 5 小时、内圈每周），和 Mac 菜单栏一致

struct OverviewCard: View {
    var providers: [ProviderUsage]
    var now: Date
    var reminder: (ProviderUsage, String)?

    static let background = QuotaPalette.night

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("剩余额度").font(.subheadline.weight(.semibold))
                Spacer()
                legend
            }
            if providers.isEmpty {
                Text("暂无额度数据").font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                // 4 个以内一行排开；更多时每行 4 个自动换行，环稍微缩小。
                let columns = min(4, providers.count)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns), spacing: 18) {
                    ForEach(providers) { RingTile(provider: $0, now: now, compact: providers.count > 3) }
                }
            }
            if let (provider, text) = reminder {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "flame.fill").foregroundStyle(.orange)
                    Text("\(provider.name) \(text)").foregroundStyle(.white.opacity(0.85))
                }
                .font(.footnote)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.07)))
            }
        }
        .padding(18)
        .foregroundStyle(.white)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Self.background))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .environment(\.colorScheme, .dark)
    }

    private var legend: some View {
        HStack(spacing: 10) {
            legendItem(String(localized: "外圈 5 小时"), color: QuotaLevel.plenty.color(weekly: false))
            legendItem(String(localized: "内圈 每周"), color: QuotaLevel.plenty.color(weekly: true))
        }
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.55))
    }

    private func legendItem(_ text: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().stroke(color, lineWidth: 2.5).frame(width: 8, height: 8)
            Text(text)
        }
    }
}

private struct RingTile: View {
    var provider: ProviderUsage
    var now: Date
    var compact = false

    var body: some View {
        let short = provider.shortWindow, long = provider.longWindow
        let primary = provider.primaryWindow
        VStack(spacing: 10) {
            ZStack {
                if let short, let long {
                    DualRing(outer: short.remainingPercent, inner: long.remainingPercent, lineWidth: compact ? 7 : 8, gap: 3)
                } else {
                    QuotaRing(remaining: primary?.remainingPercent, lineWidth: compact ? 7 : 8, weekly: primary?.isShort == false)
                }
                PercentLabel(value: primary?.remainingPercent, size: compact ? 16 : 19)
                    .padding(.horizontal, compact ? 18 : 22)
            }
            .frame(width: compact ? 68 : 82, height: compact ? 68 : 82)
            VStack(spacing: 2) {
                HStack(spacing: 5) {
                    ProviderLogoMark(provider: provider, size: 13)
                    Text(provider.name).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                }
                Text(primary?.resetsAt == nil ? " " : compact ? QuotaFormat.compactCountdown(to: primary?.resetsAt, now: now)
                     : String(localized: "\(QuotaFormat.compactCountdown(to: primary?.resetsAt, now: now)) 后重置"))
                    .font(.caption2).foregroundStyle(.white.opacity(0.55)).monospacedDigit()
            }
        }
    }
}

// MARK: - 详情：每家一张卡，内容和 Mac 下拉面板一致

struct ProviderDetailCard: View {
    var provider: ProviderUsage
    var now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProviderBadge(provider: provider, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(provider.name).font(.headline)
                        if let plan = provider.plan, !plan.isEmpty {
                            Text(plan)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                        }
                    }
                    if let line = provider.accountLine {
                        Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let tight = provider.tightestWindow, provider.windows.count > 1 {
                    let level = QuotaLevel(remaining: tight.remainingPercent)
                    Text("最低 \(QuotaFormat.percent(tight.remainingPercent))")
                        .font(.caption.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(level.color)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(level.color.opacity(0.14)))
                }
            }
            if provider.windows.isEmpty {
                Label(provider.error ?? String(localized: "暂无额度数据"), systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 14) {
                    ForEach(orderedWindows) { WindowRow(window: $0, now: now) }
                }
                if let error = provider.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).lineLimit(3)
                }
            }
            ForEach(provider.extras ?? [], id: \.self) {
                Text($0).font(.caption).foregroundStyle(.secondary)
            }
            if let tokens = provider.tokens, tokens.week.total > 0 {
                TokenSection(tokens: tokens)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    /// 5 小时在前，每周其次，其余（每周 · Opus 等）按原顺序。
    private var orderedWindows: [QuotaWindow] {
        let head = [provider.shortWindow, provider.longWindow].compactMap { $0 }
        return head + provider.windows.filter { w in !head.contains { $0.id == w.id } }
    }
}

struct WindowRow: View {
    var window: QuotaWindow
    var now: Date

    var body: some View {
        let color = QuotaLevel(remaining: window.remainingPercent).color(weekly: !window.isShort)
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.displayLabel).font(.subheadline.weight(.medium))
                Spacer()
                PercentLabel(value: window.remainingPercent, size: 17)
                    .frame(minWidth: 48, alignment: .trailing)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule().fill(color)
                        .frame(width: max(6, geo.size.width * window.remainingPercent / 100))
                }
            }
            .frame(height: 6)
            Group {
                if let reset = window.resetsAt {
                    Text("\(QuotaFormat.countdown(to: reset, now: now)) · \(reset.formatted(.dateTime.month().day().hour().minute()))")
                } else {
                    Text(QuotaFormat.countdown(to: nil, now: now))
                }
            }
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

/// 5 小时 / 今日 / 近 7 天的 Token 数，点开看今日分类和近 7 天按模型拆分。
private struct TokenSection: View {
    var tokens: TokenSummary
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Button {
                withAnimation(.snappy) { expanded.toggle() }
            } label: {
                HStack(spacing: 0) {
                    cell(String(localized: "5 小时"), tokens.fiveHour)
                    cell(String(localized: "今日"), tokens.today)
                    cell(String(localized: "近 7 天"), tokens.week)
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("按模型和类型展开"))
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    let t = tokens.today
                    Text("今日 输入 \(QuotaFormat.tokens(t.input)) · 输出 \(QuotaFormat.tokens(t.output)) · 缓存读 \(QuotaFormat.tokens(t.cacheRead)) · 缓存写 \(QuotaFormat.tokens(t.cacheWrite))")
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(tokens.weekByModel ?? [], id: \.model) { item in
                        HStack {
                            Text(item.model).lineLimit(1)
                            Spacer()
                            Text(QuotaFormat.tokens(item.tokens.total)).monospacedDigit()
                        }
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func cell(_ title: String, _ bucket: TokenSummary.Bucket) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(QuotaFormat.tokens(bucket.total)).font(.subheadline.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 灵动岛下面的铭牌

/// 放在灵动岛 / 刘海正下方：真机上被挡住看不见，截屏时会带上，相当于一个不打扰的水印。
/// 没有灵动岛或刘海的机型（状态栏横贯顶部）不显示。
struct IslandNameplate: View {
    var body: some View {
        GeometryReader { geo in
            // 按屏幕坐标定位：先换算出这个容器在屏幕上的起点，再把铭牌放到挖孔中心。
            let origin = geo.frame(in: .global).minY
            if let center = Self.cutoutCenterY(safeTop: Self.windowSafeTop ?? geo.safeAreaInsets.top + origin) {
                plate.position(x: geo.size.width / 2, y: center - origin)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static var windowSafeTop: CGFloat? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first.map(\.safeAreaInsets.top)
    }

    private var plate: some View {
        HStack(spacing: 5) {
            DualRing(outer: 78, inner: 52, lineWidth: 2.4, gap: 1)
                .frame(width: 14, height: 14)
            Text("LimitRing").font(.system(size: 12, weight: .bold, design: .rounded))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Capsule().fill(QuotaPalette.night))
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    /// 按顶部安全区估算挖孔中心：灵动岛机型 59/62pt（岛高 37，顶部 11 或 14），刘海机型 44–50pt（刘海约 30 高，贴顶）。
    static func cutoutCenterY(safeTop top: CGFloat) -> CGFloat? {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return nil }
        if top >= 62 { return 14 + 18.5 }
        if top >= 51 { return 11 + 18.5 }
        if top >= 44 { return 15 }
        return nil
    }
}
