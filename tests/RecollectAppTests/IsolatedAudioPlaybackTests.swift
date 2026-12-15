import Testing
@testable import RecollectApp
@testable import RecollectCore

struct IsolatedAudioPlaybackTests {
    @Test func isolatesAudioByVerifiedRoleAndTrackID() {
        let range = ScreenVideoOrigin.TrackRange(startSeconds: 0, durationSeconds: 1)
        let tracks = [
            ScreenVideoOrigin.IsolatedAudioTrack(role: .microphone, trackID: 9, range: range),
            ScreenVideoOrigin.IsolatedAudioTrack(role: .system, trackID: 3, range: range)
        ]
        #expect(IsolatedAudioSelection.both.volumes(for: tracks) == [3: 1, 9: 1])
        #expect(IsolatedAudioSelection.system.volumes(for: tracks) == [3: 1, 9: 0])
        #expect(IsolatedAudioSelection.microphone.volumes(for: tracks) == [3: 0, 9: 1])
    }
}
