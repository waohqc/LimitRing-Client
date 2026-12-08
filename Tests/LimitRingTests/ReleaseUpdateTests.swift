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
