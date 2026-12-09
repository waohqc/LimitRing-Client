import SwiftUI

struct MenuContentView: View {
    @EnvironmentObject var store: UsageStore
    @EnvironmentObject var settings: AppSettings
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var homeAccess = HomeAccess.shared

    #if !APPSTORE
    @ObservedObject private var updates = ReleaseUpdates.shared
    #endif

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !RegionPolicy.macManualOnly && !homeAccess.isGranted { accessBanner; Divider() }
            if store.snapshots.isEmpty {
                empty
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(store.snapshots) { ProviderCard(snapshot: $0) }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 620)
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            #if !APPSTORE
            updateStatus
            #endif
            footer
        }
        .frame(width: 360)
        #if !APPSTORE
        .accessibilityHidden(updates.available != nil)
        .disabled(updates.available != nil)
        .frame(minHeight: updates.available == nil ? nil : 156)
        .overlay {
            if let release = updates.available { updatePrompt(release) }
        }
        .onAppear { updates.check(manual: false) }
        .onDisappear { updates.panelClosed() }
        #endif
        .onAppear { store.refreshIfStale() }
    }

    private var header: some View {
        HStack {
            Text("AI 额度").font(.headline)
            Spacer()
            if let last = store.lastRefresh {
                Text("更新于 \(last.formatted(date: .omitted, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                Task { await store.refresh() }
            } label: {
                if store.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .help("立即刷新")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var accessBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "folder.badge.questionmark").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("需要授权读取本地数据").font(.system(size: 12, weight: .semibold))
                Text("授权个人文件夹后，才能读取 Codex / Grok 登录信息和 Claude、Codex 的 Token 日志（只读）。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("选择个人文件夹…") {
                    if homeAccess.request() { Task { await store.refresh() } }
                }
                .controlSize(.small)
            }
        }
        .padding(12)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray").font(.title2).foregroundStyle(.secondary)
            Text(store.isRefreshing ? String(localized: "正在获取…") : String(localized: "还没有启用任何服务")).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    #if !APPSTORE
    @ViewBuilder private var updateStatus: some View {
        if let error = updates.installError {
            Text(verbatim: error).font(.caption).multilineTextAlignment(.center).padding(6)
        }
        switch updates.feedback {
        case .current: Text("已是最新版本").font(.caption).padding(4)
        case .failed: Text("暂时无法检查更新，请稍后重试。").font(.caption).padding(4)
        case .installing: Text("正在下载并安装更新…").font(.caption).padding(4)
        default: EmptyView()
        }
    }

    private func updatePrompt(_ release: DirectRelease) -> some View {
        ZStack {
            Color.black.opacity(0.13).accessibilityHidden(true)
            VStack(spacing: 14) {
                VStack(spacing: 6) {
                    Text("发现新版本 \(release.version)").font(.headline)
                    Group {
                        if let error = updates.installError { Text(verbatim: error) }
                        else { Text("安装完成后，LimitRing 将自动重新启动。") }
                    }
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                HStack {
                    Button("跳过本次更新") { updates.skip(release) }
                    Button("立即更新") { updates.install(release) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }
    #endif

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            footerActions(compactDemo: false)
            footerActions(compactDemo: true)
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func footerActions(compactDemo: Bool) -> some View {
        HStack(spacing: 4) {
            Button("设置") {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut(",")
            Spacer(minLength: 4)
            if compactDemo {
                DemoButton().labelStyle(.iconOnly).help("演示模式")
            } else {
                DemoButton().labelStyle(.titleOnly)
            }
            Spacer(minLength: 4)
            #if !APPSTORE
            Button {
                updates.check(manual: true)
            } label: {
                Label {
                    Text("检查更新")
                } icon: {
                    if updates.feedback == .checking {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.down.circle")
                    }
                }
                .labelStyle(.titleAndIcon)
            }
            .disabled(updates.feedback == .checking || updates.feedback == .installing)
            Spacer(minLength: 4)
            #endif
            Button("退出") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

struct ProviderCard: View {
    let snapshot: ProviderSnapshot
    var showsDashboardLink = true
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                if let kind = snapshot.kind, let logo = NSImage(named: kind.logoName) {
                    Image(nsImage: logo).renderingMode(logo.isTemplate ? .template : .original)
                        .resizable().scaledToFit().frame(width: 15, height: 15)
                }
                Text(snapshot.name).font(.system(size: 13, weight: .semibold))
                if let plan = snapshot.plan {
                    Text(plan)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                }
                Spacer()
                if showsDashboardLink, let url = snapshot.kind?.dashboardURL {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                        .help("打开官方用量页面")
                }
            }
            Text([snapshot.account, snapshot.source].compactMap { $0 }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)

            ForEach(snapshot.windows) { WindowRow(window: $0, showRemaining: settings.showRemaining) }

            ForEach(snapshot.extras, id: \.self) {
                Text($0).font(.caption).foregroundStyle(.secondary)
            }
            if let error = snapshot.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if settings.showTokens, let tokens = snapshot.tokens, !tokens.isEmpty {
                TokenSection(tokens: tokens)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
    }
}

private struct WindowRow: View {
    let window: UsageWindow
    let showRemaining: Bool

    private var color: Color { QuotaLevel(remaining: window.remainingPercent).color(weekly: !window.isShort) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(window.label).font(.system(size: 12))
                Spacer()
                Text(showRemaining ? String(localized: "剩余 \(Int(window.remainingPercent.rounded()))%")
                                   : String(localized: "已用 \(Int(window.usedPercent.rounded()))%"))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(color)
                        .frame(width: geo.size.width * (showRemaining ? window.remainingPercent : window.usedPercent) / 100)
                }
            }
            .frame(height: 6)
            if let reset = window.resetsAt {
                Text("\(Format.countdown(to: reset)) · \(reset.formatted(.dateTime.month().day().hour().minute()))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

private struct TokenSection: View {
    let tokens: TokenStats
    @State private var selection: TokenPeriod?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider()
            HStack(spacing: 3) {
                ForEach(TokenPeriod.allCases, id: \.self) { period in
                    cell(period)
                }
                Button { selection = selection == nil ? .today : nil } label: {
                    Image(systemName: selection == nil ? "chevron.down" : "chevron.up")
                        .font(.caption)
                        .frame(width: 20, height: 24)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(selection == nil ? Text("展开明细") : Text("收起明细"))
            }
            if let selection {
                let usage = tokens[selection]
                let t = usage.tokens
                Text("输入 \(Format.tokens(t.input)) · 输出 \(Format.tokens(t.output)) · 缓存读 \(Format.tokens(t.cacheRead)) · 缓存写 \(Format.tokens(t.cacheWrite))")
                    .font(.caption2).foregroundStyle(.secondary)
                ForEach(usage.rankedModels.prefix(6), id: \.model) { item in
                    HStack {
                        Text(item.model).font(.caption2).lineLimit(1)
                        Spacer()
                        Text(Format.tokens(item.tokens.total)).font(.caption2.monospacedDigit())
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func cell(_ period: TokenPeriod) -> some View {
        let bucket = tokens[period].tokens
        let selected = selection == period
        return Button { selection = period } label: {
            VStack(spacing: 2) {
                Text(period.title).font(.caption2)
                    .foregroundStyle(selected ? .primary : .secondary)
                Text(Format.tokens(bucket.total)).font(.system(size: 12, weight: .medium).monospacedDigit())
            }
            .multilineTextAlignment(.center)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background {
                if selected { selectionFrame.padding(.horizontal, 6) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("输入 \(bucket.input) · 输出 \(bucket.output) · 缓存读 \(bucket.cacheRead) · 缓存写 \(bucket.cacheWrite)")
    }

    private var selectionFrame: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return ZStack {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.clear, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
            shape.fill(.linearGradient(colors: [.white.opacity(0.16), .clear],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.strokeBorder(.linearGradient(colors: [.white.opacity(0.7), .primary.opacity(0.18)],
                                               startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
