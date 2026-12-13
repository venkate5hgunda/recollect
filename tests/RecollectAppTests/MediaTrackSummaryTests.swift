@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import RecollectApp

@MainActor
struct MediaTrackSummaryTests {
    @Test func verifiedReviewCanIdentifyAnAudioOnlyFile() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectTracks-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: file) }

        // PCM WAV with 16,000 mono samples. No microphone or codec installation is needed.
        var wave = Data([82,73,70,70,36,125,0,0,87,65,86,69,102,109,116,32,16,0,0,0,
                         1,0,1,0,128,62,0,0,0,125,0,0,2,0,16,0,100,97,116,97,0,125,0,0])
        wave.append(Data(repeating: 0, count: 32_000))
        try wave.write(to: file)

        let tracks = try await MediaTrackSummary.load(from: AVURLAsset(url: file))
        #expect(tracks.audioTracks == 1)
        #expect(tracks.videoTracks == 0)
        #expect(tracks.audioTiming == [.init(start: 0, duration: 1)])
        #expect(tracks.videoTiming.isEmpty)
        #expect(tracks.playable)
        #expect(!tracks.protectedContent)
    }
}
