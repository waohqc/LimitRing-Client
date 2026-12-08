import Foundation
import Security

/// Antigravity 2.x publishes its local server connection in ~/.gemini/antigravity/daemon.
/// Read quota through that signed-in server; Google tokens stay with Antigravity.
enum AntigravityProvider {
    struct Connection: Decodable, Equatable {
        let pid: Int32
        let httpsPort: Int
        let csrfToken: String

        static func decode(_ data: Data) -> Connection? {
            guard data.count <= 16_384,
                  let connection = try? JSONDecoder().decode(Self.self, from: data),
                  connection.pid > 0, (1...65535).contains(connection.httpsPort),
                  !connection.csrfToken.isEmpty, connection.csrfToken.count <= 4096,
                  !connection.csrfToken.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { return nil }
            return connection
        }
    }

    static func fetch(config: ProviderConfig) async -> ProviderSnapshot {
        var snapshot = ProviderSnapshot(id: "antigravity", name: "Antigravity", symbol: ProviderKind.antigravity.symbol,
                                        kind: .antigravity, source: String(localized: "自动 · Antigravity 本地服务"),
                                        showInMenuBar: config.showInMenuBar)
        do {
            let connections = try discover()
            var lastError: Error?
            for connection in connections {
                try Task.checkCancellation()
                do {
                    let result = try await query(connection)
                    snapshot.windows = result.windows
                    snapshot.plan = result.plan
                    snapshot.account = result.account
                    snapshot.extras = result.extras
                    return snapshot
                } catch is CancellationError {
                    throw CancellationError()
                } catch { lastError = error }
            }
            throw lastError ?? ProviderError(String(localized: "无法连接 Antigravity，请打开应用并完成登录后刷新"))
        } catch {
            snapshot.error = error.localizedDescription
        }
        return snapshot
    }

    static var hasLocalConnection: Bool { (try? discover()) != nil }

    private static func discover() throws -> [Connection] {
        let home = ProcessInfo.processInfo.environment["GEMINI_CLI_HOME"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.home.appendingPathComponent(".gemini")
        let directory = home.appendingPathComponent("antigravity/daemon", isDirectory: true)
        return try connections(in: directory)
    }

    static func connections(in directory: URL, isAlive: (Int32) -> Bool = {
        kill($0, 0) == 0 || errno != ESRCH
    }) throws -> [Connection] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory,
                    includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else {
            if Paths.isSandboxed {
                throw ProviderError(String(localized: "请打开 Antigravity 2.x 并登录；若仍无法识别，请先在设置中授权读取个人文件夹"))
            }
            throw ProviderError(String(localized: "未找到 Antigravity 本地服务，请打开 Antigravity 2.x 并登录后刷新"))
        }
        let candidates = files.filter { $0.lastPathComponent.hasPrefix("hub_") && $0.pathExtension == "json" }
            .sorted { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                > (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        var connections: [Connection] = []
        for file in candidates.prefix(8) {
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16_384,
                  let data = try? Data(contentsOf: file), let connection = Connection.decode(data) else { continue }
            // A dead process leaves stale records behind. EPERM in a sandbox is not proof of exit.
            if !isAlive(connection.pid) { continue }
            if !connections.contains(connection) { connections.append(connection) }
            if connections.count == 4 { break }
        }
        guard !connections.isEmpty else {
            throw ProviderError(String(localized: "未找到有效的 Antigravity 连接，请打开或重新启动 Antigravity 后刷新"))
        }
        return connections
    }

    struct Result {
        var windows: [UsageWindow]
        var plan: String?
        var account: String?
        var extras: [String] = []
    }

    private static func query(_ connection: Connection) async throws -> Result {
        let delegate = LocalServerDelegate(port: connection.httpsPort)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 6
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var summaryError: Error?
        var windows: [UsageWindow] = []
        do {
            windows = summaryWindows(try await request("RetrieveUserQuotaSummary", connection: connection, session: session))
        } catch is CancellationError { throw CancellationError() }
        catch { summaryError = error }
        try Task.checkCancellation()
        // Account/plan is optional. Never discard real quota because the profile request failed.
        let statusJSON = try? await request("GetUserStatus", connection: connection, session: session)
        try Task.checkCancellation()
        let status = JSON.dict(JSON.dict(statusJSON)?["userStatus"])
        var extras: [String] = []
        if windows.isEmpty {
            windows = modelWindows(statusJSON as Any)
            if !windows.isEmpty {
                extras.append(String(localized: "当前仅返回模型额度，暂未提供完整的每周额度"))
            }
        }
        guard !windows.isEmpty else {
            if let summaryError { throw summaryError }
            throw ProviderError(String(localized: "Antigravity 未返回可用额度，请确认已登录并完成首次设置后刷新"))
        }
        let tier = JSON.dict(status?["userTier"])
        let plan = JSON.string(tier?["name"])
            ?? JSON.string(JSON.dict(JSON.dict(status?["planStatus"])?["planInfo"])?["planName"])
        return Result(windows: windows, plan: plan, account: JSON.string(status?["email"]), extras: extras)
    }

    private static func request(_ method: String, connection: Connection, session: URLSession) async throws -> Any {
        // The file can supply only a port and a local CSRF token, never a destination host.
        let url = URL(string: "https://127.0.0.1:\(connection.httpsPort)/exa.language_server_pb.LanguageServerService/\(method)")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(connection.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch {
            try Task.checkCancellation()
            throw ProviderError(String(localized: "无法连接 Antigravity，请打开应用并完成登录后刷新"))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if status == 401 || status == 403 {
                throw ProviderError(String(localized: "Antigravity 本地授权已失效，请重新启动 Antigravity 后刷新"), isAuth: true)
            }
            // Do not include response bodies: they may contain local authentication details.
            throw ProviderError(String(localized: "Antigravity 额度查询失败（HTTP \(status)），请稍后刷新"))
        }
        guard data.count <= 2_097_152, let json = try? JSONSerialization.jsonObject(with: data) else {
            throw ProviderError(String(localized: "Antigravity 返回了无法识别的额度数据"))
        }
        return json
    }

    /// Preserve every model group (including new ones) and only publish measured, enabled buckets.
    static func summaryWindows(_ json: Any) -> [UsageWindow] {
        guard let root = JSON.dict(json) else { return [] }
        let payload = JSON.dict(root["response"]) ?? root
        guard let groups = payload["groups"] as? [[String: Any]] else { return [] }
        var windows: [UsageWindow] = []
        var seen = Set<String>()
        var seenIDs = Set<String>()
        for (index, group) in groups.enumerated() {
            guard group["disabled"] as? Bool != true else { continue }
            let groupName = JSON.string(group["displayName"]) ?? JSON.string(group["groupId"]) ?? "Group \(index + 1)"
            let title: String
            switch groupName.lowercased() {
            case "gemini models": title = "Gemini"
            case "claude and gpt models": title = "Claude / GPT"
            default: title = groupName
            }
            for bucket in (group["buckets"] as? [[String: Any]]) ?? [] {
                guard bucket["disabled"] as? Bool != true,
                      let id = JSON.string(bucket["bucketId"]),
                      let remaining = remainingFraction(bucket), seenIDs.insert(id).inserted else { continue }
                let cadence = JSON.string(bucket["window"])?.lowercased()
                let seconds: Int?
                switch cadence {
                case "5h": seconds = 18_000
                case "weekly": seconds = 604_800
                case "daily", "24h": seconds = 86_400
                case nil:
                    seconds = id.hasSuffix("-5h") ? 18_000 : id.hasSuffix("-weekly") ? 604_800 : nil
                default: seconds = nil
                }
                let period = seconds.map { UsageWindow.label(forSeconds: $0) }
                    ?? JSON.string(bucket["displayName"]) ?? id
                var label = "\(title) · \(period)"
                if seen.contains(label) { label += " (\(id))" }
                guard seen.insert(label).inserted else { continue }
                windows.append(UsageWindow(label: label, usedPercent: (1 - remaining) * 100,
                                           resetsAt: Dates.parse(bucket["resetTime"]), windowSeconds: seconds, stableID: id))
            }
        }
        // The menu bar and widgets use the first window of each cadence: show the most constrained one.
        return windows.sorted {
            if $0.isShort != $1.isShort { return $0.isShort }
            if $0.usedPercent != $1.usedPercent { return $0.usedPercent > $1.usedPercent }
            return $0.label < $1.label
        }
    }

    private static func remainingFraction(_ bucket: [String: Any]) -> Double? {
        let remaining = JSON.dict(bucket["remaining"])
        let raw = bucket["remainingFraction"] ?? remaining?["remainingFraction"]
            ?? (JSON.string(remaining?["case"]) == "remainingFraction" ? remaining?["value"] : nil)
        // Missing fractions mean unknown, not 0% or 100%; reject booleans and non-finite numbers too.
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        guard let value = JSON.double(raw), value.isFinite, (0...1).contains(value) else { return nil }
        return value
    }

    /// Older responses expose individual model quota without a confirmed cadence.
    static func modelWindows(_ json: Any) -> [UsageWindow] {
        let root = JSON.dict(json)
        let status = JSON.dict(root?["userStatus"]) ?? root
        let config = JSON.dict(status?["cascadeModelConfigData"])
        let models = (config?["clientModelConfigs"] as? [[String: Any]]) ?? []
        var seen = Set<String>()
        return models.compactMap { model in
            guard let quota = JSON.dict(model["quotaInfo"]), quota["disabled"] as? Bool != true,
                  let fraction = remainingFraction(quota),
                  let name = JSON.string(model["label"]) ?? JSON.string(model["modelId"]),
                  seen.insert(name).inserted else { return nil }
            return UsageWindow(label: name, usedPercent: (1 - fraction) * 100,
                               resetsAt: Dates.parse(quota["resetTime"]), windowSeconds: nil)
        }.sorted { $0.usedPercent > $1.usedPercent }
    }

    /// Antigravity's localhost server uses a self-signed certificate. Trust is scoped to this
    /// connection's loopback port; redirects are rejected so the CSRF token never leaves localhost.
    private final class LocalServerDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
        let port: Int
        init(port: Int) { self.port = port }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let space = challenge.protectionSpace
            if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               space.host == "127.0.0.1", space.port == port, let trust = space.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else { completionHandler(.cancelAuthenticationChallenge, nil) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
