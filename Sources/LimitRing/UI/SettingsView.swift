import AuthenticationServices
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralTab().tabItem { Label("通用", systemImage: "gearshape") }
            if !RegionPolicy.macManualOnly { ProvidersTab().tabItem { Label("服务商", systemImage: "bolt.horizontal") } }
            ManualTab().tabItem { Label("手动条目", systemImage: "square.and.pencil") }
            AccountTab().tabItem { Label("账户", systemImage: "person.crop.circle") }
        }
        .frame(width: 580, height: 620)
    }
}

// MARK: - 通用

struct GeneralTab: View {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        Form {
            Section("菜单栏样式") {
                Picker("显示样式", selection: $settings.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Picker("服务标识", selection: $settings.menuBarLabel) {
                    ForEach(MenuBarLabel.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("主要显示", selection: $settings.primaryWindow) {
                    ForEach(PrimaryWindow.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                ColorModeRow()
            }
            Picker("刷新间隔", selection: $settings.refreshMinutes) {
                ForEach([1, 2, 5, 10, 15, 30], id: \.self) { Text("\($0) 分钟").tag($0) }
            }
            Picker("百分比含义", selection: $settings.showRemaining) {
                Text("剩余额度").tag(true)
                Text("已用额度").tag(false)
            }
            Toggle("显示 Token 用量统计", isOn: $settings.showTokens)
            if !settings.inMemory {
                if !RegionPolicy.macManualOnly && Paths.isSandboxed { LocalAccessRow() }
                Toggle("登录时自动启动", isOn: Binding(get: { settings.launchAtLogin },
                                                    set: { settings.launchAtLogin = $0 }))
            }
        }
        .formStyle(.grouped)
    }
}

/// 进度颜色：单色 / 按余量变色 / 自定义（预设色块 + 取色器）。
private struct ColorModeRow: View {
    @EnvironmentObject var settings: AppSettings

    private static let presets = ["#34C759", "#30D158", "#0A84FF", "#64D2FF", "#BF5AF2", "#FF9F0A", "#FF375F"]

    var body: some View {
        Picker("进度颜色", selection: $settings.colorMode) {
            ForEach(BarColorMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        if settings.colorMode == .status {
            Text("剩余 > 50% 绿色（5 小时亮绿、每周深绿），20%–50% 黄色，< 20% 红色，与 iPhone 一致。")
                .font(.caption).foregroundStyle(.secondary)
        }
        if settings.colorMode == .monochrome {
            Text("每周等长窗口显示为半透明，和 5 小时区分。").font(.caption).foregroundStyle(.secondary)
        }
        if settings.colorMode == .custom {
            Text("5 小时用所选颜色，每周等长窗口自动用深一档的同色。").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(Self.presets, id: \.self) { hex in
                    Button { settings.customColorHex = hex } label: {
                        Circle().fill(Color(hex: hex) ?? .green)
                            .frame(width: 20, height: 20)
                            .overlay(Circle().strokeBorder(.primary.opacity(
                                settings.customColorHex.uppercased() == hex ? 0.8 : 0), lineWidth: 2).padding(-3))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                ColorPicker("其他颜色", selection: Binding(
                    get: { Color(hex: settings.customColorHex) ?? .green },
                    set: { settings.customColorHex = $0.hexString }), supportsOpacity: false)
            }
        }
    }
}

private struct LocalAccessRow: View {
    @ObservedObject private var access = HomeAccess.shared
    @EnvironmentObject var store: UsageStore

    var body: some View {
        LabeledContent("本地数据访问") {
            HStack {
                Text(access.isGranted ? String(localized: "已授权（只读）") : String(localized: "未授权")).foregroundStyle(access.isGranted ? .green : .orange)
                Button(access.isGranted ? String(localized: "重新选择…") : String(localized: "授权个人文件夹…")) {
                    if access.request() { Task { await store.refresh() } }
                }
            }
        }
    }
}

// MARK: - 服务商

private struct ProvidersTab: View {
    var body: some View {
        Form {
            ForEach(ProviderKind.allCases) { ProviderSection(kind: $0) }
        }
        .formStyle(.grouped)
    }
}

private struct ProviderSection: View {
    let kind: ProviderKind
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: UsageStore
    @State private var secret = ""
    @State private var hasSecret = false
    @State private var saved = false

    var body: some View {
        Section(kind.displayName) {
            Picker("接入方式", selection: binding(\.mode)) {
                ForEach(kind.sourceModes) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            switch settings.config(kind).mode {
            case .auto:
                Text(kind.autoSourceDescription).font(.caption).foregroundStyle(.secondary)
            case .manual:
                Text(kind.manualCredentialHint).font(.caption).foregroundStyle(.secondary)
                SecureField(hasSecret ? String(localized: "已保存（留空不修改）") : String(localized: "粘贴凭据"), text: $secret)
                if kind == .codex {
                    TextField("ChatGPT-Account-Id（可选，团队空间需要）", text: binding(\.accountId))
                }
                HStack {
                    Button("保存并刷新") {
                        settings.setManualSecret(kind, secret)
                        secret = ""
                        hasSecret = true
                        saved = true
                        Task { await store.refresh() }
                    }
                    .disabled(secret.isEmpty)
                    if hasSecret {
                        Button("清除凭据", role: .destructive) {
                            settings.setManualSecret(kind, nil)
                            hasSecret = false
                            Task { await store.refresh() }
                        }
                    }
                    if saved { Text("已保存到钥匙串").font(.caption).foregroundStyle(.green) }
                }
            case .off:
                EmptyView()
            }
            if settings.config(kind).mode != .off {
                Toggle("在菜单栏显示", isOn: binding(\.showInMenuBar))
                TextField("菜单栏名称", text: binding(\.symbol), prompt: Text("默认 \(kind.symbol)，可填 C、Cl、✳︎ 等"))
            }
        }
        .onAppear { hasSecret = settings.manualSecret(kind) != nil }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<ProviderConfig, T>) -> Binding<T> {
        Binding(get: { settings.config(kind)[keyPath: keyPath] },
                set: { value in settings.update(kind) { $0[keyPath: keyPath] = value } })
    }
}

// MARK: - 账户

private struct AccountTab: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: UsageStore
    @ObservedObject private var sync = SyncService.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if sync.isSignedIn {
                Form {
                    Section("账户") {
                        LabeledContent(String(localized: "Apple 账号"), value: settings.sync.accountEmail ?? String(localized: "已登录"))
                        LabeledContent("订阅") { Text(subscriptionText).foregroundStyle(sync.entitlement?.active == true ? .green : .secondary) }
                        if sync.entitlement?.active != true {
                            #if APPSTORE
                            Text("订阅 LimitRing Pro 后，可以在 iPhone 和主屏小组件上查看这台 Mac 同步的额度。")
                                .font(.caption).foregroundStyle(.secondary)
                            #else
                            Text("在 iPhone 上安装 LimitRing 并用同一个 Apple 账号订阅 LimitRing Pro，即可在手机和小组件上查看。Mac 会先在后台上传数据，订阅后立即可见。")
                                .font(.caption).foregroundStyle(.secondary)
                            #endif
                        }
                        Button("退出登录") { Task { await sync.signOut() } }
                    }
                    #if APPSTORE
                    if sync.entitlement?.active == true {
                        Section { Link("管理订阅", destination: URL(string: "https://apps.apple.com/account/subscriptions")!) }
                    } else {
                        ProSection()
                    }
                    #endif
                    Section("同步到手机") {
                        Toggle("每次刷新后上传额度", isOn: $settings.sync.enabled)
                        TextField("设备名称", text: $settings.sync.deviceName)
                        LabeledContent("最近同步") {
                            HStack {
                                if sync.isSyncing { ProgressView().controlSize(.small) }
                                Text(sync.lastSyncAt.map { $0.formatted(date: .omitted, time: .standard) } ?? String(localized: "尚未同步"))
                            }
                        }
                        if let error = sync.lastSyncError {
                            Text(error).font(.caption).foregroundStyle(.red)
                        }
                        Button("立即同步") { Task { try? await sync.upload(store.snapshots) } }
                            .disabled(sync.isSyncing || !settings.sync.enabled)
                    }
                    if let error = sync.accountError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                }
                .formStyle(.grouped)
            } else {
                signIn
            }
        }
        .task { await sync.refreshAccount() }
    }

    /// 未登录：和 iPhone 首次打开的登录页同一套版式。
    private var signIn: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)
            HeroRings(size: 132)
                .padding(.bottom, 22)
            Text("AI 额度，一圈看清").font(.system(size: 26, weight: .bold))
            Text("登录后，Mac 每次刷新都会把剩余额度和重置时间同步到 iPhone，不上传任何登录凭据。")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 400)
                .padding(.top, 8)

            VStack(alignment: .leading, spacing: 14) {
                step("macbook", String(localized: "在这里用 Apple 账号登录"))
                step("iphone", String(localized: "在 iPhone 上的 LimitRing 用同一个 Apple 账号登录"))
                step("square.grid.2x2", String(localized: "长按 iPhone 主屏添加 LimitRing 小组件"))
            }
            .padding(.top, 26)

            Spacer(minLength: 20)

            VStack(spacing: 10) {
                DemoButton()
                #if APPSTORE
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.email]
                } onCompletion: { result in
                    Task { await sync.signIn(result) }
                }
                .signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
                .frame(width: 300, height: 40)
                Button("使用其他 Apple 账号登录") { Task { await sync.signInWithOtherAccount() } }
                    .buttonStyle(.link)
                #else
                // Developer ID distribution uses the existing web authentication flow.
                Button { Task { await sync.signInWithOtherAccount() } } label: {
                    Label("通过 Apple 登录", systemImage: "apple.logo")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 300, height: 40)
                        .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                        .background(scheme == .dark ? Color.white : Color.black,
                                    in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                #endif
                if let error = sync.accountError {
                    Text(error).font(.caption).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                HStack(spacing: 16) {
                    Link("隐私政策", destination: Links.privacy)
                    Link("帮助", destination: Links.support)
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.top, 2)
            }
            .padding(.bottom, 18)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint).frame(width: 28)
            Text(text)
        }
    }

    private var subscriptionText: String {
        guard let e = sync.entitlement else { return "—" }
        guard e.active else { return String(localized: "未订阅") }
        return e.expiresAt.map {
            let date = $0.formatted(date: .abbreviated, time: .omitted)
            return e.isRedeemed ? String(localized: "Pro · \(date) 到期") : String(localized: "Pro · \(date) 续订")
        } ?? "LimitRing Pro"
    }
}

#if APPSTORE
/// Mac App Store 版的订阅入口，和 iPhone 共用同一组产品。
private struct ProSection: View {
    @ObservedObject private var subs = Subscriptions.shared

    var body: some View {
        Section("LimitRing Pro") {
            if subs.products.isEmpty {
                if let error = subs.loadError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            ForEach(subs.products, id: \.id) { product in
                LabeledContent {
                    Button("订阅") { Task { await subs.purchase(product) } }
                        .disabled(subs.isPurchasing)
                } label: {
                    Text(verbatim: "\(product.isYearly ? String(localized: "年度") : String(localized: "月度")) · \(product.priceLabel)")
                    if let trial = product.trialLabel { Text("\(trial)，然后 \(product.priceLabel)") }
                }
            }
            HStack {
                Button("恢复购买") { Task { await subs.restore() } }
                    .disabled(subs.isPurchasing)
                if subs.isPurchasing { ProgressView().controlSize(.small) }
                if let message = subs.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("订阅会自动续期，可随时在 App Store 账户设置中取消；取消需在当前周期结束前至少 24 小时完成。")
                HStack(spacing: 16) {
                    Link("使用条款", destination: Links.terms)
                    Link("隐私政策", destination: Links.privacy)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .task { await subs.loadProducts() }
    }
}
#endif

// MARK: - 手动条目

struct ManualTab: View {
    @EnvironmentObject var settings: AppSettings
    @State private var selection: UUID?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(settings.manualEntries) { Text($0.name).tag($0.id) }
                }
                Divider()
                HStack(spacing: 4) {
                    Button {
                        let entry = ManualEntry()
                        settings.manualEntries.append(entry)
                        selection = entry.id
                    } label: { Image(systemName: "plus") }
                    Button {
                        settings.manualEntries.removeAll { $0.id == selection }
                        selection = settings.manualEntries.first?.id
                    } label: { Image(systemName: "minus") }
                    .disabled(selection == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(6)
            }
            .frame(minWidth: 150, maxWidth: 180)

            if let index = settings.manualEntries.firstIndex(where: { $0.id == selection }) {
                ManualEntryEditor(entry: $settings.manualEntries[index])
            } else {
                VStack(spacing: 8) {
                    Text("手动条目").font(.headline)
                    Text("手动录入")
                        .multilineTextAlignment(.center).font(.caption).foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct ManualEntryEditor: View {
    @Binding var entry: ManualEntry

    private static let periods: [(String, Int)] = [
        (String(localized: "不循环"), 0), (String(localized: "5 小时"), 18_000), (String(localized: "每天"), 86_400), (String(localized: "每周"), 604_800), (String(localized: "每 30 天"), 2_592_000),
    ]

    var body: some View {
        Form {
            Section("基本信息") {
                TextField("名称", text: $entry.name)
                TextField("菜单栏名称", text: $entry.symbol)
                TextField("套餐（可选）", text: $entry.plan)
                TextField("备注（可选）", text: $entry.note)
                Toggle("在菜单栏显示", isOn: $entry.showInMenuBar)
            }
            ForEach($entry.windows) { $w in
                Section {
                    TextField("名称", text: $w.label)
                    HStack {
                        Slider(value: $w.usedPercent, in: 0...100, step: 1) { Text("已用") }
                        Text("\(Int(w.usedPercent))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                    Picker("周期", selection: $w.periodSeconds) {
                        ForEach(Self.periods, id: \.1) { Text($0.0).tag($0.1) }
                    }
                    Toggle("设置重置时间", isOn: $w.hasReset)
                    if w.hasReset {
                        DatePicker("下次重置", selection: $w.resetsAt)
                    }
                    Button("删除此窗口", role: .destructive) {
                        entry.windows.removeAll { $0.id == w.id }
                    }
                } header: {
                    Text("额度窗口：\(w.label)")
                }
            }
            Section {
                Button("添加额度窗口") { entry.windows.append(ManualWindow()) }
            }
            Section("Token 用量（可选）") {
                TextField("今日", value: $entry.tokensToday, format: .number)
                TextField("近 7 天", value: $entry.tokensWeek, format: .number)
            }
        }
        .formStyle(.grouped)
    }
}
