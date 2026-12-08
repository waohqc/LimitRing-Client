import SwiftUI

/// 环形进度：剩余百分比，颜色按剩余量变化；dimmed 时颜色变淡（数据过期）。
struct QuotaRing: View {
    var remaining: Double?
    var lineWidth: CGFloat = 10
    var dimmed = false
    /// 每周等长窗口用深绿，5 小时等短窗口用亮绿（只影响充足时的颜色）。
    var weekly = false

    var body: some View {
        let level = QuotaLevel(remaining: remaining ?? 0)
        // 纯色：渐变在 100% 时首尾相接会显出一深一浅两段，容易被误认为两种额度。
        let color = level.color(weekly: weekly)
        let fraction = max(0, min(1, (remaining ?? 0) / 100))
        ZStack {
            Circle().stroke(Color.primary.opacity(0.10), lineWidth: lineWidth)
            if remaining != nil {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(dimmed ? color.opacity(0.4) : color,
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .padding(lineWidth / 2)
    }
}

/// 双层环：外圈短窗口（5 小时），内圈长窗口（每周）。只有一个窗口时只画外圈，
/// 这时由 outerWeekly 指明它是不是长窗口（例如 Grok 只有每周）。
struct DualRing: View {
    var outer: Double?
    var inner: Double?
    var lineWidth: CGFloat = 8
    var gap: CGFloat = 3
    var dimmed = false
    var outerWeekly = false

    var body: some View {
        ZStack {
            QuotaRing(remaining: outer, lineWidth: lineWidth, dimmed: dimmed, weekly: outerWeekly)
            QuotaRing(remaining: inner, lineWidth: lineWidth * 0.75, dimmed: dimmed, weekly: true)
                .padding(lineWidth + gap)
        }
    }
}

/// 引导页、付费墙的主视觉：深蓝圆底上三层圆环，展示绿 / 黄 / 红三档。
struct HeroRings: View {
    var size: CGFloat

    var body: some View {
        let line = size * 0.068
        let gap = size * 0.018
        ZStack {
            Circle().fill(QuotaPalette.night)
            ZStack {
                QuotaRing(remaining: 82, lineWidth: line)
                QuotaRing(remaining: 46, lineWidth: line).padding(line + gap)
                QuotaRing(remaining: 16, lineWidth: line).padding((line + gap) * 2)
            }
            .padding(size * 0.12)
            .environment(\.colorScheme, .dark)
        }
        .frame(width: size, height: size)
    }
}

/// 服务商官方 Logo（ProviderLogos.xcassets）；手动条目等没有 Logo 的用 SF Symbol。
struct ProviderBadge: View {
    var provider: ProviderUsage
    var size: CGFloat = 28

    var body: some View {
        if let logo = provider.logo {
            Image(logo.name)
                .resizable()
                .renderingMode(logo.template ? .template : .original)
                .scaledToFit()
                .foregroundStyle(.primary)
                .padding(size * 0.2)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(Color.primary.opacity(0.07)))
        } else {
            Image(systemName: provider.symbolName)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(provider.accent.gradient))
        }
    }
}

/// 不带底色的小 Logo（总览卡、小组件里跟在名字前面）。
struct ProviderLogoMark: View {
    var provider: ProviderUsage
    var size: CGFloat = 14

    var body: some View {
        if let logo = provider.logo {
            Image(logo.name)
                .resizable()
                .renderingMode(logo.template ? .template : .original)
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: provider.symbolName)
                .font(.system(size: size * 0.8, weight: .semibold))
                .foregroundStyle(provider.accent)
                .frame(width: size, height: size)
        }
    }
}

/// 环中间的百分比文字。
struct PercentLabel: View {
    var value: Double?
    var size: CGFloat
    var dimmed = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(value.map { "\(Int($0.rounded()))" } ?? "—")
                .font(.system(size: size, weight: .bold, design: .rounded))
            if value != nil {
                Text("%").font(.system(size: size * 0.5, weight: .semibold, design: .rounded))
            }
        }
        .monospacedDigit()
        .foregroundStyle(dimmed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        .minimumScaleFactor(0.6)
        .lineLimit(1)
    }
}
