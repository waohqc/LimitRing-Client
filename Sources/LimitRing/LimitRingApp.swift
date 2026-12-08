import SwiftUI


struct LimitRingApp: App {
    @StateObject private var settings = AppSettings.shared
    @StateObject private var store = UsageStore.shared

    init() {
        // 用 swift run 直接运行时也不在 Dock 显示图标。
        NSApplication.shared.setActivationPolicy(.accessory)
        #if APPSTORE
        Subscriptions.shared.start()
        #else
        Task { await ReleaseUpdates.shared.monitor() }
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environmentObject(store)
                .environmentObject(settings)
        } label: {
            Image(nsImage: store.menuBarImage)
        }
        .menuBarExtraStyle(.window)

        Window("演示模式", id: "demo") {
            DemoWorkspace()
                .id(store.manualOnly)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)

        Window("LimitRing 设置", id: "settings") {
            SettingsView()
                .id(store.manualOnly)
                .environmentObject(store)
                .environmentObject(settings)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}
