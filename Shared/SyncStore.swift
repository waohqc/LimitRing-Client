import Foundation
import Security

enum Links {
    static let privacy = URL(string: "https://guozhiyanji.cn/limitring/privacy")!
    static let support = URL(string: "https://guozhiyanji.cn/limitring/support")!
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
}

/// App 与小组件共享的账户和缓存。
/// - 会话 token 存在共享钥匙串访问组（keychain-access-groups），App 和小组件都能读（仅 iOS 使用）。
/// - 其它非敏感状态和缓存放在 App Group。iOS 从服务器拉取后写入；Mac 由菜单栏 App 每次刷新后直接写入本机数据。
enum SyncStore {
    #if os(macOS)
    /// macOS 用带 Team ID 前缀的 App Group，直接下载版不需要描述文件也能用。
    static let appGroup = "2XT3Q77876.com.feisifante.limitring"
    #else
    static let appGroup = "group.com.feisifante.limitring"
    #endif
    static let keychainGroup = "2XT3Q77876.com.feisifante.limitring.shared"
    static let productionServer = URL(string: "https://guozhiyanji.cn/limitring")!

    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    private static let deviceKey = "ui.selectedDeviceId"
    private static let emailKey = "account.email"
    private static let userIdKey = "account.userId"
    private static let entitlementKey = "account.entitlement"
    private static let serverOverrideKey = "debug.serverURL"

    static var serverURL: URL {
        #if DEBUG
        if let raw = defaults.string(forKey: serverOverrideKey), let url = URL(string: raw) { return url }
        #endif
        return productionServer
    }

    // MARK: 会话

    static var sessionToken: String? {
        get { SharedKeychain.get("session") }
        set { SharedKeychain.set("session", newValue) }
    }

    static var isSignedIn: Bool { sessionToken != nil }

    static var userId: String? {
        get { defaults.string(forKey: userIdKey) }
        set { defaults.set(newValue, forKey: userIdKey) }
    }

    static var email: String? {
        get { defaults.string(forKey: emailKey) }
        set { defaults.set(newValue, forKey: emailKey) }
    }

    /// 最近一次从服务器得知的订阅状态（离线时用）。
    static var entitlement: Entitlement? {
        get { defaults.data(forKey: entitlementKey).flatMap { try? SnapshotResponse.decoder.decode(Entitlement.self, from: $0) } }
        set { defaults.set(newValue.flatMap { try? SnapshotResponse.encoder.encode($0) }, forKey: entitlementKey) }
    }

    static func saveAccount(_ me: MeResponse) {
        userId = me.user.id
        email = me.user.email
        entitlement = me.entitlement
    }

    static func signOut() {
        sessionToken = nil
        userId = nil
        email = nil
        entitlement = nil
        selectedDeviceId = nil
        try? FileManager.default.removeItem(at: cacheURL)
    }

    static var selectedDeviceId: String? {
        get { defaults.string(forKey: deviceKey) }
        set { defaults.set(newValue, forKey: deviceKey) }
    }

    // MARK: 显示的服务（顺序和显隐，App 与小组件共用）

    private static let orderKey = "ui.providerOrder"
    private static let hiddenKey = "ui.hiddenProviders"

    static var providerOrder: [String] {
        get { defaults.stringArray(forKey: orderKey) ?? [] }
        set { defaults.set(newValue, forKey: orderKey) }
    }

    static var hiddenProviders: Set<String> {
        get { Set(defaults.stringArray(forKey: hiddenKey) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: hiddenKey) }
    }

    /// 按用户排序（没排过的保持原顺序排在后面），去掉隐藏的。
    static func arrange(_ providers: [ProviderUsage]) -> [ProviderUsage] {
        let order = providerOrder, hidden = hiddenProviders
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return providers.enumerated()
            .filter { !hidden.contains($0.element.id) }
            .sorted { (rank[$0.element.id] ?? order.count + $0.offset) < (rank[$1.element.id] ?? order.count + $1.offset) }
            .map(\.element)
    }

    #if DEBUG
    /// 仅调试：启动环境变量 LIMITRING_SERVER 指向本地服务器，LIMITRING_SESSION 预置会话。
    static func applyDebugOverrides() {
        let env = ProcessInfo.processInfo.environment
        if let url = env["LIMITRING_SERVER"], !url.isEmpty { defaults.set(url, forKey: serverOverrideKey) }
        if let token = env["LIMITRING_SESSION"], !token.isEmpty { sessionToken = token }
        if let code = env["LIMITRING_STOREFRONT"], !code.isEmpty { defaults.set(code, forKey: RegionPolicy.storefrontKey) }
    }
    #endif

    // MARK: 缓存最近一次成功的 GET 结果

    private static var cacheURL: URL {
        let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("snapshot-cache.json")
    }

    struct Cached {
        var response: SnapshotResponse
        var fetchedAt: Date
    }

    static func loadCache() -> Cached? {
        guard let data = try? Data(contentsOf: cacheURL),
              var response = try? SnapshotResponse.decode(data) else { return nil }
        if RegionPolicy.macManualOnly {
            for i in response.devices.indices {
                response.devices[i].providers.removeAll { !$0.id.hasPrefix("manual-") }
            }
        }
        let fetchedAt = (try? cacheURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        return Cached(response: response, fetchedAt: fetchedAt)
    }

    static func saveCache(_ response: SnapshotResponse) {
        guard let data = try? response.encoded() else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    static func clearCache() {
        try? FileManager.default.removeItem(at: cacheURL)
    }
}

/// 共享钥匙串（App 与小组件同一个访问组）。
enum SharedKeychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "LimitRing",
         kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: SyncStore.keychainGroup]
    }

    static func get(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ account: String, _ value: String?) {
        SecItemDelete(query(account) as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var q = query(account)
        q[kSecValueData as String] = Data(value.utf8)
        // 小组件在锁屏后也要能刷新。
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
}
