import Foundation
import Testing
@testable import LimitRing

struct MenuUsageTests {
    @MainActor @Test func discoveryFollowsLocalSourcesUntilTheUserChoosesAMode() {
        let settings = AppSettings(inMemory: true)
        settings.detectProviders { _ in false }
        #expect(ProviderKind.allCases.allSatisfy { settings.config($0).mode == .off })

        settings.detectProviders { [.codex, .claude].contains($0) }
        #expect(settings.config(.codex).mode == .auto)
        #expect(settings.config(.claude).mode == .auto)
        #expect(settings.providers.isEmpty)

        settings.update(.codex) { $0.mode = .off }
        settings.update(.grok) { $0.mode = .manual }
        settings.update(.gemini) { $0.mode = .auto }
        settings.detectProviders { [.codex, .antigravity].contains($0) }
        #expect(settings.config(.codex).mode == .off)
        #expect(settings.config(.grok).mode == .manual)
        #expect(settings.config(.gemini).mode == .auto)
        #expect(settings.config(.claude).mode == .off)
        #expect(settings.config(.antigravity).mode == .auto)
    }

    @Test func eachPeriodRanksOnlyModelsUsedInsideItsWindow() throws {
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 10, hour: 2)))
        func event(hoursAgo: Double, model: String, tokens: TokenBucket) -> TokenScanner.Event {
            .init(date: now.addingTimeInterval(-hoursAgo * 3600), model: model, tokens: tokens)
        }
        let today = TokenBucket(input: 2, output: 1, cacheRead: 4)
        let previousEvening = TokenBucket(input: 8, cacheWrite: 3)
        let earlier = TokenBucket(input: 20)
        let events = [
            event(hoursAgo: 0, model: "A", tokens: today),
            event(hoursAgo: 5, model: "B", tokens: previousEvening),
            event(hoursAgo: 168, model: "A", tokens: earlier),
            event(hoursAgo: 169, model: "old", tokens: earlier),
            event(hoursAgo: -1, model: "future", tokens: earlier),
        ]
        let stats = TokenScanner.aggregate(events, now: now)
        #expect(stats[.today].tokens == today)
        #expect(stats[.today].byModel == ["A": today])
        #expect(stats[.fiveHour].tokens == today + previousEvening)
        #expect(stats[.fiveHour].rankedModels.map(\.model) == ["B", "A"])
        #expect(stats[.week].tokens == today + previousEvening + earlier)
        #expect(stats[.week].byModel == ["A": today + earlier, "B": previousEvening])
        #expect(stats[.week].rankedModels.map(\.model) == ["A", "B"])
    }

    @Test func codexShowsTheReportedProTier() {
        #expect(CodexProvider.planName("prolite") == "Pro 100")
        #expect(CodexProvider.planName("pro") == "Pro 200")
        #expect(CodexProvider.planName("promax") == "Pro 500")
        #expect(CodexProvider.planName("new_tier") == "New Tier")
        #expect(CodexProvider.planName(nil) == nil)
    }
}
