import Testing
@testable import RecollectApp

@MainActor
struct PairedScreenMicrophoneRouteTests {
    @Test func pairedCaptureRequiresTheConfirmedLiveUnmutedRoute() throws {
        guard #available(macOS 15, *) else { return }
        let selected = InputRoute(device: 42, uid: "selected", name: "Synthetic input", sampleRate: 48_000)
        let differentRate = InputRoute(device: 42, uid: "selected", name: "Synthetic input", sampleRate: 44_100)
        try ScreenClipWriter.requireMicrophone(selected, authorized: true, current: selected, muted: false)
        #expect(throws: ScreenClipWriter.Failure.microphonePermission) {
            try ScreenClipWriter.requireMicrophone(selected, authorized: false, current: selected, muted: false)
        }
        #expect(throws: ScreenClipWriter.Failure.microphoneRouteChanged) {
            try ScreenClipWriter.requireMicrophone(selected, authorized: true, current: nil, muted: false)
        }
        #expect(throws: ScreenClipWriter.Failure.microphoneRouteChanged) {
            try ScreenClipWriter.requireMicrophone(selected, authorized: true, current: differentRate, muted: false)
        }
        #expect(throws: ScreenClipWriter.Failure.microphoneMuted) {
            try ScreenClipWriter.requireMicrophone(selected, authorized: true, current: selected, muted: true)
        }
    }
}
