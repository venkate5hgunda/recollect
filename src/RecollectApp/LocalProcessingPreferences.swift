import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class LocalProcessingPreferences {
    enum Feature: String, CaseIterable {
        case speech, visualText, transcriptSummaries

        var label: String {
            switch self {
            case .speech: "Local speech recognition and transcript review"
            case .visualText: "Local text recognition in images and video"
            case .transcriptSummaries: "Local transcript summaries"
            }
        }

        var preferenceKey: String { "localProcessing." + rawValue }
    }

    private let defaults: UserDefaults
    private var enabled: [Feature: Bool]
    private var revisions: [Feature: UUID]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = Dictionary(uniqueKeysWithValues: Feature.allCases.map { feature in
            (feature, defaults.object(forKey: feature.preferenceKey) as? Bool ?? true)
        })
        revisions = Dictionary(uniqueKeysWithValues: Feature.allCases.map { ($0, UUID()) })
    }

    /// An in-process revision prevents an operation suspended across a change from resuming
    /// when the feature is enabled again. Individual operations must still obtain source approval.
    func enabledRevision(for feature: Feature) -> UUID? {
        enabled[feature] == true ? revisions[feature] : nil
    }

    func setEnabled(_ value: Bool, for feature: Feature) {
        guard enabled[feature] != value else { return }
        defaults.set(value, forKey: feature.preferenceKey)
        revisions[feature] = UUID()
        enabled[feature] = value
    }
}

@MainActor
struct LocalProcessingSettings: View {
    let preferences: LocalProcessingPreferences

    var body: some View {
        Form {
            Section("Local processing") {
                ForEach(LocalProcessingPreferences.Feature.allCases, id: \.rawValue) { feature in
                    Toggle(feature.label, isOn: Binding(get: { preferences.enabledRevision(for: feature) != nil },
                        set: { enabled in preferences.setEnabled(enabled, for: feature) }))
                }
                Text("These settings control the local tools in Recollect. Transcription and summaries still require confirmation. Turning a tool off keeps saved recordings, transcripts, and notes.")
                    .font(.caption).foregroundStyle(BrandPalette.secondaryText)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }
}
