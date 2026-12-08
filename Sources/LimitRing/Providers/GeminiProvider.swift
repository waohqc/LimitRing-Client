import Foundation

/// Gemini：Gemini CLI 的 OAuth 凭据（~/.gemini/oauth_creds.json）→ Code Assist 额度接口
/// cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota，按 Pro / Flash / Flash Lite 汇总每日额度。
enum GeminiProvider {
    private static let api = "https://cloudcode-pa.googleapis.com/v1internal"

    static func fetch(config: ProviderConfig, manualSecret: String?) async -> ProviderSnapshot {
        var snap = ProviderSnapshot(id: ProviderKind.gemini.rawValue, name: "Gemini", symbol: ProviderKind.gemini.symbol,
                                    kind: .gemini, source: "", showInMenuBar: config.showInMenuBar)
        do {
            let token: String
            if config.mode == .manual {
                guard let secret = manualSecret, !secret.isEmpty else {
                    throw ProviderError(String(localized: "尚未填写手动凭据，请到 设置 → 服务商 中填写"))
                }
                snap.source = String(localized: "手动 · OAuth 访问令牌")
                token = secret.hasPrefix("Bearer ") ? String(secret.dropFirst(7)) : secret
            } else {
                snap.source = String(localized: "自动 · Gemini CLI 凭据")
                let creds = try loadCreds()
                snap.account = creds.idToken.flatMap { JSON.jwtPayload($0) }.flatMap { JSON.string($0["email"]) }
                if let expiry = creds.expiry, expiry <= Date() {
                    throw ProviderError(String(localized: "Gemini CLI 登录已过期，请运行 gemini 重新登录"))
                }
                token = creds.accessToken
            }
            let headers = ["Authorization": "Bearer \(token)", "Content-Type": "application/json", "User-Agent": "LimitRing"]

            // 档位和项目；失败不影响额度查询（免费档可能没有项目）。
            let assist = try? await HTTP.json(URL(string: "\(api):loadCodeAssist")!, method: "POST", headers: headers,
                                              body: ["metadata": ["ideType": "GEMINI_CLI", "pluginType": "GEMINI"]])
            let a = JSON.dict(assist)
            snap.plan = plan(a)
            let project = JSON.string(a?["cloudaicompanionProject"]) ?? JSON.string(JSON.dict(a?["cloudaicompanionProject"])?["id"])

            let quota = try await HTTP.json(URL(string: "\(api):retrieveUserQuota")!, method: "POST", headers: headers,
                                            body: project.map { ["project": $0] } ?? [:])
            snap.windows = windows(quota)
            if snap.windows.isEmpty { snap.extras.append(String(localized: "接口没有返回额度信息")) }
        } catch {
            snap.error = error.localizedDescription
        }
        return snap
    }

    // MARK: 凭据

    private struct Creds {
        var accessToken: String
        var idToken: String?
        var expiry: Date?
    }

    private static var geminiHome: URL {
        ProcessInfo.processInfo.environment["GEMINI_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.home.appendingPathComponent(".gemini")
    }

    static var hasLocalCredentials: Bool { (try? loadCreds()) != nil }

    private static func loadCreds() throws -> Creds {
        guard let data = try? Data(contentsOf: geminiHome.appendingPathComponent("oauth_creds.json")),
              let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let access = JSON.string(d["access_token"]) else {
            throw ProviderError(String(localized: "没有找到 ~/.gemini/oauth_creds.json，请先安装 Gemini CLI 并用 Google 账号登录，或改用手动凭据"))
        }
        let expiry = JSON.double(d["expiry_date"]).map { Date(timeIntervalSince1970: $0 / 1000) }
        return Creds(accessToken: access, idToken: JSON.string(d["id_token"]),
                     expiry: expiry)
    }

    private static func plan(_ assist: [String: Any]?) -> String? {
        if let paid = JSON.string(JSON.dict(assist?["paidTier"])?["name"]) { return paid }
        switch JSON.string(JSON.dict(assist?["currentTier"])?["id"]) {
        case "standard-tier": return "Paid"
        case "free-tier": return "Free"
        case "legacy-tier": return "Legacy"
        default: return nil
        }
    }

    /// 每个档位取剩余最少的模型。
    static func windows(_ json: Any) -> [UsageWindow] {
        let buckets = (JSON.dict(json)?["buckets"] as? [[String: Any]]) ?? []
        var tiers: [String: (fraction: Double, reset: Date?)] = [:]
        for b in buckets {
            guard let model = JSON.string(b["modelId"])?.lowercased(), let fraction = JSON.double(b["remainingFraction"]) else { continue }
            let tier = model.contains("flash-lite") ? "Flash Lite" : model.contains("flash") ? "Flash" : model.contains("pro") ? "Pro" : nil
            guard let tier else { continue }
            let reset = Dates.parse(b["resetTime"])
            if let existing = tiers[tier], existing.fraction <= fraction { continue }
            tiers[tier] = (fraction, reset)
        }
        return ["Pro", "Flash", "Flash Lite"].compactMap { tier in
            tiers[tier].map {
                UsageWindow(label: String(localized: "\(tier) · 每天"), usedPercent: max(0, min(100, (1 - $0.fraction) * 100)),
                            resetsAt: $0.reset, windowSeconds: 86_400)
            }
        }
    }
}
