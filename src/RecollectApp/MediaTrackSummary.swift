@preconcurrency import AVFoundation
import SwiftUI

/// What AVFoundation can identify in the local asset used for review.
struct MediaTrackSummary: Equatable, Sendable {
    struct TimeRange: Equatable, Sendable {
        let start: Double
        let duration: Double
    }

    let audioTracks: Int
    let videoTracks: Int
    let audioTiming: [TimeRange?]
    let videoTiming: [TimeRange?]
    let playable: Bool
    let protectedContent: Bool

    @MainActor
    static func load(from asset: AVAsset) async throws -> Self {
        let protectedContent = try await asset.load(.hasProtectedContent)
        if protectedContent {
            return Self(audioTracks: 0, videoTracks: 0, audioTiming: [], videoTiming: [], playable: false, protectedContent: true)
        }
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let playable = try await asset.load(.isPlayable)
        let audioTiming = try await loadTiming(for: audioTracks)
        let videoTiming = try await loadTiming(for: videoTracks)
        return Self(audioTracks: audioTracks.count, videoTracks: videoTracks.count, audioTiming: audioTiming,
                    videoTiming: videoTiming, playable: playable, protectedContent: false)
    }

    @MainActor
    private static func loadTiming(for tracks: [AVAssetTrack]) async throws -> [TimeRange?] {
        var timing: [TimeRange?] = []
        for track in tracks.prefix(12) {
            try Task.checkCancellation()
            if let timeRange = try? await track.load(.timeRange), timeRange.isValid,
               timeRange.start.seconds.isFinite, timeRange.duration.seconds.isFinite, timeRange.duration.seconds >= 0 {
                timing.append(TimeRange(start: timeRange.start.seconds, duration: timeRange.duration.seconds))
            } else {
                timing.append(nil)
            }
        }
        try Task.checkCancellation()
        return timing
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
                    if summary.audioTracks + summary.videoTracks > 0 {
                        DisclosureGroup("Track timing") {
                            VStack(alignment: .leading, spacing: 4) {
                                timingRows("Audio", summary.audioTiming, total: summary.audioTracks)
                                timingRows("Video", summary.videoTiming, total: summary.videoTracks)
                                Text("Times are relative to the media file. A track’s range can include gaps.")
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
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
        .task(id: ObjectIdentifier(item)) {
            summary = nil
            unavailable = false
            do {
                let result = try await MediaTrackSummary.load(from: item.asset)
                try Task.checkCancellation()
                summary = result
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }

    @ViewBuilder
    private func timingRows(_ type: String, _ timing: [MediaTrackSummary.TimeRange?], total: Int) -> some View {
        ForEach(timing.indices, id: \.self) { index in
            if let range = timing[index] {
                Text("\(type) \(index + 1) · start \(range.start, specifier: "%.3f") s · duration \(range.duration, specifier: "%.3f") s")
            } else {
                Text("\(type) \(index + 1) · timing unavailable")
            }
        }
        if total > timing.count { Text("Showing the first \(timing.count) of \(total) \(type.lowercased()) tracks.") }
    }
}
