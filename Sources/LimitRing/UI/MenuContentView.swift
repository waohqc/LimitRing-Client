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
            DemoButton().padding(.vertical, 6)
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
        if let release = updates.available {
            Link(destination: release.downloadURL) {
                Label("下载新版本 \(release.version)", systemImage: "arrow.down.circle")
            }
            .padding(6)
        }
        switch updates.feedback {
        case .current: Text("已是最新版本").font(.caption).padding(4)
        case .failed: Text("暂时无法检查更新，请稍后重试。").font(.caption).padding(4)
        default: EmptyView()
        }
    }
    #endif

    private var footer: some View {
        HStack {
            Button("设置…") {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut(",")
            Spacer()
            #if !APPSTORE
            Button {
                Task { await updates.check(manual: true) }
            } label: {
                if updates.feedback == .checking { Text("正在检查更新…") }
                else { Text("检查更新…") }
            }
            .disabled(updates.feedback == .checking)
            Spacer()
            #endif
            Button("退出") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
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
            if settings.showTokens, let tokens = snapshot.tokens, !tokens.week.isEmpty {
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
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Divider()
            HStack(spacing: 0) {
                cell(String(localized: "5 小时"), tokens.fiveHour)
                cell(String(localized: "今日"), tokens.today)
                cell(String(localized: "近 7 天"), tokens.week)
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                }
                .buttonStyle(.borderless)
                .help("按模型 / 类型展开")
            }
            if expanded {
                let t = tokens.today
                Text("今日 输入 \(Format.tokens(t.input)) · 输出 \(Format.tokens(t.output)) · 缓存读 \(Format.tokens(t.cacheRead)) · 缓存写 \(Format.tokens(t.cacheWrite))")
                    .font(.caption2).foregroundStyle(.secondary)
                ForEach(tokens.weekByModel.prefix(6), id: \.model) { item in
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

    private func cell(_ title: String, _ bucket: TokenBucket) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(Format.tokens(bucket.total)).font(.system(size: 12, weight: .medium).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("输入 \(bucket.input) · 输出 \(bucket.output) · 缓存读 \(bucket.cacheRead) · 缓存写 \(bucket.cacheWrite)")
    }
}
