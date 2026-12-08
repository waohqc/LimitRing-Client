#if !APPSTORE
import Foundation
import Combine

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

@MainActor
final class ReleaseUpdates: ObservableObject {
    static let shared = ReleaseUpdates()

    enum Feedback { case none, checking, current, failed }
    @Published private(set) var feedback = Feedback.none
    @Published private(set) var available: DirectRelease?
    private var checking = false
    private var dismissCurrent: Task<Void, Never>?

    func check(manual: Bool) async {
        if manual {
            dismissCurrent?.cancel()
            feedback = .checking
        }
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let request = URLRequest(url: DirectRelease.downloads.appendingPathComponent("latest.json"),
                                     cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  let rawBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  let build = Int(rawBuild) else { throw URLError(.badServerResponse) }
            let release = try JSONDecoder().decode(DirectRelease.self, from: data)
            available = release.isNewer(than: version, build: build) ? release : nil
            feedback = feedback == .checking && available == nil ? .current : .none
            if feedback == .current {
                dismissCurrent = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(2)) }
                    catch { return }
                    guard self?.feedback == .current else { return }
                    self?.feedback = .none
                }
            }
        } catch {
            feedback = feedback == .checking ? .failed : .none
        }
    }

    func monitor() async {
        while !Task.isCancelled {
            await check(manual: false)
            do { try await Task.sleep(for: .seconds(86_400)) }
            catch { return }
        }
    }
}
#endif
