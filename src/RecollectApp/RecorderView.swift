import SwiftUI

struct RecorderControls: View {
    @Bindable var recorder: ManualRecorder
    let pendingCount: Int

    var body: some View {
        RecorderStrip(
            phase: recorder.phase, elapsed: recorder.elapsed, level: recorder.level,
            savedSegments: recorder.savedSegments, deviceName: recorder.deviceName,
            pendingCount: pendingCount, warning: recorder.warning,
            start: { recorder.showSetup = true }, resume: { recorder.resume() },
            pause: { recorder.pause() }, stop: { recorder.stop() }, recover: { recorder.recoverPending() }
        )
        .sheet(isPresented: $recorder.showSetup) {
            CaptureSetupView(cancel: { recorder.showSetup = false }, start: {
                recorder.showSetup = false
                recorder.start()
            })
        }
        .alert("Microphone recording needs attention", isPresented: Binding(
            get: { recorder.errorMessage != nil },
            set: { if !$0 { recorder.errorMessage = nil } }
        )) {
            Button("OK") { recorder.errorMessage = nil }
        } message: { Text(recorder.errorMessage ?? "") }
    }
}
