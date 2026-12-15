import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct LocalProcessingPreferencesTests {
    @Test func preferencesPersistIndependentlyAndReenableUsesANewRevision() throws {
        let suite = "Recollect_LocalProcessing_\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = LocalProcessingPreferences(defaults: defaults)
        let originalSpeechRevision = try #require(preferences.enabledRevision(for: .speech))
        let originalVisualRevision = try #require(preferences.enabledRevision(for: .visualText))

        preferences.setEnabled(false, for: .speech)
        #expect(preferences.enabledRevision(for: .speech) == nil)
        #expect(preferences.enabledRevision(for: .visualText) == originalVisualRevision)

        let reopened = LocalProcessingPreferences(defaults: defaults)
        #expect(reopened.enabledRevision(for: .speech) == nil)
        #expect(reopened.enabledRevision(for: .visualText) != nil)
        #expect(reopened.enabledRevision(for: .transcriptSummaries) != nil)

        preferences.setEnabled(true, for: .speech)
        let next = try #require(preferences.enabledRevision(for: .speech))
        #expect(next != originalSpeechRevision)
        preferences.setEnabled(true, for: .speech)
        #expect(preferences.enabledRevision(for: .speech) == next)
        #expect(LocalProcessingPreferences(defaults: defaults).enabledRevision(for: .speech) != nil)
    }
}
