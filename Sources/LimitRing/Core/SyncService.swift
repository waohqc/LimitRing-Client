import AuthenticationServices
import Foundation

/// 订阅状态的结构在 Shared/SyncModels.swift，这里补一个从字典解析的入口。
extension Entitlement {
    init?(json: Any?) {
        guard let d = json as? [String: Any], let active = d["active"] as? Bool else { return nil }
        self.init(active: active, productId: d["productId"] as? String,
                  expiresAt: Dates.parse(d["expiresAt"]))
    }
}

extension Notification.Name {
    static let limitRingSignedIn = Notification.Name("LimitRing.signedIn")
}

/// 账户与同步：用 Apple 账号登录 LimitRing 服务器，每次刷新后上传额度快照，
/// 同一 Apple 账号登录的 iPhone App 和小组件读取。
@MainActor
final class SyncService: ObservableObject {
    static let shared = SyncService()
    static let productionServer = URL(string: "https://limitring.shiwuapp.cn")!

    @Published private(set) var lastSyncAt: Date?
    @Published private(set) var lastSyncError: String?
    @Published private(set) var isSyncing = false
    @Published private(set) var isSignedIn = false
    @Published private(set) var entitlement: Entitlement?
    @Published private(set) var accountError: String?
    /// 服务器上的用户 id，购买时作为 appAccountToken。
    @Published private(set) var userId: String?

    private let settings = AppSettings.shared

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private init() {
        isSignedIn = sessionToken != nil
    }

    /// 环境变量 LIMITRING_SYNC_URL / LIMITRING_SESSION 优先（本地联调用）。
    var serverURL: URL {
        ProcessInfo.processInfo.environment["LIMITRING_SYNC_URL"].flatMap { $0.isEmpty ? nil : URL(string: $0) }
            ?? Self.productionServer
    }

    private var sessionToken: String? {
        ProcessInfo.processInfo.environment["LIMITRING_SESSION"].flatMap { $0.isEmpty ? nil : $0 }
            ?? SecretStore.get("account.session")
    }

    // MARK: 账户

    func signIn(_ result: Result<ASAuthorization, Error>) async {
        accountError = nil
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.identityToken, let token = String(data: data, encoding: .utf8) else {
                accountError = String(localized: "Apple 没有返回登录凭证")
                return
            }
            var body = ["identityToken": token]
            body["authorizationCode"] = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
            await finishSignIn("api/v1/auth/apple", body)
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled { accountError = String(localized: "Apple 登录失败：\(error.localizedDescription)") }
        }
    }

    /// 网页登录，可以用本机以外的 Apple 账号。
    func signInWithOtherAccount() async {
        accountError = nil
        do {
            guard let grant = try await WebAppleSignIn.run() else { return }
            await finishSignIn("api/v1/auth/apple/exchange", ["code": grant.code, "verifier": grant.verifier])
        } catch {
            accountError = error.localizedDescription
        }
    }

    private func finishSignIn(_ path: String, _ body: [String: String]) async {
        do {
            let json = try await request(path, method: "POST", body: try JSONSerialization.data(withJSONObject: body), auth: false)
            guard let d = json as? [String: Any], let session = d["token"] as? String else {
                throw ProviderError(String(localized: "服务器没有返回会话"))
            }
            SecretStore.set("account.session", session)
            apply(d)
            isSignedIn = true
            NotificationCenter.default.post(name: .limitRingSignedIn, object: nil)
        } catch {
            accountError = error.localizedDescription
        }
    }

    func refreshAccount() async {
        guard isSignedIn else { return }
        do {
            apply(try await request("api/v1/me", method: "GET", body: nil) as? [String: Any] ?? [:])
            accountError = nil
        } catch let e as ProviderError where e.isAuth {
            signOutLocally()
            accountError = String(localized: "登录已失效，请重新登录")
        } catch {
            accountError = error.localizedDescription
        }
    }

    func signOut() async {
        _ = try? await request("api/v1/auth/logout", method: "POST", body: nil)
        signOutLocally()
    }

    private func signOutLocally() {
        SecretStore.set("account.session", nil)
        settings.sync.accountEmail = nil
        userId = nil
        isSignedIn = false
        entitlement = nil
        lastSyncAt = nil
        lastSyncError = nil
    }

    private func apply(_ d: [String: Any]) {
        if let user = d["user"] as? [String: Any] {
            settings.sync.accountEmail = user["email"] as? String
            userId = user["id"] as? String
        }
        if let e = Entitlement(json: d["entitlement"]) { entitlement = e }
    }

    /// 把 App Store 交易（JWS）交给服务器校验，订阅状态以服务器为准。
    func uploadPurchase(_ signedTransaction: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["signedTransaction": signedTransaction])
        apply(try await request("api/v1/purchases", method: "POST", body: body) as? [String: Any] ?? [:])
    }

    // MARK: 上传

    /// 每次刷新完成后调用；未登录或关闭同步时什么也不做，失败只记录错误。
    func uploadIfEnabled(_ snapshots: [ProviderSnapshot]) {
        guard isSignedIn, settings.sync.enabled else { return }
        Task { try? await upload(snapshots) }
    }

    /// 上传一次；成功返回服务器的 receivedAt。
    @discardableResult
    func upload(_ snapshots: [ProviderSnapshot]) async throws -> String {
        isSyncing = true
        defer { isSyncing = false }
        do {
            let body = try JSONSerialization.data(withJSONObject: payload(snapshots), options: [.sortedKeys])
            let result = try await request("api/v1/snapshot", method: "PUT", body: body) as? [String: Any]
            if let e = Entitlement(json: result?["entitlement"]) { entitlement = e }
            lastSyncAt = Date()
            lastSyncError = nil
            return result?["receivedAt"] as? String ?? ""
        } catch let e as ProviderError where e.isAuth {
            signOutLocally()
            lastSyncError = String(localized: "登录已失效，请重新登录")
            throw e
        } catch {
            lastSyncError = error.localizedDescription
            throw error
        }
    }

    private func request(_ path: String, method: String, body: Data?, auth: Bool = true) async throws -> Any? {
        var request = URLRequest(url: serverURL.appending(path: path))
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if auth {
            guard let token = sessionToken else { throw ProviderError(String(localized: "尚未登录"), isAuth: true) }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch {
            throw ProviderError(String(localized: "无法连接服务器：\(error.localizedDescription)"))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: data)
        guard (200..<300).contains(status) else {
            let message = (json as? [String: Any])?["error"] as? String ?? String(data: data.prefix(120), encoding: .utf8) ?? ""
            if status == 401 { throw ProviderError(String(localized: "登录已失效（HTTP 401）"), isAuth: true) }
            throw ProviderError(String(localized: "服务器返回 HTTP \(status) \(message)"))
        }
        return json
    }

    // MARK: - 上传格式（schemaVersion 1，见 Server/README.md）

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f
    }()

    func payload(_ snapshots: [ProviderSnapshot], now: Date = Date()) -> [String: Any] {
        Self.payload(snapshots, config: settings.sync, now: now)
    }

    static func payload(_ snapshots: [ProviderSnapshot], config: SyncConfig, now: Date) -> [String: Any] {
        let deviceName = config.deviceName.trimmingCharacters(in: .whitespaces)
        return [
            "schemaVersion": 1,
            "deviceId": config.deviceId,
            "deviceName": deviceName.isEmpty ? "Mac" : String(deviceName.prefix(200)),
            "capturedAt": Self.iso.string(from: now),
            "providers": snapshots.filter { !RegionPolicy.macManualOnly || $0.kind == nil }.prefix(20).map(Self.provider),
        ]
    }

    private static func provider(_ snap: ProviderSnapshot) -> [String: Any] {
        // 内置服务用菜单栏名称（Claude / GPT / Grok 或自定义），手动条目用条目名称。
        let id = snap.kind?.rawValue ?? "manual-\(snap.id)"
        let name = snap.kind == nil ? snap.name : snap.symbol
        var used = Set<String>()
        let windows = snap.windows.prefix(10).map { w -> [String: Any] in
            let base = windowId(w, taken: used)
            var wid = base
            var n = 2
            while used.contains(wid) { wid = "\(base)_\(n)"; n += 1 }
            used.insert(wid)
            return [
                "id": wid,
                "label": String(w.label.prefix(50)),
                "usedPercent": min(1000, max(0, w.usedPercent.isFinite ? w.usedPercent : 0)),
                "resetsAt": w.resetsAt.map { iso.string(from: $0) } ?? NSNull(),
                "windowSeconds": w.windowSeconds.map { $0 as Any } ?? NSNull(),
            ]
        }
        var out: [String: Any] = [
            "id": String(id.prefix(50)),
            "name": String((name.isEmpty ? snap.name : name).prefix(100)),
            "account": snap.account.map { String($0.prefix(100)) as Any } ?? NSNull(),
            "plan": snap.plan.map { String($0.prefix(100)) as Any } ?? NSNull(),
            "error": snap.error.map { String($0.prefix(500)) as Any } ?? NSNull(),
            "windows": windows,
        ]
        // 以下是 iPhone 详情页用的可选字段，服务器原样保存。
        if !snap.source.isEmpty { out["source"] = String(snap.source.prefix(100)) }
        if !snap.extras.isEmpty { out["extras"] = snap.extras.prefix(5).map { String($0.prefix(200)) } }
        if let t = snap.tokens, !t.isEmpty {
            out["tokens"] = [
                "fiveHour": bucket(t.fiveHour.tokens),
                "today": bucket(t.today.tokens),
                "week": bucket(t.week.tokens),
                "weekByModel": t.week.rankedModels.prefix(6).map { ["model": String($0.model.prefix(60)), "tokens": bucket($0.tokens)] },
            ]
        }
        return out
    }

    private static func bucket(_ b: TokenBucket) -> [String: Int] {
        ["input": b.input, "output": b.output, "cacheRead": b.cacheRead, "cacheWrite": b.cacheWrite]
    }

    /// 5 小时 → fiveHour，每周 → weekly，其它用标签生成稳定的 slug；
    /// 同一服务里基础 id 已被占用时附加限定词（例如 每周 · Opus → weekly_opus）。
    static func windowId(_ w: UsageWindow, taken: Set<String>) -> String {
        if let stableID = w.stableID { return String(slug(stableID).prefix(40)) }
        let seconds = w.windowSeconds ?? 0
        let base: String
        if seconds == 18_000 {
            base = "fiveHour"
        } else if abs(seconds - 604_800) < 3600 {
            base = "weekly"
        } else {
            base = slug(w.label)
        }
        guard taken.contains(base) else { return base }
        let generic: Set<String> = [String(localized: "5 小时"), String(localized: "每周"), String(localized: "全部模型"), UsageWindow.label(forSeconds: w.windowSeconds)]
        let qualifier = w.label.components(separatedBy: " · ").filter { !generic.contains($0) }.joined(separator: " ")
        return qualifier.isEmpty ? base : "\(base)_\(slug(qualifier))"
    }

    /// 只保留 ASCII 字母数字；纯中文等无法转写的标签用 FNV-1a 哈希，保证稳定。
    static func slug(_ text: String) -> String {
        var out = ""
        for ch in text.lowercased().unicodeScalars {
            if ch.isASCII, CharacterSet.alphanumerics.contains(ch) {
                out.unicodeScalars.append(ch)
            } else if !out.hasSuffix("_"), !out.isEmpty {
                out += "_"
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        if !out.isEmpty { return String(out.prefix(40)) }
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return "w" + String(hash, radix: 16)
    }
}
