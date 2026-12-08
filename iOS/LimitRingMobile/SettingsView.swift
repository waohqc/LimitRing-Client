import AuthenticationServices
import StoreKit
import SwiftUI
import WidgetKit

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var showManage = false
    @State private var confirmDelete = false
    @State private var message: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(String(localized: "Apple 账号"), value: model.email ?? String(localized: "已登录"))
                    LabeledContent("订阅", value: subscriptionText)
                    // 兑换码开通的时长不是 App Store 订阅，没有可管理的内容。
                    if model.isSubscribed, model.entitlement?.isRedeemed != true {
                        Button("管理订阅") { showManage = true }
                    }
                    Button("恢复购买") {
                        working = true
                        Task {
                            message = await model.restore() ?? String(localized: "已恢复订阅")
                            working = false
                        }
                    }
                    .disabled(working)
                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text("账户")
                } footer: {
                    Text("在 Mac 版 LimitRing 的 设置 → 账户 中用同一个 Apple 账号登录，额度就会自动同步到这里。")
                }

                Section {
                    NavigationLink("显示的服务") { ProviderOrderView() }
                } footer: {
                    Text("调整服务的顺序或隐藏不需要的服务，App 和小组件同时生效。")
                }

                Section("关于") {
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")
                    Link("隐私政策", destination: Links.privacy)
                    Link("帮助与反馈", destination: Links.support)
                    Text("小组件每 15 分钟自动刷新；打开 App 时会立即刷新。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !RegionPolicy.isChinaStorefront {
                        Text("Claude、ChatGPT、Grok、Gemini 等为各自公司的商标，LimitRing 与这些公司无关联。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("退出登录") {
                        Task {
                            await model.signOut()
                            dismiss()
                        }
                    }
                    Button("删除账户", role: .destructive) { confirmDelete = true }
                } footer: {
                    Text("删除账户会立即清除服务器上的账户、同步数据和订阅记录。App Store 订阅需要在系统设置中单独取消。")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .manageSubscriptionsSheet(isPresented: $showManage)
            .confirmationDialog("删除账户？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除账户", role: .destructive) {
                    Task {
                        do {
                            try await model.deleteAccount()
                            dismiss()
                        } catch {
                            message = error.localizedDescription
                        }
                    }
                }
            } message: {
                Text("账户和所有同步数据将被永久删除，无法恢复。")
            }
        }
    }

    private var subscriptionText: String {
        guard let e = model.entitlement, e.active else {
            if let e = model.entitlement, e.isExpired, let date = e.expiresAt {
                return String(localized: "已于 \(date.formatted(date: .abbreviated, time: .omitted)) 到期")
            }
            return String(localized: "未订阅")
        }
        guard let expires = e.expiresAt else { return "LimitRing Pro" }
        let date = expires.formatted(date: .abbreviated, time: .omitted)
        return e.isRedeemed ? String(localized: "Pro · \(date) 到期") : String(localized: "Pro · \(date) 续订")
    }
}

/// 拖动排序、开关显示；顺序存在 App Group，小组件也遵循。
struct ProviderOrderView: View {
    @EnvironmentObject var model: AppModel
    @State private var items: [ProviderUsage] = []
    @State private var hidden = SyncStore.hiddenProviders

    var body: some View {
        List {
            if items.isEmpty {
                Text("还没有同步数据，Mac 上传后这里会列出所有服务。").foregroundStyle(.secondary)
            }
            ForEach(items) { p in
                HStack(spacing: 12) {
                    ProviderBadge(provider: p, size: 28)
                    Text(p.name)
                    Spacer()
                    Toggle(p.name, isOn: Binding(
                        get: { !hidden.contains(p.id) },
                        set: { on in
                            if on { hidden.remove(p.id) } else { hidden.insert(p.id) }
                            save()
                        }))
                    .labelsHidden()
                }
            }
            .onMove { from, to in
                items.move(fromOffsets: from, toOffset: to)
                save()
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("显示的服务")
        .onAppear {
            // 所有设备里出现过的服务，按当前顺序排列（包括已隐藏的）。
            var seen = Set<String>(), all: [ProviderUsage] = []
            for d in model.devices { for p in d.providers where seen.insert(p.id).inserted { all.append(p) } }
            let saved = SyncStore.hiddenProviders
            SyncStore.hiddenProviders = []
            items = SyncStore.arrange(all)
            SyncStore.hiddenProviders = saved
        }
    }

    private func save() {
        SyncStore.providerOrder = items.map(\.id)
        SyncStore.hiddenProviders = hidden
        model.objectWillChange.send()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// 首次打开：介绍 + 通过 Apple 登录。
struct OnboardingView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            HeroRings(size: 168)
                .padding(.bottom, 28)
            Text("AI 额度，一圈看清").font(.largeTitle.weight(.bold))
            Text(RegionPolicy.isChinaStorefront
                 ? String(localized: "AI 服务的 5 小时与每周剩余额度，在 iPhone 和主屏小组件上随时查看。")
                 : String(localized: "Claude、ChatGPT、Gemini、Grok 的 5 小时与每周剩余额度，在 iPhone 和主屏小组件上随时查看。"))
                .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.top, 10).padding(.horizontal, 24)

            VStack(alignment: .leading, spacing: 16) {
                step("macbook", String(localized: "在 Mac 上安装 LimitRing，用 Apple 账号登录"))
                step("iphone", String(localized: "在这里用同一个 Apple 账号登录"))
                step("square.grid.2x2", String(localized: "长按主屏添加 LimitRing 小组件"))
            }
            .padding(.top, 36).padding(.horizontal, 32)

            Spacer(minLength: 24)

            VStack(spacing: 12) {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.email]
                } onCompletion: { result in
                    Task { await model.signIn(result) }
                }
                .signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
                .frame(height: 52)
                .disabled(model.isLoading)
                Button("使用其他 Apple 账号登录") { Task { await model.signInWithOtherAccount() } }
                    .font(.subheadline)
                    .disabled(model.isLoading)
                if model.isLoading { ProgressView() }
                if let error = model.error {
                    Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                }
                HStack(spacing: 16) {
                    Link("隐私政策", destination: Links.privacy)
                    Link("帮助", destination: Links.support)
                }
                .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24).padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
    }

    private func step(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.tint).frame(width: 30)
            Text(text).font(.subheadline)
        }
    }
}
