import AppKit
import SwiftUI

/// 把菜单栏标签画成一张图：每个服务一个名称 + 进度条/圆环 + 剩余百分比。
/// 单色模式输出模板图（系统自动适配菜单栏颜色）；彩色模式按菜单栏深浅自己选文字颜色。
@MainActor
enum MenuBarRenderer {
    static func render(_ snapshots: [ProviderSnapshot], settings: AppSettings, dark: Bool) -> NSImage {
        let items = snapshots.filter { !$0.windows.isEmpty }
        guard !items.isEmpty else {
            let image = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "LimitRing")!
            image.isTemplate = true
            return image
        }
        return image(items, style: settings.menuBarStyle, settings: settings, dark: dark,
                     scale: NSScreen.main?.backingScaleFactor ?? 2)
    }

    private static func image(_ items: [ProviderSnapshot], style: MenuBarStyle, settings: AppSettings,
                              dark: Bool, scale: CGFloat) -> NSImage {
        let mono = settings.colorMode == .monochrome
        // 模板图由系统着色，画成黑色即可；彩色模式按菜单栏深浅直接画成白/黑。
        let ink: Color = mono ? .black : (dark ? .white : .black)
        let custom = Color(hex: settings.customColorHex) ?? .green
        // 每周等长窗口：自定义颜色用深一档，单色用半透明，和 5 小时区分开。
        let customDeep = Color(nsColor: NSColor(custom).blended(withFraction: 0.18, of: .black) ?? NSColor(custom))
        let tint: (Double, Bool) -> Color = { remaining, weekly in
            switch settings.colorMode {
            case .monochrome: return weekly ? ink.opacity(0.6) : ink
            case .custom: return weekly ? customDeep : custom
            case .status: return QuotaLevel(remaining: remaining).color(weekly: weekly)
            }
        }
        let renderer = ImageRenderer(content: Label(items: items, style: style, showRemaining: settings.showRemaining,
                                                    primary: settings.primaryWindow, labelMode: settings.menuBarLabel,
                                                    ink: ink, tint: tint))
        renderer.scale = scale
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = mono
        return image
    }

    /// 菜单栏当前是深色还是浅色（菜单栏随壁纸变化，取状态栏按钮所在窗口的外观）。
    static var menuBarIsDark: Bool {
        let statusWindow = NSApp.windows.first { String(describing: type(of: $0)).contains("StatusBar") }
        let appearance = statusWindow?.contentView?.effectiveAppearance ?? NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private struct Label: View {
        var items: [ProviderSnapshot]
        var style: MenuBarStyle
        var showRemaining: Bool
        var primary: PrimaryWindow
        var labelMode: MenuBarLabel
        var ink: Color
        var tint: (Double, Bool) -> Color

        var body: some View {
            HStack(spacing: 7) {
                ForEach(items) { item in
                    HStack(spacing: 3) {
                        let logo = item.kind.flatMap { NSImage(named: $0.monoLogoName) }
                        if let logo, labelMode.showsIcon {
                            Image(nsImage: logo).renderingMode(.template).resizable().scaledToFit()
                                .frame(width: 13, height: 13)
                        }
                        // 没有官方图标的服务（手动条目）在“图标”模式下用名称代替。
                        if labelMode.showsName || (logo == nil && labelMode == .icon) {
                            Text(item.symbol)
                                .font(.system(size: 10, weight: .heavy, design: .rounded))
                        }
                        switch style {
                        case .bars, .barsAndPercent: bars(item)
                        case .rings, .ringsAndPercent: rings(item)
                        case .percent: EmptyView()
                        }
                        if style.showsPercent, let w = windows(item).main {
                            Text("\(Int((showRemaining ? w.remainingPercent : w.usedPercent).rounded()))%")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        }
                    }
                }
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 1)
            .frame(height: 18)
        }

        @ViewBuilder
        private func bars(_ item: ProviderSnapshot) -> some View {
            let (main, other) = windows(item)
            if let main, let other {
                VStack(spacing: 2) {
                    bar(main, height: 4)
                    bar(other, height: 4)
                }
            } else if let main {
                bar(main, height: 6)
            }
        }

        private func bar(_ window: UsageWindow, height: CGFloat) -> some View {
            let width: CGFloat = 20
            let remaining = window.remainingPercent
            return ZStack(alignment: .leading) {
                Capsule().fill(ink.opacity(0.28))
                Capsule().fill(tint(remaining, !window.isShort))
                    .frame(width: max(height, width * remaining / 100))
                    .opacity(remaining <= 0 ? 0 : 1)
            }
            .frame(width: width, height: height)
        }

        /// 主窗口（百分比、外圈、上方条）和另一个窗口（内圈、下方条）。
        private func windows(_ item: ProviderSnapshot) -> (main: UsageWindow?, other: UsageWindow?) {
            let short = item.shortWindow, long = item.longWindow
            let main: UsageWindow? = switch primary {
            case .short: short ?? long
            case .long: long ?? short
            case .tightest: item.tightestWindow
            }
            let other = [short, long].compactMap { $0 }.first { $0 != main }
            return (main, other)
        }

        /// 外圈主窗口、内圈另一个窗口；只有一个窗口时画单环。
        @ViewBuilder
        private func rings(_ item: ProviderSnapshot) -> some View {
            let (main, other) = windows(item)
            if let main, let other {
                ZStack {
                    ring(main, diameter: 15, line: 1.6)
                    ring(other, diameter: 9, line: 1.6)
                }
                .frame(width: 15, height: 15)
            } else if let main {
                ring(main, diameter: 14, line: 2)
                    .frame(width: 15, height: 15)
            }
        }

        private func ring(_ window: UsageWindow, diameter: CGFloat, line: CGFloat) -> some View {
            let inset = diameter - line
            let remaining = window.remainingPercent
            return ZStack {
                Circle().stroke(ink.opacity(0.28), lineWidth: line)
                Circle().trim(from: 0, to: max(0, min(1, remaining / 100)))
                    .stroke(tint(remaining, !window.isShort), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .opacity(remaining <= 0 ? 0 : 1)
            }
            .frame(width: inset, height: inset)
        }
    }
}

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    var hexString: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .systemGreen
        return String(format: "#%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}
