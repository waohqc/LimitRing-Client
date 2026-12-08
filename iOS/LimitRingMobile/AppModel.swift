import AuthenticationServices
import StoreKit
import SwiftUI
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var response: SnapshotResponse?
    /// 最近一次成功拉取的时间；离线时用来标注“x 分钟前”。
    @Published private(set) var fetchedAt: Date?
    @Published private(set) var error: String?
    @Published private(set) var isLoading = false
    @Published private(set) var isOffline = false
    @Published private(set) var isSignedIn = SyncStore.isSignedIn
    @Published private(set) var email = SyncStore.email
    @Published private(set) var entitlement = SyncStore.entitlement
    @Published var selectedDeviceId: String? = SyncStore.selectedDeviceId {
        didSet { SyncStore.selectedDeviceId = selectedDeviceId }
    }

    let store = Store()

    init() {
        store.onEntitlement = { [weak self] me in self?.apply(me) }
        #if DEBUG
        if Self.isDemo {
            fetchedAt = Date()
            isSignedIn = true
            // 再加 `-demoPaywall` 显示付费墙（从 Xcode 运行才会加载 LimitRing.storekit 里的价格）。
            entitlement = ProcessInfo.processInfo.arguments.contains("-demoPaywall")
                ? Entitlement(active: false)
                : Entitlement(active: true, productId: "demo", expiresAt: Date().addingTimeInterval(30 * 86400))
            return
        }
        #endif
        if let cached = SyncStore.loadCache() {
            response = cached.response
            fetchedAt = cached.fetchedAt
        }
    }

    #if DEBUG
    /// 仅调试：启动参数 `-demoData` 用内置演示数据截图，不联网。
    static let isDemo = ProcessInfo.processInfo.arguments.contains("-demoData")
    #endif

    var isSubscribed: Bool { entitlement?.active == true }

    /// 没有有效订阅时，主界面用示例数据预览，顶部提示订阅或续订。
    var isPreview: Bool { !isSubscribed }

    /// 预览，或调试截图模式（`-demoData`），都显示示例数据。
    private var usesDemo: Bool {
        #if DEBUG
        if Self.isDemo { return true }
        #endif
        return isPreview
    }

    /// 预览用的示例数据（启动时生成一次，重置时间相对启动时刻）。
    private let demoGlobal = SnapshotResponse.demo(now: Date(), china: false)
    private let demoChina = SnapshotResponse.demo(now: Date(), china: true)
    /// 中国大陆版的示例数据用国产模型；店面在启动后才取到，所以每次按当前店面挑选。
    private var demoResponse: SnapshotResponse { RegionPolicy.isChinaStorefront ? demoChina : demoGlobal }

    var devices: [DeviceSnapshot] {
        ((usesDemo ? demoResponse : response)?.devices ?? [])
            .sorted { $0.capturedAt > $1.capturedAt }
    }

    /// 用户选过的设备；没选过或已不存在时用最新的。
    var device: DeviceSnapshot? {
        let wanted = isPreview ? previewDeviceId : selectedDeviceId
        return devices.first { $0.deviceId == wanted } ?? devices.first
    }

    /// App Store 店面变了（例如切换到中国大陆账号）：重新渲染并刷新小组件。
    func storefrontChanged() {
        objectWillChange.send()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func selectDevice(_ id: String) {
        // 预览时切换示例设备不写入设置，免得小组件跟着去找一台不存在的 Mac。
        if isPreview { previewDeviceId = id } else { selectedDeviceId = id }
    }

    @Published private var previewDeviceId: String?

    // MARK: 刷新

    func refresh() async {
        #if DEBUG
        if Self.isDemo { return }
        #endif
        guard isSignedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let r = try await APIClient.fetch()
            response = r
            fetchedAt = Date()
            if let e = r.entitlement { entitlement = e }
            error = nil
            isOffline = false
            WidgetCenter.shared.reloadAllTimelines()
        } catch APIError.unauthorized {
            signOutLocally()
        } catch APIError.subscriptionRequired {
            response = nil
            entitlement = SyncStore.entitlement
            error = nil
            await refreshAccount()
        } catch is CancellationError {
            // 下拉刷新被打断或 App 退到后台：不算离线，保持原状态。
        } catch {
            self.error = error.localizedDescription
            isOffline = true
        }
    }

    /// 登录后或回到前台时更新账户与订阅状态。
    func refreshAccount() async {
        #if DEBUG
        if Self.isDemo { return }
        #endif
        guard isSignedIn else { return }
        do {
            let me = try await APIClient.me()
            apply(me)
            // 服务器显示没订阅：可能是 App 没运行时自动续订、服务器没收到。把本机仍有效的订阅交易补传一次。
            if !me.entitlement.active { await store.syncCurrentEntitlements() }
        } catch APIError.unauthorized {
            signOutLocally()
        } catch {}
    }

    func apply(_ me: MeResponse) {
        email = me.user.email
        let becameActive = !isSubscribed && me.entitlement.active
        entitlement = me.entitlement
        WidgetCenter.shared.reloadAllTimelines()
        if becameActive { Task { await refresh() } }
    }

    // MARK: 账户

    func signIn(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken, let token = String(data: tokenData, encoding: .utf8) else {
                error = String(localized: "Apple 没有返回登录凭证")
                return
            }
            let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
            await finishSignIn { try await APIClient.signInWithApple(identityToken: token, authorizationCode: code) }
        case .failure(let e):
            if (e as? ASAuthorizationError)?.code != .canceled { error = String(localized: "Apple 登录失败：\(e.localizedDescription)") }
        }
    }

    /// 网页登录，可以用本机以外的 Apple 账号。
    func signInWithOtherAccount() async {
        do {
            guard let grant = try await WebAppleSignIn.run() else { return }
            await finishSignIn { try await APIClient.exchangeWebSignIn(code: grant.code, verifier: grant.verifier) }
        } catch {
            self.error = error.localizedDescription
        }
    }


    private func finishSignIn(_ call: () async throws -> AuthResponse) async {
        isLoading = true
        do {
            let auth = try await call()
            error = nil
            isSignedIn = true
            email = auth.user.email
            entitlement = auth.entitlement
            isLoading = false
            await refresh()
        } catch {
            isLoading = false
            self.error = error.localizedDescription
        }
    }

    func signOut() async {
        await APIClient.logout()
        signOutLocally()
    }

    func deleteAccount() async throws {
        try await APIClient.deleteAccount()
        signOutLocally()
    }

    private func signOutLocally() {
        SyncStore.signOut()
        isSignedIn = false
        email = nil
        entitlement = nil
        response = nil
        fetchedAt = nil
        error = nil
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: 订阅

    func purchase(_ product: Product) async {
        guard let userId = SyncStore.userId else { return }
        do {
            try await store.purchase(product, userId: userId)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func restore() async -> String? {
        do {
            try await store.restore()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

extension SnapshotResponse {
    static func demo(now: Date, china: Bool) -> SnapshotResponse {
        func w(_ id: String, _ label: String, used: Double, in seconds: TimeInterval, window: Int) -> QuotaWindow {
            QuotaWindow(id: id, label: label, usedPercent: used, resetsAt: now.addingTimeInterval(seconds), windowSeconds: window)
        }
        func t(_ input: Int, _ output: Int, _ read: Int, _ write: Int) -> TokenSummary.Bucket {
            .init(input: input, output: output, cacheRead: read, cacheWrite: write)
        }
        let claudeTokens = TokenSummary(fiveHour: t(310_000, 92_000, 21_400_000, 680_000), today: t(1_200_000, 410_000, 86_300_000, 2_100_000),
                                        week: t(6_800_000, 2_300_000, 452_000_000, 11_500_000),
                                        weekByModel: [.init(model: "claude-opus-4-5", tokens: t(4_100_000, 1_500_000, 301_000_000, 7_900_000)),
                                                      .init(model: "claude-sonnet-4-5", tokens: t(2_700_000, 800_000, 151_000_000, 3_600_000))])
        let codexTokens = TokenSummary(fiveHour: t(2_100_000, 190_000, 51_800_000, 0), today: t(3_400_000, 320_000, 88_000_000, 0),
                                       week: t(19_600_000, 1_700_000, 684_700_000, 0),
                                       weekByModel: [.init(model: "gpt-5-codex", tokens: t(19_600_000, 1_700_000, 684_700_000, 0))])
        var providers = [
            ProviderUsage(id: "claude", name: "Claude", account: "alex@example.com", plan: "Max", error: nil, windows: [
                w("fiveHour", String(localized: "5 小时"), used: 18, in: 64 * 60, window: 18_000),
                w("weekly", String(localized: "每周"), used: 46, in: 55 * 3600, window: 604_800),
                w("weekly_opus", String(localized: "每周 · Opus"), used: 71, in: 55 * 3600, window: 604_800),
            ]),
            ProviderUsage(id: "codex", name: "GPT", account: "alex.work@example.com", plan: "Plus", error: nil, windows: [
                w("fiveHour", String(localized: "5 小时"), used: 63, in: 159 * 60, window: 18_000),
                w("weekly", String(localized: "每周"), used: 34, in: 116 * 3600, window: 604_800),
            ]),
            ProviderUsage(id: "gemini", name: "Gemini", account: "alex@example.com", plan: "Free", error: nil, windows: [
                w("pro", String(localized: "Pro · 每天"), used: 40, in: 9 * 3600, window: 86_400),
                w("flash", String(localized: "Flash · 每天"), used: 12, in: 9 * 3600, window: 86_400),
            ]),
            ProviderUsage(id: "grok", name: "Grok", error: nil, windows: [
                w("credits", String(localized: "本月 Credits"), used: 86, in: 19 * 3600, window: 2_592_000),
            ]),
            ProviderUsage(id: "manual-1", name: "Cursor", error: nil, windows: [
                w("monthly", String(localized: "本月请求"), used: 52, in: 12 * 86400, window: 2_592_000),
            ]),
        ]
        providers[0].source = String(localized: "自动 · Claude Code 凭据")
        providers[0].tokens = claudeTokens
        providers[1].source = String(localized: "自动 · Codex CLI 凭据")
        providers[1].tokens = codexTokens
        providers[2].source = String(localized: "自动 · Gemini CLI 凭据")
        if china { providers = SampleProviders.china(now: now) }
        return SnapshotResponse(serverTime: now, devices: [
            DeviceSnapshot(deviceId: "demo-mac", deviceName: String(localized: "Alex 的 MacBook Pro"),
                           capturedAt: now.addingTimeInterval(-120), receivedAt: now, providers: providers),
            DeviceSnapshot(deviceId: "demo-mini", deviceName: "Mac mini",
                           capturedAt: now.addingTimeInterval(-3600), receivedAt: now, providers: Array(providers.prefix(1))),
        ])
    }
}
