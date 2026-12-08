import StoreKit

/// LimitRing Pro 订阅（StoreKit 2）。交易一律上传服务器校验，订阅状态以服务器为准，
/// 这样同一个 Apple 账号登录的 Mac 也能知道已订阅。
@MainActor
final class Store: ObservableObject {
    @Published private(set) var products: [Product] = []
    @Published private(set) var loadError: String?
    @Published private(set) var isPurchasing = false

    private var updates: Task<Void, Never>?
    /// 服务器确认后回调（更新 AppModel 的订阅状态）。
    var onEntitlement: (MeResponse) -> Void = { _ in }

    init() {
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                await self?.handle(result)
            }
        }
    }

    deinit { updates?.cancel() }

    func loadProducts() async {
        guard products.isEmpty else { return }
        do {
            let loaded = try await Product.products(for: Product.limitRingIds)
            products = loaded.sorted { Product.limitRingIds.firstIndex(of: $0.id) ?? 0 < Product.limitRingIds.firstIndex(of: $1.id) ?? 0 }
            loadError = loaded.isEmpty ? String(localized: "暂时无法获取订阅价格，请稍后再试") : nil
        } catch {
            loadError = String(localized: "暂时无法获取订阅价格：\(error.localizedDescription)")
        }
    }

    /// 购买；appAccountToken 绑定服务器上的用户 id，服务器据此把订阅归到这个账号。
    func purchase(_ product: Product, userId: String) async throws {
        isPurchasing = true
        defer { isPurchasing = false }
        var options: Set<Product.PurchaseOption> = []
        if let uuid = UUID(uuidString: userId) { options.insert(.appAccountToken(uuid)) }
        switch try await product.purchase(options: options) {
        case .success(let result): try await upload(result)
        case .pending, .userCancelled: break
        @unknown default: break
        }
    }

    /// 恢复购买：同步 App Store 后把当前有效的订阅交易都上传一遍。
    func restore() async throws {
        try await AppStore.sync()
        var found = false
        for await result in Transaction.currentEntitlements {
            try await upload(result)
            found = true
        }
        if !found { throw APIError.message(String(localized: "没有找到有效的订阅")) }
    }

    /// 静默补传：服务器认为没订阅时，把本机 StoreKit 里仍然有效的订阅交易再传一次。
    /// 自动续订发生在 App 没运行时，服务器可能没收到续订（通知丢失），这里补上；不弹 App Store 登录框。
    /// 返回是否上传了交易。
    @discardableResult
    func syncCurrentEntitlements() async -> Bool {
        var uploaded = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let tx) = result, Product.limitRingIds.contains(tx.productID), tx.revocationDate == nil else { continue }
            if (try? await upload(result)) != nil { uploaded = true }
        }
        return uploaded
    }

    private func handle(_ result: VerificationResult<Transaction>) async {
        try? await upload(result)
    }

    private func upload(_ result: VerificationResult<Transaction>) async throws {
        guard case .verified(let transaction) = result else { throw APIError.message(String(localized: "App Store 交易校验失败")) }
        let me = try await APIClient.uploadPurchase(signedTransaction: result.jwsRepresentation)
        await transaction.finish()
        onEntitlement(me)
    }
}

extension RegionPolicy {
    /// 读取当前 App Store 店面写入 App Group（小组件也据此判断），并持续监听切换；
    /// 是否中国大陆版的判断变了就调用 onChange。
    static func watchStorefront(onChange: @MainActor @escaping () -> Void) async {
        #if DEBUG
        // 仅调试：启动环境变量 LIMITRING_STOREFRONT=CHN 模拟中国大陆店面。
        if let code = ProcessInfo.processInfo.environment["LIMITRING_STOREFRONT"], !code.isEmpty {
            save(code, onChange: onChange)
            return
        }
        #endif
        if let current = await Storefront.current { save(current.countryCode, onChange: onChange) }
        for await update in Storefront.updates { save(update.countryCode, onChange: onChange) }
    }

    private static func save(_ code: String, onChange: @MainActor @escaping () -> Void) {
        guard SyncStore.defaults.string(forKey: storefrontKey) != code else { return }
        let before = isChinaStorefront
        SyncStore.defaults.set(code, forKey: storefrontKey)
        if isChinaStorefront != before { Task { @MainActor in onChange() } }
    }
}
