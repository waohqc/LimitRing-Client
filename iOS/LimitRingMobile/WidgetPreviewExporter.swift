#if DEBUG
import SwiftUI

/// 仅调试：启动参数 `-exportWidgetPreviews` 时把各尺寸小组件渲染成 PNG，
/// 保存到 App 的 Documents/widget-previews/（用 simctl get_app_container 取出）。
@MainActor
enum WidgetPreviewExporter {
    static func runIfRequested(model: AppModel) async {
        guard ProcessInfo.processInfo.arguments.contains("-exportWidgetPreviews") else { return }
        await model.refresh()
        let data = QuotaWidgetData(date: Date(), device: model.device, message: model.error)
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("widget-previews")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let stale = QuotaWidgetData(date: Date().addingTimeInterval(2 * 3600), device: model.device, message: nil)
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            save(frame(SmallQuotaView(data: data, providerId: nil), 170, 170, scheme), dir, "widget-small-\(suffix)")
            save(frame(MediumQuotaView(data: data), 364, 170, scheme), dir, "widget-medium-\(suffix)")
            save(frame(LargeQuotaView(data: data), 364, 382, scheme), dir, "widget-large-\(suffix)")
        }
        save(frame(SmallQuotaView(data: stale, providerId: nil), 170, 170, .light), dir, "widget-small-stale")
        save(lockScreen(CircularQuotaView(data: data, providerId: nil), 76, 76), dir, "widget-lock-circular")
        save(lockScreen(RectangularQuotaView(data: data), 172, 76), dir, "widget-lock-rectangular")
        let expired = WidgetLock.expired(Date().addingTimeInterval(-86400))
        save(frame(WidgetLockedView(lock: expired), 170, 170, .dark), dir, "widget-expired-small")
        save(frame(WidgetLockedView(lock: .notSubscribed), 364, 170, .dark), dir, "widget-unsubscribed-medium")
        print("[LimitRing] widget previews exported to \(dir.path)")
    }

    private static func frame(_ view: some View, _ w: CGFloat, _ h: CGFloat, _ scheme: ColorScheme) -> some View {
        view
            .padding(16)
            .frame(width: w, height: h)
            .background(Color(.systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(12)
            .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.88))
            .environment(\.colorScheme, scheme)
    }

    private static func lockScreen(_ view: some View, _ w: CGFloat, _ h: CGFloat) -> some View {
        view
            .frame(width: w, height: h)
            .foregroundStyle(.white)
            .padding(12)
            .background(LinearGradient(colors: [Color(red: 0.2, green: 0.25, blue: 0.45), Color(red: 0.1, green: 0.1, blue: 0.2)],
                                       startPoint: .top, endPoint: .bottom))
            .environment(\.colorScheme, .dark)
    }

    private static func save(_ view: some View, _ dir: URL, _ name: String) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        guard let data = renderer.uiImage?.pngData() else { return }
        try? data.write(to: dir.appendingPathComponent("\(name).png"))
    }
}
#endif
