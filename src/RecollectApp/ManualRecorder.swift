import AppKit
import AVFoundation
import CoreAudio
import Observation
import RecollectCore

@MainActor
@Observable
final class ManualRecorder: NSObject, AVAudioRecorderDelegate {
    enum Phase { case idle, preparing, recording, sealing, paused, stopping }
    private(set) var phase: Phase = .idle
    private(set) var elapsed: Double = 0
    private(set) var level: Double = 0
    private(set) var warning: String?
    private(set) var savedSegments = 0
    private(set) var deviceName = "Default microphone"
    var errorMessage: String?
    var showSetup = false
    private let libraryModel: LibraryModel
    let processingCoordinator: CaptureProcessingCoordinator
    private var captureReservation: UUID?
    private var waitingForProcessing = false
    private var store: RecordingLibrary?
    private var recorder: AVAudioRecorder?
    private var draft: MicrophoneSegmentDraft?
    private var draftStarted = false
    private var sessionID = UUID()
    private var nextIndex = 0
    private var started: ContinuousClock.Instant?
    private var route: InputRoute?
    private var ticker: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var operationRevision: UInt64 = 0
    private var sleepObserver: WorkspaceSleepObservation?
    private var silenceSince: ContinuousClock.Instant?
    private var deviceMuted = false
    private var pauseRequested = false
    private var stopRequested = false
    private var isShuttingDown = false
    private var authorization: MicrophoneCaptureAuthorization?
    private let requestMicrophoneAccess: @MainActor () async -> Bool
    var isActive: Bool { phase != .idle }
    var stateLabel: String { phase.statusLabel }

    init(
        library: LibraryModel,
        processingCoordinator: CaptureProcessingCoordinator = CaptureProcessingCoordinator(),
        requestMicrophoneAccess: @escaping @MainActor () async -> Bool = {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            if status == .notDetermined { return await AVCaptureDevice.requestAccess(for: .audio) }
            return status == .authorized
        }
    ) {
        libraryModel = library
        self.processingCoordinator = processingCoordinator
        self.requestMicrophoneAccess = requestMicrophoneAccess
        super.init()
        sleepObserver = WorkspaceSleepObservation { [weak self] in
            Task { @MainActor in
                ScreenStillCapture.shared.stopClip()
                self?.pause(reason: "System sleep. Resume explicitly after wake; no audio is recorded while paused.")
            }
        }
    }

    /// Called only by the setup sheet's explicit Start action.
    func start() {
        guard !isShuttingDown, phase == .idle, !libraryModel.isBusy else { return }
        guard let reservation = processingCoordinator.beginCapture() else { return }
        captureReservation = reservation
        sessionID = UUID()
        nextIndex = 0
        savedSegments = 0
        elapsed = 0
        started = nil
        warning = nil
        stopRequested = false
        pauseRequested = false
        route = nil
        authorization = MicrophoneCaptureAuthorization(userConfirmedAt: Date())
        launchSegment()
    }

    func resume() {
        guard !isShuttingDown, phase == .paused else { return }
        warning = nil
        pauseRequested = false
        route = nil
        authorization = MicrophoneCaptureAuthorization(userConfirmedAt: Date())
        launchSegment()
    }

    private func launchSegment() {
        phase = .preparing
        operationRevision &+= 1
        let revision = operationRevision
        waitingForProcessing = processingCoordinator.isProcessing
        if waitingForProcessing { warning = "Waiting for background processing to stop before recording." }
        operation = Task {
            do {
                guard let reservation = captureReservation,
                      await processingCoordinator.waitForProcessing(toStopFor: reservation),
                      operationRevision == revision else { return }
                waitingForProcessing = false
                if warning == "Waiting for background processing to stop before recording." { warning = nil }
                guard !pauseRequested, !stopRequested else { settle(); return }
                let allowed = await requestMicrophoneAccess()
                guard !pauseRequested, !stopRequested else { settle(); return }
                guard allowed else { throw CaptureFailure("Microphone permission is unavailable. Allow Recollect in System Settings → Privacy & Security → Microphone, then start again.") }
                guard let authorization else { throw CaptureFailure("Start or resume explicitly before recording.") }
                let opened = try await libraryModel.openLibrary()
                store = opened
                let currentRoute = try InputRoute.current()
                if let route, route != currentRoute {
                    pauseRequested = true
                    warning = "The default input changed between segments. Check the route and resume explicitly."
                    settle()
                    return
                }
                guard !pauseRequested, !stopRequested else { settle(); return }
                if started == nil { started = .now }
                let offset = started.map { Self.seconds($0.duration(to: .now)) } ?? 0
                let pending = try await opened.beginMicrophoneSegment(
                    sessionID: sessionID, segmentIndex: nextIndex, offsetSeconds: offset,
                    inputDeviceUID: currentRoute.uid, authorization: authorization
                )
                draft = pending
                draftStarted = false
                let url = try await opened.microphoneSegmentURL(for: pending.id)
                // Privacy/stop may have arrived while filesystem work was in flight.
                guard !pauseRequested, !stopRequested else { await discardUnstartedAndSettle(); return }
                do {
                    // Check the segment's actual destination volume, including custom libraries.
                    try Self.checkSpace(at: url.deletingLastPathComponent())
                } catch {
                    pauseRequested = true
                    warning = error.localizedDescription
                    await discardUnstartedAndSettle()
                    return
                }
                let audio = try AVAudioRecorder(url: url, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 48_000.0,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false
                ])
                audio.delegate = self
                audio.isMeteringEnabled = true
                guard audio.prepareToRecord() else { throw CaptureFailure("The microphone could not prepare a recording. Check its availability and storage.") }
                guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                    throw CaptureFailure("Microphone permission changed before recording could start.")
                }
                guard try InputRoute.current() == currentRoute else {
                    pauseRequested = true
                    warning = "The default input changed during preparation. Check the route and resume explicitly."
                    audio.delegate = nil
                    audio.stop()
                    await discardUnstartedAndSettle()
                    return
                }
                // The device bounds the active segment even if the UI executor is delayed.
                guard audio.record(forDuration: 4) else { throw CaptureFailure("The microphone could not start. No healthy capture is claimed.") }
                recorder = audio
                draftStarted = true
                route = currentRoute
                deviceName = currentRoute.name
                nextIndex += 1
                silenceSince = nil
                deviceMuted = currentRoute.isMuted
                warning = deviceMuted ? Self.mutedWarning : nil
                phase = .recording
                beginMetering()
            } catch {
                fail(error)
            }
        }
    }

    /// Stop ingestion synchronously before any async filesystem work. Also cancels a pending start.
    func pause(reason: String = "Privacy pause. Microphone released; resume explicitly to record again.") {
        guard isActive else { return }
        pauseRequested = true
        warning = reason
        if waitingForProcessing {
            operationRevision &+= 1
            operation?.cancel()
            waitingForProcessing = false
            settle()
            return
        }
        closeActiveSegment()
    }

    func stop() {
        guard isActive else { return }
        stopRequested = true
        pauseRequested = true
        if waitingForProcessing {
            operationRevision &+= 1
            operation?.cancel()
            waitingForProcessing = false
            settle()
            return
        }
        closeActiveSegment()
        if phase == .paused { settle() }
    }

    func shutdown() async {
        isShuttingDown = true
        let wasPreparing = phase == .preparing
        stop()
        // No device has started in this phase. A pending system permission dialog must
        // not prevent quit; stopRequested also prevents its eventual callback starting audio.
        if wasPreparing { return }
        while true {
            let revision = operationRevision
            await operation?.value
            if revision == operationRevision { return }
        }
    }

    private func closeActiveSegment() {
        guard let audio = recorder else { return }
        recorder = nil
        audio.delegate = nil
        audio.stop()
        ticker?.cancel()
        ticker = nil
        level = 0
        sealAndContinue()
    }

    private func sealAndContinue() {
        phase = stopRequested ? .stopping : .sealing
        guard let pending = draft, let store else { settle(); return }
        draft = nil
        operationRevision &+= 1
        operation = Task {
            do {
                let recording = try await store.finishMicrophoneSegment(pending.id)
                savedSegments += 1
                libraryModel.selectedID = recording.id
                await libraryModel.refresh()
                if pauseRequested || stopRequested { settle() } else { launchSegment() }
            } catch {
                fail(error)
            }
        }
    }

    private func settle() {
        ticker?.cancel()
        ticker = nil
        level = 0
        if let started { elapsed = Self.seconds(started.duration(to: .now)) }
        if stopRequested { warning = nil }
        phase = stopRequested ? .idle : .paused
        if phase == .idle, let reservation = captureReservation {
            processingCoordinator.endCapture(reservation)
            captureReservation = nil
        }
    }

    private func discardUnstartedAndSettle() async {
        if let pending = draft, let store {
            draft = nil
            do { try await store.abandonMicrophoneSegment(pending.id, discardUnstarted: true) }
            catch { errorMessage = "Unused microphone draft could not be cleaned up. Its files are preserved." }
        }
        settle()
    }

    private func fail(_ error: Error) {
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        ticker?.cancel()
        ticker = nil
        level = 0
        // Pending files are deliberately left for explicit recovery; never delete captured bytes here.
        let pending = draft
        let didStart = draftStarted
        draft = nil
        errorMessage = "\(error.localizedDescription) Any pending audio has been preserved for recovery."
        phase = .stopping
        operationRevision &+= 1
        operation = Task {
            if let pending, let store {
                // A recording failure releases ownership without deleting possibly partial audio.
                try? await store.abandonMicrophoneSegment(pending.id, discardUnstarted: !didStart)
            }
            phase = .idle
            if let reservation = captureReservation {
                processingCoordinator.endCapture(reservation)
                captureReservation = nil
            }
            await libraryModel.refresh()
        }
    }

    private func beginMetering() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self, let audio = self.recorder, self.phase == .recording else { return }
                if let started = self.started { self.elapsed = Self.seconds(started.duration(to: .now)) }
                audio.updateMeters()
                let decibels = audio.averagePower(forChannel: 0)
                self.level = decibels.isFinite ? min(1, max(0, pow(10, Double(decibels) / 20))) : 0
                ticks += 1
                if ticks % 5 == 0 {
                    do {
                        let currentRoute = try InputRoute.current()
                        guard currentRoute == self.route else {
                            self.pause(reason: "The default input or sample rate changed. Microphone released; check the route and resume explicitly.")
                            return
                        }
                        self.deviceMuted = currentRoute.isMuted
                        try Self.checkSpace(at: audio.url.deletingLastPathComponent())
                        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                            self.pause(reason: "Microphone capture stopped or permission changed. Check access before resuming.")
                            return
                        }
                    } catch {
                        self.pause(reason: error.localizedDescription)
                        return
                    }
                }
                if self.deviceMuted {
                    self.silenceSince = nil
                    self.warning = Self.mutedWarning
                } else if !decibels.isFinite || decibels < -55 {
                    if self.silenceSince == nil { self.silenceSince = .now }
                    if let since = self.silenceSince, Self.seconds(since.duration(to: .now)) >= 2 {
                        self.warning = "Little or no microphone signal. Check mute and input level."
                    } else {
                        self.warning = nil
                    }
                } else {
                    self.silenceSince = nil
                    self.warning = nil
                }
            }
        }
    }

    private static let mutedWarning = "The selected microphone reports that its input is muted."

    func recoverPending() {
        guard !isShuttingDown, !isActive, !libraryModel.isBusy else { return }
        phase = .stopping
        operationRevision &+= 1
        operation = Task {
            var failures = 0
            do {
                let store = try await libraryModel.openLibrary()
                let snapshot = try await store.load()
                for id in snapshot.pendingCaptures {
                    do { _ = try await store.finishMicrophoneSegment(id, recovered: true) }
                    catch { failures += 1 }
                }
                await libraryModel.refresh()
                if failures > 0 {
                    errorMessage = "\(failures) pending segment(s) could not be recovered as readable audio. Files remain in PendingCaptures; no bytes were discarded."
                }
                phase = .idle
            } catch { fail(error) }
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let url = recorder.url
        Task { @MainActor [weak self] in
            guard let self, self.recorder?.url == url else { return }
            self.recorder = nil
            self.ticker?.cancel()
            self.ticker = nil
            self.level = 0
            if !flag {
                self.fail(CaptureFailure("The microphone reported an interrupted recording."))
            } else {
                self.sealAndContinue()
            }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        let url = recorder.url
        Task { @MainActor [weak self] in
            guard let self, self.recorder?.url == url else { return }
            self.fail(CaptureFailure("The microphone could not write audio. Check storage and device availability."))
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private static func checkSpace(at url: URL) throws {
        guard let values = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
              let available = values[.systemFreeSize] as? NSNumber else {
            throw CaptureFailure("Recording paused because available storage could not be checked. Check the library location before resuming.")
        }
        guard available.int64Value >= 128 * 1_048_576 else {
            throw CaptureFailure("Recording paused because less than 128 MB of free storage is available. Free space before resuming.")
        }
    }
}

/// Keep NotificationCenter's block registration scoped to the recorder's lifetime.
private final class WorkspaceSleepObservation {
    private let center: NotificationCenter
    private let token: NSObjectProtocol

    @MainActor
    init(_ action: @escaping @Sendable () -> Void) {
        center = NSWorkspace.shared.notificationCenter
        token = center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in action() }
    }

    deinit { center.removeObserver(token) }
}

private struct CaptureFailure: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Observe the system default input; changing routes always requires an explicit resume.
private struct InputRoute: Equatable {
    let device: AudioDeviceID
    let uid: String
    let name: String
    let sampleRate: Double

    var isMuted: Bool {
        Self.readFlag(kAudioDevicePropertyMute, device: device, scope: kAudioDevicePropertyScopeInput) == true
    }

    private static func readFlag(_ selector: AudioObjectPropertySelector, device: AudioDeviceID,
                                 scope: AudioObjectPropertyScope) -> Bool? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var flag: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &flag) == noErr else { return nil }
        return flag != 0
    }

    static func current() throws -> InputRoute {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { throw CaptureFailure("No default microphone is available.") }
        if readFlag(kAudioDevicePropertyDeviceIsAlive, device: device, scope: kAudioObjectPropertyScopeGlobal) == false {
            throw CaptureFailure("The default microphone reports that it disconnected. Check the input and resume explicitly.")
        }
        func string(_ selector: AudioObjectPropertySelector) throws -> String {
            var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var value: Unmanaged<CFString>?
            var bytes = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &property, 0, nil, &bytes, &value) == noErr,
                  let value else {
                throw CaptureFailure("The default microphone identity could not be read.")
            }
            // Core Audio CF-valued properties return a reference owned by the caller.
            return value.takeRetainedValue() as String
        }
        var rate: Float64 = 0
        size = UInt32(MemoryLayout<Float64>.size)
        address.mSelector = kAudioDevicePropertyNominalSampleRate
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr, rate.isFinite, rate > 0 else {
            throw CaptureFailure("The microphone sample rate could not be read.")
        }
        return try InputRoute(device: device, uid: string(kAudioDevicePropertyDeviceUID), name: string(kAudioObjectPropertyName), sampleRate: rate)
    }
}
