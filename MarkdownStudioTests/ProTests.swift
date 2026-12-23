import Foundation
import StoreKitTest
import Testing
@testable import Markdown_Studio

@MainActor
@Suite(.serialized)
struct ProTests {
    private func temporaryDefaults() -> UserDefaults {
        UserDefaults(suiteName: "ProTests-\(UUID().uuidString)")!
    }

    private func session() -> DocumentSession {
        DocumentSession(text: "# Hi", fileURL: nil, viewMode: .editor, splitOrientation: .horizontal)
    }

    @Test func paidDownloadsKeepEverything() {
        #expect(ProStore.isPaidVersion("1"))      // iOS build number of 1.0
        #expect(ProStore.isPaidVersion("1.0"))    // macOS version
        #expect(!ProStore.isPaidVersion("2"))     // iOS build number of 1.1
        #expect(!ProStore.isPaidVersion("1.1"))
        #expect(!ProStore.isPaidVersion("1.10"))
        #expect(!ProStore.isPaidVersion("12"))
    }

    /// The rule above only works while this holds.
    @Test func thisBuildCountsAsFree() throws {
        let info = try #require(Bundle.main.infoDictionary)
        #expect(!ProStore.isPaidVersion(try #require(info["CFBundleVersion"] as? String)))
        #expect(!ProStore.isPaidVersion(try #require(info["CFBundleShortVersionString"] as? String)))
    }

    @Test func lockedThemesFallBackToGitHub() {
        let store = ProStore(defaults: temporaryDefaults())
        let chosen = PreviewConfiguration(theme: .academic, customCSS: "p {}", math: false)
        #expect(store.allowed(chosen) == PreviewConfiguration(theme: .github, customCSS: "", math: false))
        store.setUnlocked(true)
        #expect(store.allowed(chosen) == chosen)
    }

    @Test func unlockIsRemembered() {
        let defaults = temporaryDefaults()
        ProStore(defaults: defaults).setUnlocked(true)
        #expect(ProStore(defaults: defaults).isUnlocked)
    }

    @Test func lockedActionRunsOnlyAfterUnlocking() {
        let store = ProStore(defaults: temporaryDefaults()), session = session()
        var runs = 0
        session.requirePro(.export, store: store) { runs += 1 }
        #expect(session.lockedFeature == .export)
        session.finishUnlock(store: store)              // closed without buying
        store.setUnlocked(true)
        session.finishUnlock(store: store)
        #expect(runs == 0)

        store.setUnlocked(false)
        session.requirePro(.slides, store: store) { runs += 1 }
        store.setUnlocked(true)
        session.finishUnlock(store: store)
        #expect(runs == 1)
        session.requirePro(.slides, store: store) { runs += 1 }
        #expect(runs == 2)
    }

    @Test func buyingUnlocksPro() async throws {
        final class Token {}
        let url = try #require(Bundle(for: Token.self).url(forResource: "MarkdownStudio", withExtension: "storekit"))
        let test = try SKTestSession(contentsOf: url)
        test.resetToDefaultState()
        test.disableDialogs = true
        test.clearTransactions()
        let store = ProStore(defaults: temporaryDefaults())
        await store.loadProduct()
        #expect(store.product?.id == ProStore.productID)
        await store.purchase()
        #expect(store.state == .idle)
        #expect(store.isUnlocked)

        let other = ProStore(defaults: temporaryDefaults())
        await other.refresh()
        #expect(other.isUnlocked)
        test.clearTransactions()
    }

    @Test func reviewIsAskedOncePerVersionAfterThreeExports() {
        let defaults = temporaryDefaults()
        for _ in 0..<2 { ReviewPrompt.recordExport(defaults: defaults) }
        #expect(!ReviewPrompt.shouldAsk(version: "1.1", defaults: defaults))
        ReviewPrompt.recordExport(defaults: defaults)
        #expect(ReviewPrompt.shouldAsk(version: "1.1", defaults: defaults))
        #expect(!ReviewPrompt.shouldAsk(version: "1.1", defaults: defaults))
        #expect(ReviewPrompt.shouldAsk(version: "1.2", defaults: defaults))
    }

    @Test func reviewCountsDistinctDays() {
        let defaults = temporaryDefaults(), start = Date(timeIntervalSince1970: 1_800_000_000)
        for _ in 0..<9 { ReviewPrompt.recordActiveDay(start, defaults: defaults) }
        #expect(!ReviewPrompt.shouldAsk(version: "1.1", defaults: defaults))
        for day in 1..<4 { ReviewPrompt.recordActiveDay(start.addingTimeInterval(Double(day) * 86_400), defaults: defaults) }
        #expect(ReviewPrompt.shouldAsk(version: "1.1", defaults: defaults))
    }
}
