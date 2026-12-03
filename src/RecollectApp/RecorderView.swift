import SwiftUI

struct RecorderControls: View {
    @Bindable var recorder: ManualRecorder
    let pendingCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Label(recorder.stateLabel, systemImage: recorder.phase == .recording ? "record.circle" : "mic")
                if recorder.isActive {
                    Text(Duration.seconds(recorder.elapsed), format: .time(pattern: .hourMinuteSecond))
                        .monospacedDigit().accessibilityLabel("Session elapsed time")
                    Text("\(recorder.savedSegments) saved segment(s)").foregroundStyle(.secondary)
                }
                Spacer()
                if recorder.phase == .idle {
                    Button("Record Microphone…") { recorder.showSetup = true }
                    if pendingCount > 0 {
                        Button("Recover \(pendingCount) Pending Segment(s)") { recorder.recoverPending() }
                    }
                } else {
                    if recorder.phase == .paused {
                        Button("Resume") { recorder.resume() }
                    } else {
                        Button("Privacy Pause") { recorder.pause() }
                            .keyboardShortcut("p", modifiers: [.command, .shift])
                    }
                    Button("Stop") { recorder.stop() }.keyboardShortcut(".", modifiers: [.command])
                }
            }
            HStack {
                Text("Microphone")
                ProgressView(value: recorder.level).frame(width: 120)
                    .accessibilityLabel("Microphone signal level")
                    .accessibilityValue("\(Int(recorder.level * 100)) percent")
                Text(recorder.deviceName).lineLimit(1)
                Text("Remote audio: absent · Screen: off").foregroundStyle(.secondary)
            }.font(.caption)
            if let warning = recorder.warning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout)
            }
        }
        .padding(12).background(.bar)
        .sheet(isPresented: $recorder.showSetup) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Record microphone audio").font(.title2.bold())
                Text("This records the Mac’s default microphone into local audio segments. Start only when you are authorized to record the conversation.")
                Text("Remote/system audio and screen video are absent. This slice does not provide two-sided meeting or phone-call capture. Microphone routes still require qualification on your Mac.")
                Text("Audio is saved in short segments with brief, recorded gaps while files are sealed. Privacy Pause releases the microphone; Resume is explicit. Saved audio stays in your local library.")
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { recorder.showSetup = false }
                    Button("Start Microphone Recording") {
                        recorder.showSetup = false
                        recorder.start()
                    }.buttonStyle(.borderedProminent)
                }
            }.padding(24).frame(width: 520)
        }
        .alert("Microphone recording needs attention", isPresented: Binding(
            get: { recorder.errorMessage != nil },
            set: { if !$0 { recorder.errorMessage = nil } }
        )) {
            Button("OK") { recorder.errorMessage = nil }
        } message: { Text(recorder.errorMessage ?? "") }
    }
}
