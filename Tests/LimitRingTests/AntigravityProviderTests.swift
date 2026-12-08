import Foundation
import Testing
@testable import LimitRing

struct AntigravityProviderTests {
    private func summary(_ buckets: [[String: Any]], name: String = "Gemini Models") -> [String: Any] {
        ["response": ["groups": [["displayName": name, "buckets": buckets]]]]
    }

    @Test func livePayloadShapeKeepsEveryGroupAndCadence() {
        let response: [String: Any] = ["response": ["groups": [
            ["displayName": "Gemini Models", "buckets": [
                ["bucketId": "gemini-weekly", "window": "weekly", "remainingFraction": 0.9, "resetTime": "2026-11-28T11:33:53Z"],
                ["bucketId": "gemini-5h", "window": "5h", "remainingFraction": 0.68]]],
            ["displayName": "Claude and GPT models", "buckets": [
                ["bucketId": "3p-weekly", "window": "weekly", "remainingFraction": 0.5],
                ["bucketId": "3p-5h", "window": "5h", "remainingFraction": 0.4]]],
            ["displayName": "Gemini 4 Argon", "buckets": [
                ["bucketId": "gemini-argon-wtu-weekly", "window": "weekly", "remainingFraction": 1.0]]]
        ]]]
        let windows = AntigravityProvider.summaryWindows(response)
        #expect(windows.count == 5)
        #expect(windows.filter(\.isShort).count == 2)
        #expect(windows.first?.label.hasPrefix("Claude / GPT") == true)
        #expect(windows.first(where: { !$0.isShort })?.label.hasPrefix("Claude / GPT") == true)
        #expect(windows.first(where: { $0.label.hasPrefix("Gemini 4 Argon") })?.remainingPercent == 100)
        #expect(windows.first(where: { $0.label.hasPrefix("Gemini ·") && !$0.isShort })?.resetsAt == Dates.parse("2026-11-28T11:33:53Z"))
        #expect(Set(windows.map(\.id)).count == 5)
    }

    @Test func exhaustedAndUntouchedAreBothMeasured() {
        let windows = AntigravityProvider.summaryWindows(summary([
            ["bucketId": "gemini-5h", "remainingFraction": 0],
            ["bucketId": "gemini-weekly", "remaining": ["remainingFraction": 1.0]]
        ]))
        #expect(windows.count == 2)
        #expect(windows.first?.usedPercent == 100)
        #expect(windows.last?.usedPercent == 0)
        #expect(windows.first?.windowSeconds == 18_000)
        #expect(windows.last?.windowSeconds == 604_800)
    }

    @Test func missingDisabledAndInvalidFractionsDoNotInventQuota() {
        let invalid: [Any] = [NSNull(), true, "NaN", Double.infinity, -0.1, 1.1, "bad"]
        var buckets: [[String: Any]] = invalid.enumerated().map { ["bucketId": "invalid-\($0.offset)", "remainingFraction": $0.element] }
        buckets += [["bucketId": "missing", "resetTime": "2026-11-28T11:33:53Z"],
                    ["bucketId": "disabled", "disabled": true, "remainingFraction": 0.5]]
        #expect(AntigravityProvider.summaryWindows(summary(buckets)).isEmpty)
        #expect(AntigravityProvider.summaryWindows(["response": ["groups": [["disabled": true, "buckets": [["bucketId": "test", "remainingFraction": 1]]]]]]).isEmpty)
    }

    @Test func weeklyOnlyAndUnknownCadenceStayHonest() {
        let windows = AntigravityProvider.summaryWindows(summary([
            ["bucketId": "starter-weekly", "window": "weekly", "remaining": ["case": "remainingFraction", "value": 0.8]],
            ["bucketId": "future-5h", "window": "monthly", "displayName": "New limit", "remainingFraction": 0.5]
        ], name: "Future Model"))
        #expect(windows.count == 2)
        #expect(windows.allSatisfy { !$0.isShort })
        #expect(windows.first?.windowSeconds == nil)
        #expect(windows.first?.label == "Future Model · New limit")
    }

    @Test func duplicateTitlesDoNotHideDifferentBuckets() {
        let windows = AntigravityProvider.summaryWindows(summary([
            ["bucketId": "a", "window": "weekly", "remainingFraction": 0.9],
            ["bucketId": "b", "window": "weekly", "remainingFraction": 0.3]
        ]))
        #expect(windows.count == 2)
        #expect(Set(windows.map(\.id)).count == 2)
    }

    @Test func legacyModelsRequireMeasuredQuotaAndDoNotAssumeDailyReset() {
        let json: [String: Any] = ["userStatus": ["cascadeModelConfigData": ["clientModelConfigs": [
            ["label": "Gemini Pro", "quotaInfo": ["remainingFraction": 0.3, "resetTime": "2026-11-28T11:33:53Z"]],
            ["label": "Claude", "quotaInfo": ["remainingFraction": 0]],
            ["label": "Unknown", "quotaInfo": ["resetTime": "2026-11-28T11:33:53Z"]],
            ["label": "Unavailable", "quotaInfo": ["disabled": true, "remainingFraction": 1]]
        ]]]]
        let windows = AntigravityProvider.modelWindows(json)
        #expect(windows.count == 2)
        #expect(windows.first?.label == "Claude")
        #expect(windows.allSatisfy { $0.windowSeconds == nil })
    }

    @Test func connectionRecordsValidatePortPIDAndHeader() throws {
        func record(pid: Int = 123, port: Int = 12345, token: String = "local-test-token") throws -> Data {
            try JSONSerialization.data(withJSONObject: ["pid": pid, "httpsPort": port, "csrfToken": token])
        }
        #expect(AntigravityProvider.Connection.decode(try record())?.httpsPort == 12345)
        for port in [0, -1, 65536] { #expect(AntigravityProvider.Connection.decode(try record(port: port)) == nil) }
        #expect(AntigravityProvider.Connection.decode(try record(pid: 0)) == nil)
        for token in ["", "bad\r\nHeader: value", String(repeating: "x", count: 4097)] {
            #expect(AntigravityProvider.Connection.decode(try record(token: token)) == nil)
        }
        #expect(AntigravityProvider.Connection.decode(Data("{}".utf8)) == nil)
    }

    @Test func discoverySkipsDeadMalformedUnrelatedAndDuplicateRecords() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let valid = Data(#"{"pid":123,"httpsPort":12345,"csrfToken":"fixture"}"#.utf8)
        try valid.write(to: directory.appendingPathComponent("hub_1.json"))
        try valid.write(to: directory.appendingPathComponent("hub_duplicate.json"))
        try Data(#"{"pid":124,"httpsPort":12346,"csrfToken":"fixture"}"#.utf8).write(to: directory.appendingPathComponent("hub_dead.json"))
        try Data("bad".utf8).write(to: directory.appendingPathComponent("hub_bad.json"))
        try Data(#"{"pid":123,"httpsPort":34567,"csrfToken":"fixture"}"#.utf8).write(to: directory.appendingPathComponent("other.json"))
        let found = try AntigravityProvider.connections(in: directory, isAlive: { $0 == 123 })
        #expect(found.count == 1)
        #expect(found.first?.httpsPort == 12345)
        #expect(throws: ProviderError.self) { try AntigravityProvider.connections(in: directory, isAlive: { _ in false }) }
    }

    @MainActor @Test func providerSettingsAndSyncKeepGeminiSeparate() throws {
        let settings = AppSettings(inMemory: true)
        settings.update(.gemini) { $0.mode = .off }
        #expect(settings.config(.antigravity).mode == .auto)
        #expect(ProviderKind.antigravity.sourceModes == [.auto, .off])
        let windows = AntigravityProvider.summaryWindows(summary([
            ["bucketId": "gemini-5h", "remainingFraction": 0.5],
            ["bucketId": "gemini-weekly", "remainingFraction": 0.7]
        ]))
        let snap = ProviderSnapshot(id: "antigravity", name: "Antigravity", symbol: "Antigravity", kind: .antigravity,
                                    source: "Local", windows: windows)
        let payload = SyncService.payload([snap], config: SyncConfig(), now: Date())
        let data = try JSONSerialization.data(withJSONObject: ["devices": [payload]])
        let provider = try #require(SnapshotResponse.decode(data).devices.first?.providers.first)
        #expect(provider.id == "antigravity")
        #expect(provider.name == "Antigravity")
        #expect(provider.logo?.name == "logo-antigravity")
        #expect(provider.windows.count == 2)
        #expect(provider.windows.allSatisfy { $0.displayLabel.hasPrefix("Gemini ·") })
        #expect(provider.windows.first?.id == "gemini_5h")
        #expect(provider.shortWindow?.remainingPercent == 50)
        #expect(provider.longWindow?.windowSeconds == 604_800)
    }

    @Test func quotaIdentitySurvivesSortingChangesAndOldSnapshotsStillDecode() throws {
        let before = AntigravityProvider.summaryWindows(summary([
            ["bucketId": "a", "window": "weekly", "remainingFraction": 0.9],
            ["bucketId": "b", "window": "weekly", "remainingFraction": 0.3]
        ]))
        let after = AntigravityProvider.summaryWindows(summary([
            ["bucketId": "a", "window": "weekly", "remainingFraction": 0.1],
            ["bucketId": "b", "window": "weekly", "remainingFraction": 0.3]
        ]))
        #expect(before.first?.id == "b")
        #expect(after.first?.id == "a")
        #expect(Set(before.map(\.id)) == Set(after.map(\.id)))
        let old = try JSONDecoder().decode(UsageWindow.self, from: Data(#"{"label":"Old quota","usedPercent":25,"windowSeconds":18000}"#.utf8))
        #expect(old.stableID == nil)
        #expect(old.id == "Old quota")
    }
}
