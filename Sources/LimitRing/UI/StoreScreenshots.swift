#if DEBUG
import AppKit
import SwiftUI

/// 仅调试：`LimitRing --demo --render-screenshots <目录>` 用演示数据渲染 Mac App Store 截图（2880×1800）。
@MainActor
enum StoreScreenshots {
    static func run(to dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let settings = AppSettings(inMemory: true)
        let snapshots = UsageStore.compose(UsageStore.demoResults(), settings: settings)
        print("Storefront samples:", snapshots.map(\.name))
        for dark in [false, true] {
            let scene = Scene(dark: dark, snapshots: snapshots)
                .environmentObject(settings)
                .environment(\.colorScheme, dark ? .dark : .light)
            let url = dir.appending(path: "mac-menu-\(dark ? "dark" : "light").png")
            save(scene, size: CGSize(width: 1440, height: 900), dark: dark, to: url)
            print(url.path)
        }
    }

    private static func save(_ view: some View, size: CGSize, dark: Bool, to url: URL) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private struct Scene: View {
        var dark: Bool
        let snapshots: [ProviderSnapshot]
        @EnvironmentObject var settings: AppSettings

        var body: some View {
            ZStack(alignment: .top) {
                LinearGradient(colors: dark
                               ? [Color(red: 0.10, green: 0.12, blue: 0.24), Color(red: 0.03, green: 0.04, blue: 0.10)]
                               : [Color(red: 0.80, green: 0.88, blue: 0.99), Color(red: 0.93, green: 0.90, blue: 0.99)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 18) {
                        HeroRings(size: 120)
                        Text("AI 额度，一圈看清")
                            .font(.system(size: 52, weight: .bold))
                        Text(dark ? "菜单栏样式" : "剩余额度")
                            .font(.system(size: 22))
                            .foregroundStyle(.secondary)
                            .frame(width: 520, alignment: .leading)
                        VStack(alignment: .leading, spacing: 10) {
                            point("menubar.rectangle", "常驻菜单栏，剩余额度一眼可见")
                            point("clock.arrow.circlepath", "重置倒计时，快重置时提醒抓紧用")
                            point("iphone", "同步到 iPhone 与主屏小组件")

                        }
                        .padding(.top, 8)
                    }
                    .padding(.leading, 90)
                    .padding(.top, 170)
                    Spacer()
                    Group {
                        if dark {
                            GeneralTab().frame(width: 560, height: 680)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("演示模式").font(.headline)
                                ForEach(snapshots.prefix(3)) { ProviderCard(snapshot: $0, showsDashboardLink: false) }
                            }.padding(14).frame(width: 430)
                        }
                    }
                        .background(.regularMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
                        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
                        .padding(.top, 40)
                        .padding(.trailing, 68)
                }
                menuBar
            }
            .foregroundStyle(.primary)
        }

        private var menuBar: some View {
            HStack(spacing: 18) {
                Image(systemName: "applelogo").font(.system(size: 14, weight: .semibold))
                Text("LimitRing").font(.system(size: 13, weight: .semibold))
                Spacer()
                Image(nsImage: MenuBarRenderer.render(snapshots.filter(\.showInMenuBar), settings: settings, dark: dark))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5).fill(.primary.opacity(0.12)))
                Image(systemName: "wifi").font(.system(size: 13))
                Text(Date().formatted(.dateTime.month().day().weekday().hour().minute())).font(.system(size: 13))
            }
            .padding(.horizontal, 18)
            .frame(height: 30)
            .background(.ultraThinMaterial)
        }

        private func point(_ symbol: String, _ text: LocalizedStringKey) -> some View {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(.green).frame(width: 26)
                Text(text).font(.system(size: 19))
            }
        }
    }
}
#endif
