@preconcurrency import AVFoundation
import SwiftUI

/// What AVFoundation can identify in the local asset used for review.
struct MediaTrackSummary: Equatable, Sendable {
    let audioTracks: Int
    let videoTracks: Int
    let playable: Bool
    let protectedContent: Bool

    @MainActor
    static func load(from asset: AVAsset) async throws -> Self {
        let protectedContent = try await asset.load(.hasProtectedContent)
        if protectedContent {
            return Self(audioTracks: 0, videoTracks: 0, playable: false, protectedContent: true)
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio).count
        let videoTracks = try await asset.loadTracks(withMediaType: .video).count
        let playable = try await asset.load(.isPlayable)
        return Self(audioTracks: audioTracks, videoTracks: videoTracks, playable: playable, protectedContent: false)
    }
}

struct MediaTrackStatus: View {
    let item: AVPlayerItem
    @State private var summary: MediaTrackSummary?
    @State private var unavailable = false

    var body: some View {
        Group {
            if let summary {
                if summary.protectedContent {
                    BrandNotice(text: "This media contains protected content. Playback may require an authorized player.", kind: .warning)
                } else {
                    Text("Audio tracks: \(summary.audioTracks) · Video tracks: \(summary.videoTracks)")
                    if !summary.playable {
                        BrandNotice(text: "The native player does not report this file as playable.", kind: .warning)
                    }
                }
            } else if unavailable {
                Text("Track information is unavailable for this file.")
            } else {
                ProgressView("Checking media tracks…")
            }
        }
        .font(.caption)
        .foregroundStyle(BrandPalette.secondaryText)
        .task {
            do {
                let result = try await MediaTrackSummary.load(from: item.asset)
                try Task.checkCancellation()
                summary = result
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }
}
