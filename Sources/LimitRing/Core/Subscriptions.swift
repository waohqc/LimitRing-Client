import StoreKit

/// Mac App Store 版的 LimitRing Pro 购买（StoreKit 2），和 iPhone 共用同一组订阅产品。
/// 交易一律交给服务器校验，订阅状态以 SyncService.entitlement 为准。
@MainActor
final class Subscriptions: ObservableObject {
    static let shared = Subscriptions()

    @Published private(set) var products: [Product] = []
    @Published private(set) var loadError: String?
    @Published private(set) var isPurchasing = false
    @Published var message: String?

    private var updates: Task<Void, Never>?

    /// App 启动时调用：在别处续订、退款或家人共享的交易也会传到这里。
    func start() {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                try? await self?.upload(result)
            }
        }
    }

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

    func purchase(_ product: Product) async {
        isPurchasing = true
        message = nil
        defer { isPurchasing = false }
        var options: Set<Product.PurchaseOption> = []
        if let uuid = SyncService.shared.userId.flatMap(UUID.init(uuidString:)) { options.insert(.appAccountToken(uuid)) }
        do {
            if case .success(let result) = try await product.purchase(options: options) {
                try await upload(result)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    /// 恢复购买：同步 App Store 后把当前有效的订阅交易都交给服务器。
    func restore() async {
        message = nil
        do {
            try await AppStore.sync()
            var found = false
            for await result in Transaction.currentEntitlements {
                try await upload(result)
                found = true
            }
            message = found ? String(localized: "已恢复订阅") : String(localized: "没有找到有效的订阅")
        } catch {
            message = error.localizedDescription
        }
    }

    private func upload(_ result: VerificationResult<Transaction>) async throws {
        guard case .verified(let transaction) = result else { throw ProviderError(String(localized: "App Store 交易校验失败")) }
        try await SyncService.shared.uploadPurchase(result.jwsRepresentation)
        await transaction.finish()
    }
}
