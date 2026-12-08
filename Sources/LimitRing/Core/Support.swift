import Foundation
import LocalAuthentication
import Security

enum HTTP {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpCookieStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    /// 发请求并把 JSON 解析成字典；非 2xx 时抛出带状态码的错误。
    static func json(_ url: URL, method: String = "GET", headers: [String: String], body: [String: Any]? = nil) async throws -> Any {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await send(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            switch status {
            case 401, 403: throw ProviderError(String(localized: "认证失败（HTTP \(status)），凭据可能已过期"), isAuth: true)
            case 429: throw ProviderError(String(localized: "请求过于频繁（HTTP 429），稍后再试"))
            default:
                let body = String(data: data.prefix(160), encoding: .utf8) ?? ""
                throw ProviderError("HTTP \(status) \(body)")
            }
        }
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ProviderError(String(localized: "响应不是有效 JSON"))
        }
    }

    /// 偶发的 TLS 握手失败 / 连接中断（常见于代理、网络切换、休眠唤醒）自动重试，最多 3 次。
    private static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let transient: Set<URLError.Code> = [
            .secureConnectionFailed, .networkConnectionLost, .timedOut, .cannotConnectToHost,
            .notConnectedToInternet, .dnsLookupFailed, .cannotFindHost,
        ]
        var attempt = 0
        while true {
            do {
                return try await session.data(for: request)
            } catch let error as URLError where transient.contains(error.code) {
                attempt += 1
                guard attempt < 3 else {
                    throw ProviderError(String(localized: "网络连接失败（\(error.code == .secureConnectionFailed ? String(localized: "TLS 握手失败") : String(localized: "连接中断/超时"))），已重试 \(attempt) 次；若开着代理请检查代理对该域名的规则"))
                }
                try await Task.sleep(for: .seconds(Double(attempt) * 1.5))
            }
        }
    }
}

enum Keychain {
    /// Test for the item without retrieving its secret or opening an authorization prompt.
    static func contains(service: String) -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseAuthenticationContext as String: context,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static func read(service: String, account: String? = nil) -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func save(service: String, account: String, data: Data) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func delete(service: String, account: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ] as CFDictionary)
    }
}

/// 本应用自己保存的手动凭据（钥匙串，服务名 LimitRing）。
enum SecretStore {
    private static let service = "LimitRing"

    static func get(_ key: String) -> String? {
        Keychain.read(service: service, account: key).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func set(_ key: String, _ value: String?) {
        if let value, !value.isEmpty {
            Keychain.save(service: service, account: key, data: Data(value.utf8))
        } else {
            Keychain.delete(service: service, account: key)
        }
    }
}

enum Dates {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain = ISO8601DateFormatter()

    static func parse(_ value: Any?) -> Date? {
        switch value {
        case let s as String:
            if let d = fractional.date(from: s) ?? plain.date(from: s) { return d }
            return Double(s).flatMap { fromEpoch($0) }
        case let n as NSNumber:
            return fromEpoch(n.doubleValue)
        default:
            return nil
        }
    }

    /// 自动识别秒 / 毫秒时间戳。
    static func fromEpoch(_ v: Double) -> Date? {
        guard v > 0 else { return nil }
        return Date(timeIntervalSince1970: v > 1e12 ? v / 1000 : v)
    }
}

enum JSON {
    static func dict(_ v: Any?) -> [String: Any]? { v as? [String: Any] }

    static func double(_ v: Any?) -> Double? {
        switch v {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    static func int(_ v: Any?) -> Int? { double(v).map { Int($0) } }

    static func string(_ v: Any?) -> String? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        return s
    }

    /// 解开 JWT 的 payload（不校验签名，只用来读邮箱/套餐）。
    static func jwtPayload(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

enum Format {
    static func tokens(_ n: Int) -> String { QuotaFormat.tokens(n) }

    static func countdown(to date: Date, now: Date = Date()) -> String {
        let s = Int(date.timeIntervalSince(now))
        if s <= 0 { return String(localized: "即将重置") }
        let d = s / 86_400, h = (s % 86_400) / 3600, m = (s % 3600) / 60
        if d > 0 { return String(localized: "\(d)天\(h)小时后重置") }
        if h > 0 { return String(localized: "\(h)小时\(m)分后重置") }
        return String(localized: "\(max(m, 1))分钟后重置")
    }

    static func plan(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.replacingOccurrences(of: "_", with: " ").split(separator: " ")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

extension FileManager {
    var home: URL { Paths.realHome }
}
