import AuthenticationServices
import CryptoKit
import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// 网页版 Sign in with Apple：可以输入本机以外的 Apple 账号。
/// 苹果把结果 POST 到服务器的回调，服务器换成一次性 code 跳回 limitring://auth；
/// App 再用只有自己知道的 verifier（state 是它的 SHA-256）去换会话。
@MainActor
enum WebAppleSignIn {
    static let servicesId = "com.feisifante.limitring.web"
    /// 必须和开发者后台 Services ID 里登记的 Return URL 一致。
    static let redirectURI = "https://guozhiyanji.cn/limitring/api/v1/auth/apple/callback"

    struct Grant {
        var code: String
        var verifier: String
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private static let anchor = AnchorProvider()

    /// 用户取消时返回 nil。
    static func run() async throws -> Grant? {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifier = base64url(Data(bytes))
        let state = base64url(Data(SHA256.hash(data: Data(verifier.utf8))))

        var url = URLComponents(string: "https://appleid.apple.com/auth/authorize")!
        url.queryItems = [
            URLQueryItem(name: "client_id", value: servicesId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code id_token"),
            URLQueryItem(name: "response_mode", value: "form_post"),
            URLQueryItem(name: "scope", value: "email"),
            URLQueryItem(name: "state", value: state),
        ]

        let callback: URL
        do {
            callback = try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(url: url.url!, callbackURLScheme: "limitring") { url, error in
                    if let url { continuation.resume(returning: url) } else { continuation.resume(throwing: error ?? Failure()) }
                }
                session.presentationContextProvider = anchor
                // 不带浏览器里已登录的 Apple 账号，才能换成别的账号。
                session.prefersEphemeralWebBrowserSession = true
                session.start()
            }
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            return nil
        }

        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        if let error = value("error") {
            if error == "cancelled" { return nil }
            throw Failure(errorDescription: String(localized: "Apple 登录失败：\(error)"))
        }
        guard let code = value("code") else { throw Failure(errorDescription: String(localized: "Apple 登录没有返回结果")) }
        return Grant(code: code, verifier: verifier)
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private final class AnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            MainActor.assumeIsolated {
                #if os(iOS)
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first.map { UIWindow(windowScene: $0) } ?? UIWindow()
                #else
                return NSApp.keyWindow ?? NSApp.windows.first ?? NSWindow()
                #endif
            }
        }
    }
}
