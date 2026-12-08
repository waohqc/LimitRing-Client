import StoreKit
import SwiftUI

/// 订阅方案，从主界面的示例数据横幅打开（sheet）；订阅成功后自动关闭。
struct PaywallView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: Store
    @State private var selected: String?
    @State private var restoring = false
    @State private var restoreMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    hero
                    features
                    plans
                    VStack(spacing: 10) {
                        purchaseButton
                        if let error = model.error {
                            Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                        }
                        Button(restoring ? String(localized: "正在恢复…") : String(localized: "恢复购买")) {
                            restoring = true
                            Task {
                                restoreMessage = await model.restore()
                                restoring = false
                            }
                        }
                        .font(.subheadline).disabled(restoring)
                        if let restoreMessage { Text(restoreMessage).font(.footnote).foregroundStyle(.secondary) }
                    }
                    legal
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("LimitRing Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel(Text("关闭"))
                }
            }
            .onChange(of: model.isSubscribed) { _, subscribed in if subscribed { dismiss() } }
            .task {
                await store.loadProducts()
                if selected == nil { selected = store.products.first(where: \.isYearly)?.id ?? store.products.first?.id }
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 14) {
            HeroRings(size: 120)
            if model.entitlement?.isExpired == true, let date = model.entitlement?.expiresAt {
                Text("续订 LimitRing Pro").font(.title2.weight(.bold))
                Text("你的订阅已于 \(date.formatted(date: .abbreviated, time: .omitted)) 到期。续订后立即恢复 iPhone 和主屏小组件。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else {
                Text("解锁 iPhone 与小组件").font(.title2.weight(.bold))
                Text("Mac 已在后台同步额度，订阅后立即在这里和主屏小组件查看。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(.top, 8)
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 14) {
            feature("square.grid.2x2.fill", String(localized: "主屏与锁屏小组件"), String(localized: "5 小时与每周额度一眼可见，每 15 分钟自动刷新"))
            feature("laptopcomputer.and.iphone", String(localized: "多台 Mac 同步"), String(localized: "同一个 Apple 账号下的所有 Mac 都能查看和切换"))
            feature("flame.fill", String(localized: "快重置提醒"), String(localized: "额度还剩很多又快要重置时提醒你抓紧用"))
            feature("lock.shield.fill", String(localized: "凭据不出 Mac"), String(localized: "只同步百分比和重置时间，登录凭据始终留在本机"))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private func feature(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.green).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var plans: some View {
        if store.products.isEmpty {
            if let error = store.loadError {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        } else {
            VStack(spacing: 10) {
                ForEach(store.products, id: \.id) { product in
                    PlanRow(product: product, selected: selected == product.id, badge: badge(for: product))
                        .onTapGesture { selected = product.id }
                }
            }
        }
    }

    /// 年付相对月付省多少。
    private func badge(for product: Product) -> String? {
        guard product.isYearly, let monthly = store.products.first(where: { !$0.isYearly && $0.subscription?.subscriptionPeriod.unit == .month }),
              monthly.price > 0 else { return nil }
        let saving = 1 - (product.price as NSDecimalNumber).doubleValue / ((monthly.price as NSDecimalNumber).doubleValue * 12)
        return saving >= 0.05 ? String(localized: "省 \(Int((saving * 100).rounded()))%") : nil
    }

    private var purchaseButton: some View {
        let product = store.products.first { $0.id == selected }
        return Button {
            guard let product else { return }
            Task { await model.purchase(product) }
        } label: {
            Group {
                if store.isPurchasing {
                    ProgressView().tint(.white)
                } else {
                    Text(product?.trialLabel.map { String(localized: "\($0)，然后 \(product!.priceLabel)") } ?? String(localized: "订阅"))
                }
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 16))
        .tint(Color(red: 0.13, green: 0.68, blue: 0.40))
        .disabled(product == nil || store.isPurchasing)
    }

    private var legal: some View {
        VStack(spacing: 6) {
            Text("订阅会自动续期，可随时在系统设置中取消；取消需在当前周期结束前至少 24 小时完成。")
                .multilineTextAlignment(.center)
            HStack(spacing: 16) {
                Link("使用条款", destination: Links.terms)
                Link("隐私政策", destination: Links.privacy)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

private struct PlanRow: View {
    var product: Product
    var selected: Bool
    var badge: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selected ? Color(red: 0.13, green: 0.68, blue: 0.40) : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(product.isYearly ? String(localized: "年度") : String(localized: "月度")).font(.headline)
                    if let badge {
                        Text(badge).font(.caption2.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(.orange))
                    }
                }
                if let trial = product.trialLabel { Text(trial).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(product.priceLabel).font(.headline).monospacedDigit()
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(selected ? Color(red: 0.13, green: 0.68, blue: 0.40) : .clear, lineWidth: 2))
        .contentShape(Rectangle())
    }
}
