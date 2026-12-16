import AudioToolbox
import CoreMedia
import Foundation
import os

/// Live diagnostics only. Retains timing and level state, never captured samples.
final class ScreenAudioSignal: Sendable {
    enum Warning: Equatable {
        case noSamples, quiet, levelUnavailable

        func message(for source: String) -> String {
            switch self {
            case .noSamples: "No recent \(source) samples. Check the selected source."
            case .quiet: "Little or no signal in \(source). Check mute and volume."
            case .levelUnavailable: "\(source.capitalized) level could not be checked."
            }
        }
    }

    private struct State {
        var lastArrival: ContinuousClock.Instant?
        var quietDuration: Double = 0
        var quietEnd: Double?
        var levelAvailable = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func observe(_ sample: CMSampleBuffer, now: ContinuousClock.Instant = .now) {
        guard CMSampleBufferDataIsReady(sample), sample.numSamples > 0 else { return }
        let time = sample.presentationTimeStamp.seconds
        let format = sample.formatDescription.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let quiet = format.flatMap { Self.isQuiet(sample, format: $0) }
        let end = format.map { time + Double(sample.numSamples) / $0.mSampleRate } ?? .nan
        state.withLock {
            let previousArrival = $0.lastArrival
            $0.lastArrival = now
            $0.levelAvailable = quiet != nil && time.isFinite && end.isFinite && end > time
            guard $0.levelAvailable, quiet == true else {
                $0.quietDuration = 0
                $0.quietEnd = nil
                return
            }
            // A discontinuity is missing coverage, not evidence of silence.
            if let previous = $0.quietEnd, let previousArrival,
               previousArrival.duration(to: now) < .seconds(1), abs(time - previous) <= 0.05 {
                $0.quietDuration += max(0, end - max(time, previous))
            } else {
                $0.quietDuration = end - time
            }
            $0.quietEnd = end
        }
    }

    func warning(since started: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Warning? {
        state.withLock {
            if ($0.lastArrival ?? started).duration(to: now) >= .seconds(1) { return .noSamples }
            guard $0.lastArrival != nil else { return nil }
            guard $0.levelAvailable else { return .levelUnavailable }
            if $0.quietDuration >= 2 { return .quiet }
            return nil
        }
    }

    private static func isQuiet(_ sample: CMSampleBuffer, format: AudioStreamBasicDescription) -> Bool? {
        let flags = format.mFormatFlags
        let channels = Int(format.mChannelsPerFrame)
        guard format.mFormatID == kAudioFormatLinearPCM, (8_000...96_000).contains(format.mSampleRate),
              (1...2).contains(channels), (1...8_192).contains(sample.numSamples),
              flags & kAudioFormatFlagIsPacked != 0, flags & kAudioFormatFlagIsBigEndian == 0 else { return nil }
        let floatPCM = flags & kAudioFormatFlagIsFloat != 0 && format.mBitsPerChannel == 32
        let intPCM = flags & kAudioFormatFlagIsSignedInteger != 0 && format.mBitsPerChannel == 16
        guard floatPCM || intPCM else { return nil }
        let bytes = floatPCM ? MemoryLayout<Float>.stride : MemoryLayout<Int16>.stride
        return try? sample.withAudioBufferList(flags: .audioBufferListAssure16ByteAlignment) { buffers, _ -> Bool? in
            guard buffers.reduce(0, { $0 + Int($1.mNumberChannels) }) == channels else { return nil }
            var quiet = true
            for buffer in buffers {
                let count = sample.numSamples * Int(buffer.mNumberChannels)
                guard let data = buffer.mData, count > 0, Int(buffer.mDataByteSize) == count * bytes else { return nil }
                if floatPCM {
                    let values = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count)
                    for value in values {
                        guard value.isFinite else { return nil }
                        if abs(value) >= 0.003 { quiet = false }
                    }
                } else {
                    let values = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Int16.self), count: count)
                    if values.contains(where: { abs(Int($0)) >= 99 }) { quiet = false }
                }
            }
            return quiet
        }
    }
}
