import StoreKit

/// LimitRing Pro 订阅产品，iPhone 和 Mac App Store 版共用（通用购买，同一个 App 记录）。
extension Product {
    static let limitRingIds = ["com.feisifante.limitring.pro.yearly", "com.feisifante.limitring.pro.monthly"]

    var isYearly: Bool { subscription?.subscriptionPeriod.unit == .year }

    /// “¥98/年”“¥12/月”
    var priceLabel: String {
        guard let period = subscription?.subscriptionPeriod else { return displayPrice }
        let n = period.value
        return switch period.unit {
        case .year: n > 1 ? String(localized: "\(displayPrice)/\(n) 年") : String(localized: "\(displayPrice)/年")
        case .month: n > 1 ? String(localized: "\(displayPrice)/\(n) 个月") : String(localized: "\(displayPrice)/月")
        case .week: n > 1 ? String(localized: "\(displayPrice)/\(n) 周") : String(localized: "\(displayPrice)/周")
        default: n > 1 ? String(localized: "\(displayPrice)/\(n) 天") : String(localized: "\(displayPrice)/天")
        }
    }

    /// 首次订阅的免费试用说明，例如“免费试用 7 天”。
    var trialLabel: String? {
        guard let offer = subscription?.introductoryOffer, offer.paymentMode == .freeTrial else { return nil }
        let n = offer.period.value
        return switch offer.period.unit {
        case .day: String(localized: "免费试用 \(n) 天")
        case .week: String(localized: "免费试用 \(n) 周")
        case .month: String(localized: "免费试用 \(n) 个月")
        default: String(localized: "免费试用 \(n) 年")
        }
    }
}
