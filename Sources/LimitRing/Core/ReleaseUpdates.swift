#if !APPSTORE
import Foundation
import Combine
import AppKit

struct DirectRelease: Decodable, Equatable {
    let version: String
    let build: Int

    static let downloads = URL(string: "https://guozhiyanji.cn/limitring/downloads/")!

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(String.self, forKey: .version)
        build = try fields.decode(Int.self, forKey: .build)
        guard build > 0, version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: fields, debugDescription: "Invalid release")
        }
    }

    private enum CodingKeys: String, CodingKey { case version, build }

    var downloadURL: URL {
        Self.downloads.appendingPathComponent("LimitRing-\(version)-\(build).zip")
    }

    func isNewer(than version: String, build installedBuild: Int) -> Bool {
        switch self.version.compare(version, options: .numeric) {
        case .orderedDescending: return true
        case .orderedSame: return build > installedBuild
        default: return false
        }
    }
}

extension DirectRelease {
    static func fetchUpdate() async throws -> Self? {
        let request = URLRequest(url: downloads.appendingPathComponent("latest.json"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let build = Int(raw) else { throw URLError(.badServerResponse) }
        let release = try JSONDecoder().decode(Self.self, from: data)
        return release.isNewer(than: version, build: build) ? release : nil
    }
}

@MainActor
final class ReleaseUpdates: ObservableObject {
    static let shared = ReleaseUpdates()

    enum Feedback { case none, checking, current, failed, installing }
    @Published private(set) var feedback = Feedback.none
    @Published private(set) var available: DirectRelease?
    @Published private(set) var installError: String?
    private let defaults: UserDefaults
    private let fetch: () async throws -> DirectRelease?
    private var request: Task<Void, Never>?
    private var dismissCurrent: Task<Void, Never>?
    private static let skippedKey = "skippedDirectRelease"

    init(defaults: UserDefaults = .standard, fetch: @escaping () async throws -> DirectRelease? = DirectRelease.fetchUpdate) {
        self.defaults = defaults
        self.fetch = fetch
    }

    @discardableResult
    func check(manual: Bool) -> Task<Void, Never>? {
        guard feedback != .installing else { return nil }
        if manual {
            dismissCurrent?.cancel()
            installError = nil
            feedback = .checking
        }
        if let request { return request }
        request = Task {
            guard !Task.isCancelled else { return }
            do {
                let release = try await fetch()
                guard !Task.isCancelled else { return }
                let manual = feedback == .checking
                if let release, manual || defaults.string(forKey: Self.skippedKey) != release.downloadURL.lastPathComponent {
                    available = release
                } else {
                    available = nil
                }
                feedback = manual && release == nil ? .current : .none
                if feedback == .current {
                    dismissCurrent = Task {
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        feedback = .none
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                feedback = feedback == .checking ? .failed : .none
            }
            request = nil
        }
        return request
    }

    func panelClosed() {
        request?.cancel()
        request = nil
        dismissCurrent?.cancel()
        available = nil
        if feedback != .installing { feedback = .none }
    }

    func skip(_ release: DirectRelease) {
        defaults.set(release.downloadURL.lastPathComponent, forKey: Self.skippedKey)
        available = nil
        installError = nil
    }

    func install(_ release: DirectRelease) {
        guard feedback != .installing, available == release else { return }
        available = nil
        feedback = .installing
        installError = nil
        // Installing continues even if the user closes the menu.
        Task {
            do {
                try await DirectUpdateInstaller.install(release, at: Bundle.main.bundleURL)
                NSApp.terminate(nil)
            } catch {
                installError = error.localizedDescription
                feedback = .none
            }
        }
    }
}
#endif
