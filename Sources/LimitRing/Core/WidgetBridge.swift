import Foundation
import WidgetKit

/// 把本机最新的额度写进 App Group，Mac 小组件直接读取（不经过服务器，也不要求登录）。
/// 格式与 iPhone 从服务器拉到的缓存相同，两端小组件共用同一套代码。
@MainActor
enum WidgetBridge {
    private static var lastWritten: Data?

    static func publish(_ snapshots: [ProviderSnapshot], capturedAt: Date) {
        let device = SyncService.shared.payload(snapshots, now: capturedAt)
        guard let data = try? JSONSerialization.data(withJSONObject: ["devices": [device]], options: [.sortedKeys]),
              data != lastWritten,
              let response = try? SnapshotResponse.decode(data) else { return }
        lastWritten = data
        SyncStore.saveCache(response)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
