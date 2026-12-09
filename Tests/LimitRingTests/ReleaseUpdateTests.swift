import Foundation
import Testing
@testable import LimitRing

struct ReleaseUpdateTests {
    @Test func comparesNumericVersionsAndBuilds() throws {
        let release = try JSONDecoder().decode(DirectRelease.self, from: Data(#"{"version":"1.0.10","build":42}"#.utf8))
        #expect(release.isNewer(than: "1.0.9", build: 100))
        #expect(release.isNewer(than: "1.0.10", build: 41))
        #expect(!release.isNewer(than: "1.0.10", build: 42))
        #expect(!release.isNewer(than: "1.0.10", build: 43))
        #expect(!release.isNewer(than: "1.1.0", build: 1))
        #expect(release.downloadURL.absoluteString == "https://guozhiyanji.cn/limitring/downloads/LimitRing-1.0.10-42.zip")
    }

    @Test func rejectsMalformedReleases() {
        for json in [#"{"version":"../another","build":42}"#, #"{"version":"1.0.4","build":0}"#, "{}"] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(DirectRelease.self, from: Data(json.utf8))
            }
        }
    }
}

@MainActor
struct PanelUpdateTests {
    private func release(build: Int) throws -> DirectRelease {
        try JSONDecoder().decode(DirectRelease.self, from: Data(#"{"version":"1.1.0","build":\#(build)}"#.utf8))
    }

    @Test func skipsOnlyChosenBuildAndManualCheckCanRetrieveIt() async throws {
        let suite = "PanelUpdateTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = try release(build: 10)
        let updates = ReleaseUpdates(defaults: defaults) { first }
        await updates.check(manual: false)?.value
        #expect(updates.available == first)
        updates.skip(first)
        #expect(updates.available == nil)

        var latest = first
        let reopened = ReleaseUpdates(defaults: defaults) { latest }
        await reopened.check(manual: false)?.value
        #expect(reopened.available == nil)
        await reopened.check(manual: true)?.value
        #expect(reopened.available == first)
        reopened.panelClosed()
        latest = try release(build: 11)
        await reopened.check(manual: false)?.value
        #expect(reopened.available == latest)
    }

    @Test func closingCancelsLateResultsAndManualCheckSharesPendingRequest() async throws {
        let next = try release(build: 42)
        var calls = 0
        let updates = ReleaseUpdates {
            calls += 1
            return next
        }
        let initial = updates.check(manual: false)
        updates.panelClosed()
        await initial?.value
        #expect(updates.available == nil)
        let automatic = updates.check(manual: false)
        let manual = updates.check(manual: true)
        await automatic?.value
        await manual?.value
        #expect(calls == 1)
        #expect(updates.available == next)
        #expect(updates.feedback == .none)
    }

    @Test func automaticChecksStaySilentWhenCurrentOrOffline() async {
        let current = ReleaseUpdates { nil }
        await current.check(manual: false)?.value
        #expect(current.available == nil && current.feedback == .none)
        await current.check(manual: true)?.value
        #expect(current.feedback == .current)
        current.panelClosed()

        let offline = ReleaseUpdates { throw URLError(.notConnectedToInternet) }
        await offline.check(manual: false)?.value
        #expect(offline.available == nil && offline.feedback == .none)
        await offline.check(manual: true)?.value
        #expect(offline.feedback == .failed)
    }
}

struct InstallationTests {
    @Test func rejectsUnsignedPackageBeforeReplacingOrLaunchingAnything() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("download/LimitRing.app/Contents")
        let target = root.appendingPathComponent("installed/LimitRing.app")
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let installed = target.appendingPathComponent("Contents")
        try files.createDirectory(at: installed, withIntermediateDirectories: true)
        let original = target.appendingPathComponent("marker")
        try Data("installed".utf8).write(to: original)
        let info = ["CFBundleIdentifier": "com.feisifante.limitring.direct",
                    "CFBundleVersion": "42", "CFBundleShortVersionString": "1.1.0"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: source.appendingPathComponent("Info.plist"))
        var old = info
        old["CFBundleVersion"] = "41"
        try PropertyListSerialization.data(fromPropertyList: old, format: .xml, options: 0)
            .write(to: installed.appendingPathComponent("Info.plist"))
        let archive = root.appendingPathComponent("update.zip")
        let pack = Process()
        pack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        pack.arguments = ["-c", "-k", "--keepParent", source.deletingLastPathComponent().path, archive.path]
        try pack.run()
        pack.waitUntilExit()
        try #require(pack.terminationStatus == 0)
        let release = try JSONDecoder().decode(DirectRelease.self, from: Data(#"{"version":"1.1.0","build":42}"#.utf8))
        await #expect(throws: (any Error).self) {
            try await DirectUpdateInstaller.install(archive: archive, release: release, at: target) { _ in
                Issue.record("An unsigned application was launched")
            }
        }
        #expect(try Data(contentsOf: original) == Data("installed".utf8))
    }
}
