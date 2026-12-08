import Foundation

enum APIError: LocalizedError, Equatable {
    /// 会话失效，需要重新登录。
    case unauthorized
    /// 已登录但没有有效订阅（HTTP 402）。
    case subscriptionRequired
    case message(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized: String(localized: "登录已失效，请重新登录")
        case .subscriptionRequired: String(localized: "订阅 LimitRing Pro 后可查看")
        case .message(let m): m
        }
    }
}

/// 账户与同步接口（见 Server/README.md）。
enum APIClient {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        // 刚回到前台时网络可能还没就绪：等它恢复，而不是立刻报“未连接”。
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    // MARK: 账户

    static func signInWithApple(identityToken: String, authorizationCode: String?) async throws -> AuthResponse {
        var body = ["identityToken": identityToken]
        body["authorizationCode"] = authorizationCode
        return try signedIn(try await send("POST", "api/v1/auth/apple", body: body, auth: false))
    }

    /// 网页登录（其他 Apple 账号）拿到的一次性 code 换成会话。
    static func exchangeWebSignIn(code: String, verifier: String) async throws -> AuthResponse {
        let body = ["code": code, "verifier": verifier]
        return try signedIn(try await send("POST", "api/v1/auth/apple/exchange", body: body, auth: false))
    }

    private static func signedIn(_ data: Data) throws -> AuthResponse {
        let auth = try SnapshotResponse.decoder.decode(AuthResponse.self, from: data)
        SyncStore.sessionToken = auth.token
        SyncStore.saveAccount(MeResponse(user: auth.user, entitlement: auth.entitlement))
        return auth
    }

    static func me() async throws -> MeResponse {
        let me = try SnapshotResponse.decoder.decode(MeResponse.self, from: try await send("GET", "api/v1/me"))
        SyncStore.saveAccount(me)
        return me
    }

    static func logout() async {
        _ = try? await send("POST", "api/v1/auth/logout")
    }

    static func deleteAccount() async throws {
        _ = try await send("DELETE", "api/v1/account")
    }

    /// 上传 StoreKit 2 交易（JWS），返回最新订阅状态。
    static func uploadPurchase(signedTransaction: String) async throws -> MeResponse {
        let data = try await send("POST", "api/v1/purchases", body: ["signedTransaction": signedTransaction])
        let me = try SnapshotResponse.decoder.decode(MeResponse.self, from: data)
        SyncStore.saveAccount(me)
        return me
    }


    // MARK: 额度

    /// 拉取所有设备的最新快照，成功后写入缓存；没有订阅时抛 subscriptionRequired 并清掉缓存。
    static func fetch() async throws -> SnapshotResponse {
        do {
            let response = try SnapshotResponse.decode(try await send("GET", "api/v1/snapshot"))
            SyncStore.saveCache(response)
            if let e = response.entitlement { SyncStore.entitlement = e }
            return response
        } catch APIError.subscriptionRequired {
            SyncStore.clearCache()
            if var e = SyncStore.entitlement { e.active = false; SyncStore.entitlement = e }
            throw APIError.subscriptionRequired
        } catch let error as DecodingError {
            _ = error
            throw APIError.message(String(localized: "服务器返回的数据无法解析"))
        }
    }

    // MARK: 请求

    /// 从后台回来时旧连接常被系统断开（-1005）或 DNS 还没就绪，这类错误自动重试两次。
    private static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        var attempt = 0
        while true {
            do {
                return try await session.data(for: request)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch let error as URLError {
                let transient: Set<URLError.Code> = [.networkConnectionLost, .timedOut, .cannotConnectToHost, .cannotFindHost,
                                                     .dnsLookupFailed, .notConnectedToInternet, .secureConnectionFailed]
                if transient.contains(error.code), attempt < 2, !Task.isCancelled {
                    attempt += 1
                    try await Task.sleep(for: .seconds(attempt))
                    continue
                }
                switch error.code {
                case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: throw APIError.message(String(localized: "网络未连接"))
                case .timedOut: throw APIError.message(String(localized: "连接服务器超时"))
                default: throw APIError.message(String(localized: "无法连接服务器"))
                }
            }
        }
    }

    private static func send(_ method: String, _ path: String, body: [String: Any]? = nil, auth: Bool = true) async throws -> Data {
        var request = URLRequest(url: SyncStore.serverURL.appending(path: path))
        request.httpMethod = method
        if auth {
            guard let token = SyncStore.sessionToken else { throw APIError.unauthorized }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return data
        case 401: throw APIError.unauthorized
        case 402:
            // 响应里带着真实的到期时间，小组件靠它区分“已到期”和“没订阅过”。
            struct Body: Decodable { var entitlement: Entitlement }
            if let body = try? SnapshotResponse.decoder.decode(Body.self, from: data) { SyncStore.entitlement = body.entitlement }
            throw APIError.subscriptionRequired
        default:
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw APIError.message(message.map { String(localized: "服务器返回 HTTP \(status)：\($0)") }
                                   ?? String(localized: "服务器返回 HTTP \(status)"))
        }
    }
}
