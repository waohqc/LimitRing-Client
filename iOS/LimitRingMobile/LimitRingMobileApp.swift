import SwiftUI
import WidgetKit

@main
struct LimitRingMobileApp: App {
    @StateObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        SyncStore.applyDebugOverrides()
        #endif
        _model = StateObject(wrappedValue: AppModel())
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .task { await RegionPolicy.watchStorefront { model.storefrontChanged() } }
                #if DEBUG
                .task { await WidgetPreviewExporter.runIfRequested(model: model) }
                #endif
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task {
                await model.refreshAccount()
                await model.refresh()
            }
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if !model.isSignedIn {
            OnboardingView()
        } else {
            // 没订阅（或已过期）时也进主界面，用示例数据预览，顶部横幅提示订阅 / 续订。
            DashboardView()
        }
    }
}
