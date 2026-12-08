import AppKit
import Foundation

/// 用户真实的主目录（沙盒里 homeDirectoryForCurrentUser 指向容器目录，不能用）。
enum Paths {
    static let realHome: URL = {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }()

    static var isSandboxed: Bool { ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil }
}

/// 商店版（沙盒）读取 ~/.claude、~/.codex、~/.grok 需要用户在打开面板里选择一次主目录，
/// 之后用安全范围书签（security-scoped bookmark）长期访问。非沙盒版直接视为已授权。
@MainActor
final class HomeAccess: ObservableObject {
    static let shared = HomeAccess()

    @Published private(set) var isGranted: Bool
    private let key = "LimitRing.homeBookmark"
    private var scopedURL: URL?

    private init() {
        isGranted = !Paths.isSandboxed
        if Paths.isSandboxed { restore() }
    }

    private func restore() {
        guard let data = UserDefaults.standard.data(forKey: key) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else { return }
        scopedURL = url
        isGranted = true
        if stale, let fresh = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) {
            UserDefaults.standard.set(fresh, forKey: key)
        }
    }

    /// 弹出打开面板让用户选择主目录；成功返回 true。
    @discardableResult
    func request() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.directoryURL = Paths.realHome
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = String(localized: "授权")
        panel.message = String(localized: "请选择你的个人文件夹“\(Paths.realHome.lastPathComponent)”，LimitRing 将只读访问其中的 .claude、.codex、.gemini、.grok 用于统计用量。")
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        guard url.standardizedFileURL.path == Paths.realHome.standardizedFileURL.path else {
            let alert = NSAlert()
            alert.messageText = String(localized: "请选择个人文件夹“\(Paths.realHome.lastPathComponent)”")
            alert.informativeText = String(localized: "需要授权的是 \(Paths.realHome.path)，而不是其中的子文件夹。")
            alert.runModal()
            return false
        }
        guard let data = try? url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess]) else {
            return false
        }
        UserDefaults.standard.set(data, forKey: key)
        scopedURL?.stopAccessingSecurityScopedResource()
        if url.startAccessingSecurityScopedResource() { scopedURL = url }
        isGranted = true
        return true
    }
}
