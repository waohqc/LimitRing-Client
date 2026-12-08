import SwiftUI

struct DemoButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            openWindow(id: "demo")
            NSApp.activate(ignoringOtherApps: true)
        } label: {
            Label("演示模式", systemImage: "play.circle")
        }
    }
}

@MainActor
struct DemoWorkspace: View {
    @StateObject private var settings = AppSettings(inMemory: true)
    @State private var samples = UsageStore.demoResults()
    @State private var device: DeviceSnapshot?
    @State private var syncError: String?
    @State private var pro = true

    private var snapshots: [ProviderSnapshot] { UsageStore.compose(samples, settings: settings) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("演示模式").font(.title2.bold())
            Text("使用示例数据体验额度、同步和 Pro。所有操作都在本机模拟。")
                .foregroundStyle(.secondary)
            TabView {
                ScrollView {
                    VStack(alignment: .leading) {
                        Button("立即刷新", action: refresh)
                        ForEach(snapshots) { ProviderCard(snapshot: $0, showsDashboardLink: false) }
                    }.padding()
                }.tabItem { Label("AI 额度", systemImage: "gauge") }
                if !RegionPolicy.macManualOnly {
                Form {
                    ForEach(ProviderKind.allCases) { kind in
                        Section(kind.displayName) {
                            Toggle("启用", isOn: Binding(get: { settings.config(kind).mode != .off },
                                                     set: { enabled in settings.update(kind) { $0.mode = enabled ? .auto : .off } }))
                            Toggle("在菜单栏显示", isOn: Binding(get: { settings.config(kind).showInMenuBar },
                                                            set: { value in settings.update(kind) { $0.showInMenuBar = value } }))
                            TextField("菜单栏名称", text: Binding(get: { settings.config(kind).symbol },
                                                               set: { value in settings.update(kind) { $0.symbol = value } }))
                        }
                    }
                }.formStyle(.grouped).tabItem { Label("服务商", systemImage: "bolt.horizontal") }
                }
                ManualTab().tabItem { Label("手动条目", systemImage: "square.and.pencil") }
                VStack {
                    Image(nsImage: MenuBarRenderer.render(snapshots.filter(\.showInMenuBar), settings: settings,
                                                         dark: MenuBarRenderer.menuBarIsDark))
                        .accessibilityLabel(Text("菜单栏样式")).padding(.top)
                    GeneralTab()
                }.tabItem { Label("菜单栏样式", systemImage: "menubar.rectangle") }
                syncTab.tabItem { Label("同步到手机", systemImage: "iphone") }
            }
        }
        .environmentObject(settings)
        .padding()
        .frame(width: 680, height: 600)
        .onAppear {
            if device == nil {
                settings.sync.deviceName = "Demo Mac"
                sync()
            }
        }
    }

    private var syncTab: some View {
        Form {
            Section("LimitRing Pro") {
                Toggle("体验 Pro 功能", isOn: $pro)
                Button("恢复购买") { pro = true }
            }
            Section("同步到手机") {
                TextField("设备名称", text: $settings.sync.deviceName)
                Toggle("每次刷新后上传额度", isOn: $settings.sync.enabled)
                Button("立即同步", action: sync).disabled(!settings.sync.enabled)
                if let device {
                    LabeledContent("最近同步") { Text(device.capturedAt, style: .time) }
                }
                if let syncError { Text(syncError).foregroundStyle(.red) }
            }
            Section("小组件预览") {
                if pro, let device {
                    Text(device.displayName).font(.headline)
                    ForEach(device.providers) { provider in
                        HStack {
                            ProviderBadge(provider: provider)
                            Text(provider.name)
                            Spacer()
                            if let window = provider.primaryWindow {
                                Text(window.remainingPercent / 100, format: .percent.precision(.fractionLength(0)))
                                DualRing(outer: window.remainingPercent, inner: provider.windows.count > 1 ? provider.longWindow?.remainingPercent : nil,
                                         lineWidth: 4, gap: 2).frame(width: 32, height: 32)
                            }
                        }
                    }
                } else {
                    Text("打开 Pro 体验即可查看同步的额度。")
                }
            }
        }.formStyle(.grouped)
    }

    private func refresh() {
        let now = Date()
        for key in Array(samples.keys) {
            guard var sample = samples[key] else { continue }
            for i in sample.windows.indices {
                sample.windows[i].usedPercent = (sample.windows[i].usedPercent + 1).truncatingRemainder(dividingBy: 101)
            }
            sample.updatedAt = now
            samples[key] = sample
        }
        if settings.sync.enabled { sync() }
    }

    private func sync() {
        let payload = SyncService.payload(snapshots, config: settings.sync, now: Date())
        do {
            let data = try JSONSerialization.data(withJSONObject: ["devices": [payload]])
            device = try SnapshotResponse.decode(data).latestDevice
            syncError = nil
        } catch {
            syncError = error.localizedDescription
        }
    }
}
