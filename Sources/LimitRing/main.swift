import AppKit
import Foundation

#if APPSTORE && !DEBUG
LimitRingApp.main()
#else
// `LimitRing --dump [--skip-claude]`：不启动界面，直接打印各服务商的拉取结果，用于排查接入问题。
if CommandLine.arguments.contains("--dump-antigravity") {
    // Only query Antigravity; no settings, other credentials, uploads, or widget writes.
    Task { @MainActor in
        let snapshot = await AntigravityProvider.fetch(config: ProviderConfig())
        print("Antigravity [\(snapshot.plan ?? "-")] · \(snapshot.source)")
        for window in snapshot.windows {
            print("  \(window.label): 剩余 \(String(format: "%.1f", window.remainingPercent))% · \(window.resetsAt.map { Format.countdown(to: $0) } ?? "-")")
        }
        if let error = snapshot.error { print("  ! \(error)") }
        if let index = CommandLine.arguments.firstIndex(of: "--preview"), index + 1 < CommandLine.arguments.count {
            Diagnostics.saveProviderPreview(snapshot, to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
        }
        exit(snapshot.error == nil ? 0 : 1)
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--dump") {
    Task { @MainActor in
        await Diagnostics.run(skipClaude: CommandLine.arguments.contains("--skip-claude"))
        exit(0)
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--sync-once") {
    // `LimitRing --sync-once [--skip-claude]`：刷新一次并上传到同步服务器，打印结果后退出。
    // 可用环境变量 LIMITRING_SYNC_URL / LIMITRING_SESSION 覆盖服务器和登录会话。
    Task { @MainActor in
        exit(await Diagnostics.syncOnce(skipClaude: CommandLine.arguments.contains("--skip-claude")) ? 0 : 1)
    }
    RunLoop.main.run()
} else if let i = CommandLine.arguments.firstIndex(of: "--render-screenshots"), i + 1 < CommandLine.arguments.count {
    #if DEBUG
    // `LimitRing --demo --render-screenshots <目录>`：渲染 Mac App Store 截图后退出。
    let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    Task { @MainActor in
        NSApplication.shared.setActivationPolicy(.accessory)
        await StoreScreenshots.run(to: dir)
        exit(0)
    }
    RunLoop.main.run()
    #endif
} else {
    LimitRingApp.main()
}

#endif

@MainActor
enum Diagnostics {
    static func run(skipClaude: Bool) async {
        let started = Date()
        let scan = await TokenScanner.shared.scan()
        print("本地日志扫描耗时 \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
        let s = AppSettings.shared
        var snaps: [ProviderSnapshot] = []
        if !skipClaude {
            var c = await ClaudeProvider.fetch(config: s.config(.claude), manualSecret: s.manualSecret(.claude))
            c.tokens = scan.claude
            snaps.append(c)
        }
        var x = await CodexProvider.fetch(config: s.config(.codex), manualSecret: s.manualSecret(.codex),
                                          localLimits: scan.codexLimits)
        x.tokens = scan.codex
        snaps.append(x)
        snaps.append(await GeminiProvider.fetch(config: s.config(.gemini), manualSecret: s.manualSecret(.gemini)))
        snaps.append(await AntigravityProvider.fetch(config: s.config(.antigravity)))
        snaps.append(await GrokProvider.fetch(config: s.config(.grok), manualSecret: s.manualSecret(.grok)))

        if let i = CommandLine.arguments.firstIndex(of: "--preview"), i + 1 < CommandLine.arguments.count {
            savePreview(snaps, to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
        for snap in snaps {
            print("\n== \(snap.name) [\(snap.plan ?? "-")] \(snap.account ?? "") · \(snap.source)")
            for w in snap.windows {
                print("  \(w.label): 已用 \(w.usedPercent)%  重置 \(w.resetsAt.map { Format.countdown(to: $0) } ?? "-")")
            }
            snap.extras.forEach { print("  · \($0)") }
            if let e = snap.error { print("  ! \(e)") }
            if let t = snap.tokens {
                print("  tokens 5h=\(Format.tokens(t.fiveHour.tokens.total)) 今日=\(Format.tokens(t.today.tokens.total)) 7天=\(Format.tokens(t.week.tokens.total))")
                for m in t.week.rankedModels.prefix(4) { print("    \(m.model): \(Format.tokens(m.tokens.total))") }
            }
        }
    }
}

extension Diagnostics {
    static func syncOnce(skipClaude: Bool) async -> Bool {
        let settings = AppSettings.shared
        let sync = SyncService.shared
        guard sync.isSignedIn else {
            print("未登录：请在设置 → 账户 中用 Apple 登录，或设置环境变量 LIMITRING_SESSION（可配合 LIMITRING_SYNC_URL）")
            return false
        }
        let results = await UsageStore.fetchAll(settings: settings, skip: skipClaude ? [.claude] : [])
        let snaps = UsageStore.compose(results, settings: settings)
        let payload = sync.payload(snaps)
        print("设备 \(payload["deviceName"] ?? "") (\(payload["deviceId"] ?? ""))，上传到 \(sync.serverURL.absoluteString)")
        for p in payload["providers"] as? [[String: Any]] ?? [] {
            print("== \(p["name"] ?? "") [\(p["id"] ?? "")]\((p["error"] as? String).map { "  ! \($0)" } ?? "")")
            for w in p["windows"] as? [[String: Any]] ?? [] {
                print("  \(w["id"] ?? "") \(w["label"] ?? ""): 已用 \(w["usedPercent"] ?? "")%  重置 \(w["resetsAt"] ?? "")")
            }
        }
        do {
            let receivedAt = try await sync.upload(snaps)
            let sub = sync.entitlement.map { $0.active ? "订阅有效" : "未订阅（iPhone 暂不可见）" } ?? ""
            print("✅ 上传成功，服务器 receivedAt=\(receivedAt) \(sub)")
            return true
        } catch {
            print("❌ 上传失败：\(error.localizedDescription)")
            return false
        }
    }
}

import AppKit
import SwiftUI

extension Diagnostics {
    /// Isolated preview: no settings changes, no account identity, no other providers.
    static func saveProviderPreview(_ snapshot: ProviderSnapshot, to directory: URL) {
        NSApplication.shared.setActivationPolicy(.accessory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let settings = AppSettings(inMemory: true)
        var preview = snapshot
        preview.account = nil
        let panel = ProviderCard(snapshot: preview, showsDashboardLink: false)
            .padding(12).frame(width: 380)
            .background(Color(nsColor: .windowBackgroundColor))
            .environmentObject(settings)
        let renderer = ImageRenderer(content: panel)
        renderer.scale = 2
        if let image = renderer.nsImage { write(image, directory.appendingPathComponent("antigravity.png")) }
        let menu = MenuBarRenderer.render([preview], settings: settings, dark: false)
        menu.isTemplate = false
        write(menu, directory.appendingPathComponent("antigravity-menubar.png"))
    }

    /// 把菜单栏图标和面板卡片渲染成 PNG，便于不打开菜单也能检查界面。
    static func savePreview(_ snaps: [ProviderSnapshot], to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let settings = AppSettings.shared
        var all = snaps
        if !snaps.contains(where: { $0.kind == .claude }) {
            // 没取 Claude 时放一份示例数据，用来看排版。
            all.insert(ProviderSnapshot(id: "claude-sample", name: "Claude（示例数据）", symbol: "Claude", kind: .claude,
                                        plan: "Max 5x", account: "demo@example.com", source: "示例",
                                        windows: [UsageWindow(label: "5 小时", usedPercent: 62, resetsAt: Date().addingTimeInterval(7_900), windowSeconds: 18_000),
                                                  UsageWindow(label: "每周 · 全部模型", usedPercent: 35, resetsAt: Date().addingTimeInterval(300_000), windowSeconds: 604_800),
                                                  UsageWindow(label: "每周 · Opus", usedPercent: 81, resetsAt: Date().addingTimeInterval(300_000), windowSeconds: 604_800)],
                                        extras: ["额外用量 $3.20 / $50（本月）"]), at: 0)
        }
        for style in MenuBarStyle.allCases {
            settings.menuBarStyle = style
            let image = MenuBarRenderer.render(all, settings: settings, dark: false)
            image.isTemplate = false
            write(image, dir.appendingPathComponent("menubar-\(style.rawValue).png"))
        }
        for mode in [BarColorMode.status, .custom] {
            settings.colorMode = mode
            for style in [MenuBarStyle.ringsAndPercent, .barsAndPercent] {
                settings.menuBarStyle = style
                let image = MenuBarRenderer.render(all, settings: settings, dark: false)
                write(image, dir.appendingPathComponent("color-\(mode.rawValue)-\(style.rawValue).png"))
            }
        }
        let panel = VStack(spacing: 10) { ForEach(all) { ProviderCard(snapshot: $0) } }
            .padding(12).frame(width: 360)
            .background(Color(nsColor: .windowBackgroundColor))
            .environmentObject(settings)
        let r = ImageRenderer(content: panel)
        r.scale = 2
        if let img = r.nsImage { write(img, dir.appendingPathComponent("panel.png")) }
        print("预览已保存到 \(dir.path)")
    }

    private static func write(_ image: NSImage, _ url: URL) {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }
}
