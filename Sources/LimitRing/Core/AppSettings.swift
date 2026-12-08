import Foundation
import ServiceManagement

enum SourceMode: String, Codable, CaseIterable, Identifiable {
    case auto, manual, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: String(localized: "自动接入")
        case .manual: String(localized: "手动凭据")
        case .off: String(localized: "关闭")
        }
    }
}

struct ProviderConfig: Codable, Equatable {
    var mode: SourceMode = .auto
    var showInMenuBar = true
    /// Codex 手动模式下可选的 ChatGPT-Account-Id。
    var accountId = ""
    /// 菜单栏显示的名称，留空用默认字母。
    var symbol = ""

    init(mode: SourceMode = .auto) { self.mode = mode }

    // 逐项解码，旧版本保存的设置缺字段时用默认值。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = (try? c.decode(SourceMode.self, forKey: .mode)) ?? .auto
        showInMenuBar = (try? c.decode(Bool.self, forKey: .showInMenuBar)) ?? true
        accountId = (try? c.decode(String.self, forKey: .accountId)) ?? ""
        symbol = (try? c.decode(String.self, forKey: .symbol)) ?? ""
    }
}

enum MenuBarStyle: String, Codable, CaseIterable, Identifiable {
    case ringsAndPercent, rings, barsAndPercent, bars, percent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .barsAndPercent: String(localized: "进度条 + 百分比")
        case .bars: String(localized: "仅进度条")
        case .ringsAndPercent: String(localized: "圆环 + 百分比")
        case .rings: String(localized: "仅圆环")
        case .percent: String(localized: "仅百分比")
        }
    }
    var showsPercent: Bool { self == .barsAndPercent || self == .ringsAndPercent || self == .percent }
}

/// 菜单栏主显示哪个窗口：决定百分比、外圈/上方进度条。
enum PrimaryWindow: String, Codable, CaseIterable, Identifiable {
    case short, long, tightest
    var id: String { rawValue }
    var title: String {
        switch self {
        case .short: String(localized: "5 小时优先")
        case .long: String(localized: "每周优先")
        case .tightest: String(localized: "剩余最少的")
        }
    }
}

/// 菜单栏里每个服务用什么标识。没有官方 Logo 的（手动条目）始终显示名称。
enum MenuBarLabel: String, Codable, CaseIterable, Identifiable {
    case icon, name, iconAndName, hidden
    var id: String { rawValue }
    var title: String {
        switch self {
        case .icon: String(localized: "图标")
        case .name: String(localized: "名称")
        case .iconAndName: String(localized: "图标 + 名称")
        case .hidden: String(localized: "不显示")
        }
    }
    var showsIcon: Bool { self == .icon || self == .iconAndName }
    var showsName: Bool { self == .name || self == .iconAndName }
}

enum BarColorMode: String, Codable, CaseIterable, Identifiable {
    case monochrome, status, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .monochrome: String(localized: "跟随系统（单色）")
        case .status: String(localized: "按余量变色")
        case .custom: String(localized: "自定义颜色")
        }
    }
}

/// 手动维护的额度窗口；到了重置时间会按周期自动清零并顺延。
struct ManualWindow: Codable, Identifiable, Equatable {
    var id = UUID()
    var label = String(localized: "每周")
    var usedPercent: Double = 0
    var hasReset = false
    var resetsAt = Date().addingTimeInterval(604_800)
    /// 0 表示不循环。
    var periodSeconds = 604_800
}

/// 完全手动接入的条目，用于没有接口的服务（例如网页版 ChatGPT、Gemini、Kimi…）。
struct ManualEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = String(localized: "新服务")
    var symbol = "M"
    var plan = ""
    var note = ""
    var tokensToday: Int = 0
    var tokensWeek: Int = 0
    var showInMenuBar = true
    var windows: [ManualWindow] = [
        ManualWindow(label: String(localized: "5 小时"), usedPercent: 0, hasReset: false,
                     resetsAt: Date().addingTimeInterval(18_000), periodSeconds: 18_000),
        ManualWindow(),
    ]
}

/// 同步到手机：登录 LimitRing 账户后上传（会话存钥匙串，账户 account.session）。
struct SyncConfig: Codable, Equatable {
    var enabled = true
    var accountEmail: String?
    /// 首次生成后持久化，服务器按它区分多台 Mac。
    var deviceId = UUID().uuidString
    var deviceName = Host.current().localizedName ?? "Mac"

    init() {}

    // 逐项解码，缺字段时用默认值。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SyncConfig()
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? d.enabled
        accountEmail = try? c.decode(String.self, forKey: .accountEmail)
        deviceId = (try? c.decode(String.self, forKey: .deviceId)).flatMap { $0.isEmpty ? nil : $0 } ?? d.deviceId
        deviceName = (try? c.decode(String.self, forKey: .deviceName)) ?? d.deviceName
    }
}

@MainActor
final class AppSettings: ObservableObject {
    #if DEBUG
    static let shared = AppSettings(inMemory: UsageStore.isDemo)
    #else
    static let shared = AppSettings()
    #endif

    @Published private(set) var detectedProviders: Set<ProviderKind>
    @Published var providers: [ProviderKind: ProviderConfig] { didSet { save() } }
    @Published var manualEntries: [ManualEntry] { didSet { save() } }
    @Published var refreshMinutes: Int { didSet { save() } }
    @Published var menuBarStyle: MenuBarStyle { didSet { save() } }
    @Published var menuBarLabel: MenuBarLabel { didSet { save() } }
    @Published var showRemaining: Bool { didSet { save() } }
    @Published var showTokens: Bool { didSet { save() } }
    @Published var colorMode: BarColorMode { didSet { save() } }
    @Published var primaryWindow: PrimaryWindow { didSet { save() } }
    @Published var customColorHex: String { didSet { save() } }
    @Published var sync: SyncConfig { didSet { save() } }

    private struct Stored: Codable {
        var providers: [ProviderKind: ProviderConfig]
        var manualEntries: [ManualEntry]
        var refreshMinutes: Int
        var menuBarStyle: MenuBarStyle
        var showRemaining: Bool
        var showTokens: Bool
        // 后加的字段用可选类型，旧版本保存的设置也能解码。
        var colorMode: BarColorMode?
        var customColorHex: String?
        var primaryWindow: PrimaryWindow?
        var sync: SyncConfig?
        var menuBarLabel: MenuBarLabel?
    }

    private let defaultsKey = "LimitRing.settings.v1"
    private var loading = true

    let inMemory: Bool

    init(inMemory: Bool = false) {
        self.inMemory = inMemory
        detectedProviders = inMemory ? Set(ProviderKind.allCases) : []
        let data = inMemory ? nil : UserDefaults.standard.data(forKey: defaultsKey)
        let stored = data
            .flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        providers = stored?.providers ?? [:]
        manualEntries = stored?.manualEntries ?? []
        refreshMinutes = stored?.refreshMinutes ?? 5
        menuBarStyle = stored?.menuBarStyle ?? .ringsAndPercent
        menuBarLabel = stored?.menuBarLabel ?? .icon
        showRemaining = stored?.showRemaining ?? true
        showTokens = stored?.showTokens ?? true
        colorMode = stored?.colorMode ?? .monochrome
        customColorHex = stored?.customColorHex ?? "#34C759"
        primaryWindow = stored?.primaryWindow ?? .short
        sync = stored?.sync ?? SyncConfig()
        loading = false
        // 新生成的 deviceId 要立即落盘，否则每次启动都会变。
        if stored?.sync == nil { save() }
    }

    func config(_ kind: ProviderKind) -> ProviderConfig {
        providers[kind] ?? ProviderConfig(mode: detectedProviders.contains(kind) ? .auto : .off)
    }

    /// Only infer defaults for providers without a saved choice. Recheck after login or a home-folder grant.
    func detectProviders(using isAvailable: (ProviderKind) -> Bool) {
        let detected = Set(ProviderKind.allCases.filter { providers[$0] == nil && isAvailable($0) })
        if detected != detectedProviders { detectedProviders = detected }
    }

    func update(_ kind: ProviderKind, _ change: (inout ProviderConfig) -> Void) {
        var c = config(kind)
        change(&c)
        providers[kind] = c
    }

    private func save() {
        guard !loading, !inMemory else { return }
        let stored = Stored(providers: providers, manualEntries: manualEntries, refreshMinutes: refreshMinutes,
                            menuBarStyle: menuBarStyle, showRemaining: showRemaining, showTokens: showTokens,
                            colorMode: colorMode, customColorHex: customColorHex,
                            primaryWindow: primaryWindow, sync: sync, menuBarLabel: menuBarLabel)
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    // MARK: 开机启动（仅在打包成 .app 后可用）

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("LimitRing: launch at login failed: \(error)")
            }
        }
    }

    // MARK: 手动凭据（存钥匙串）

    func manualSecret(_ kind: ProviderKind) -> String? { SecretStore.get("manual.\(kind.rawValue)") }

    func setManualSecret(_ kind: ProviderKind, _ value: String?) {
        SecretStore.set("manual.\(kind.rawValue)", value?.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
