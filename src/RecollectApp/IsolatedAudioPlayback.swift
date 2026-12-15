@preconcurrency import AVFoundation
import RecollectCore
import SwiftUI

enum IsolatedAudioSelection: String, CaseIterable, Identifiable {
    case both = "Both tracks"
    case output = "System audio"
    case microphone = "Microphone"

    var id: Self { self }

    func volumes(for tracks: [ScreenVideoOrigin.IsolatedAudioTrack]) -> [CMPersistentTrackID: Float] {
        Dictionary(uniqueKeysWithValues: tracks.map { track in
            let audible = self == .both || (self == .output && track.role != .microphone) ||
                (self == .microphone && track.role == .microphone)
            return (track.trackID, audible ? 1 : 0)
        })
    }
}

@MainActor
struct IsolatedAudioPlayback: View {
    let player: AVPlayer
    let item: AVPlayerItem
    let provenance: [ScreenVideoOrigin.IsolatedAudioTrack]
    @State private var audio: [AVAssetTrack] = []
    @State private var selection = IsolatedAudioSelection.both
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                BrandNotice(text: "Couldn’t match the isolated audio tracks to this original.", kind: .warning)
            } else if audio.isEmpty {
                ProgressView("Checking separate audio tracks…")
            } else {
                Picker("Listen to", selection: Binding(get: { selection }, set: { choice in select(choice) })) {
                    ForEach(IsolatedAudioSelection.allCases) { choice in
                        Text(choice == .output && provenance.contains(where: { $0.role == .application }) ? "App audio" : choice.rawValue).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .help("Changing audio tracks pauses playback.")
            }
        }
        .task {
            do {
                let tracks = try await item.asset.loadTracks(withMediaType: .audio)
                try Task.checkCancellation()
                guard player.currentItem === item else { return }
                guard tracks.count == 2, Set(tracks.map(\.trackID)) == Set(provenance.map(\.trackID)) else {
                    failed = true
                    return
                }
                audio = tracks
                apply(selection)
            } catch is CancellationError {
                return
            } catch {
                if player.currentItem === item { failed = true }
            }
        }
    }

    private func select(_ choice: IsolatedAudioSelection) {
        guard choice != selection, player.currentItem === item else { return }
        player.pause()
        apply(choice)
        selection = choice
    }

    private func apply(_ choice: IsolatedAudioSelection) {
        let volumes = choice.volumes(for: provenance)
        let mix = AVMutableAudioMix()
        mix.inputParameters = audio.map { track in
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.setVolume(volumes[track.trackID] ?? 0, at: .zero)
            return parameters
        }
        for track in item.tracks {
            if let id = track.assetTrack?.trackID, let volume = volumes[id] { track.isEnabled = volume > 0 }
        }
        item.audioMix = mix
    }
}
