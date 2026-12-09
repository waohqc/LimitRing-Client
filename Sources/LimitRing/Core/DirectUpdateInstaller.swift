#if !APPSTORE
import AppKit
import Darwin
import Security

enum DirectUpdateInstaller {
    private enum Failure: LocalizedError {
        case package, location, busy, relaunch, recovery(URL)
        var errorDescription: String? {
            switch self {
            case .package: return String(localized: "更新包未通过验证，请重新检查更新。")
            case .location: return String(localized: "无法替换当前应用。请将 LimitRing 移到可写的“应用程序”文件夹后重试。")
            case .busy: return String(localized: "另一个更新正在进行，请稍后重试。")
            case .relaunch: return String(localized: "新版未能启动，已恢复原版本。")
            case .recovery(let url): return String(localized: "未能恢复原版本，原应用保存在 \(url.path)。")
            }
        }
    }

    private static let identifier = "com.feisifante.limitring.direct"

    static func install(_ release: DirectRelease, at destination: URL) async throws {
        let (archive, response) = try await URLSession.shared.download(from: release.downloadURL)
        defer { try? FileManager.default.removeItem(at: archive) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        try await install(archive: archive, release: release, at: destination, launch: launchNewInstance)
    }

    static func install(archive: URL, release: DirectRelease, at destination: URL,
                        launch: (URL) async throws -> Void) async throws {
        let files = FileManager.default
        let target = destination.resolvingSymlinksInPath()
        let parent = target.deletingLastPathComponent()
        guard target.pathExtension == "app", files.isWritableFile(atPath: parent.path) else { throw Failure.location }
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        var cleanup = true
        defer { if cleanup { try? files.removeItem(at: staging) } }
        let candidate = staging.appendingPathComponent("LimitRing.app")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xf", archive.path, "-C", staging.path, "--", "LimitRing.app"]
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0,
              try candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw Failure.package }
        try validateSignature(of: candidate)
        let incoming = try metadata(of: candidate)
        guard incoming.version == release.version, incoming.build == release.build else { throw Failure.package }

        // Hold the lock through launch so two running copies cannot roll back each other's update.
        let lock = open(parent.path, O_RDONLY | O_CLOEXEC)
        guard lock >= 0 else { throw Failure.location }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        let current = try metadata(of: target)
        guard release.isNewer(than: current.version, build: current.build) else { throw Failure.package }

        // An atomic swap on the installation volume keeps the old bundle intact until the new process starts.
        guard renamex_np(candidate.path, target.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.location }
        cleanup = false
        do {
            try await launch(target)
            cleanup = true
        } catch {
            guard renamex_np(candidate.path, target.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.recovery(candidate) }
            cleanup = true
            throw Failure.relaunch
        }
    }

    private static func metadata(of bundle: URL) throws -> (version: String, build: Int) {
        let data = try Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == identifier,
              let version = info["CFBundleShortVersionString"] as? String,
              let raw = info["CFBundleVersion"] as? String, let build = Int(raw) else { throw Failure.package }
        return (version, build)
    }

    private static func validateSignature(of bundle: URL) throws {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = """
            anchor apple generic and identifier "\(identifier)" and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "2XT3Q77876"
            """
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw Failure.package }
    }

    @MainActor private static func launchNewInstance(at url: URL) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !app.isTerminated,
              app.bundleURL?.resolvingSymlinksInPath().path == url.path else { throw Failure.relaunch }
    }
}
#endif
