@preconcurrency import AVFoundation
import Foundation
import Darwin
import Dispatch
import CryptoKit
import Testing
@testable import RecollectApp

@MainActor
@Suite(.serialized)
struct MediaInspectionTests {
    @Test func inspectsVerifiedAudioAndKeepsUndecodableOriginal() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectMedia-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let audioFile = base.appendingPathComponent("one-second.wav")
        let brokenFile = base.appendingPathComponent("broken.wav")
        try waveFile().write(to: audioFile)
        let broken = Data("not a wave file".utf8)
        try broken.write(to: brokenFile)
        let model = LibraryModel(root: base.appendingPathComponent("library"))
        let library = try await model.openLibrary()
        let audio = try await library.importFile(at: audioFile)
        let unreadable = try await library.importFile(at: brokenFile)
        let verifiedAudio = try await model.verifiedOriginal(for: audio)
        let verifiedBroken = try await model.verifiedOriginal(for: unreadable)

        let result = MediaInspector.inspect(try Data(contentsOf: verifiedAudio)).0
        guard case let .playable(audioTracks, videoTracks, duration) = result else {
            Issue.record("Expected macOS to identify the synthetic PCM WAV as playable: \(result)")
            return
        }
        #expect(audioTracks == 1 && videoTracks == 0)
        let seconds = try #require(duration)
        #expect(abs(seconds - 1.0) < 0.01)
        let prepared = try PreparedAudioReview.prepare(url: verifiedAudio, expectedSize: audio.byteCount,
                                                       expectedSHA256: audio.sha256)
        let playback = try PreparedAudioPlayback(prepared)
        #expect(abs(playback.duration - 1.0) < 0.01)
        playback.seek(to: 0.25)
        #expect(abs(playback.currentTime - 0.25) < 0.01)
        let brokenResult = MediaInspector.inspect(try Data(contentsOf: verifiedBroken)).0
        switch brokenResult {
        case .unplayable, .unavailable, .unqualifiedContainer: break
        case .protected, .playable: Issue.record("Invalid bytes must not be reported as playable or known protected media")
        }
        #expect(try Data(contentsOf: verifiedBroken) == broken)
    }

    @Test func opensUnlinkedPCMThroughHeldDescriptor() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectFDProbe-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("synthetic.wav")
        try waveFile().write(to: file)
        let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { Issue.record("Could not open synthetic snapshot"); return }
        defer { close(fd) }
        #expect(unlink(file.path) == 0)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        var status = stat()
        #expect(fstat(fd, &status) == 0 && status.st_nlink == 0)
        let url = URL(fileURLWithPath: "/dev/fd/\(fd)")
        let player = try AVAudioPlayer(contentsOf: url)
        #expect(abs(player.duration - 1.0) < 0.01)
        // Initialization only: audible output and long-file resource use remain unqualified.
    }

    @Test func reviewSnapshotVerifiesAndKeepsItsOwnBytes() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectReviewSnapshot-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("audio.wav")
        let original = waveFile()
        let hash = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        try original.write(to: file)
        let snapshot = try MediaReviewSnapshot.load(url: file, expectedSize: Int64(original.count), expectedSHA256: hash)
        var changed = original
        changed[changed.count - 1] = 1
        try changed.write(to: file)
        #expect(snapshot == original)
        #expect(MediaInspector.inspect(snapshot).0 != .unqualifiedContainer)
        let playback = try PreparedAudioPlayback(.memory(snapshot))
        #expect(abs(playback.duration - 1.0) < 0.01)
        #expect(throws: MediaReviewError.changed) {
            try MediaReviewSnapshot.load(url: file, expectedSize: Int64(original.count), expectedSHA256: hash)
        }
        #expect(throws: MediaReviewError.tooLarge) {
            try MediaReviewSnapshot.load(url: file, expectedSize: MediaReviewSnapshot.maximumBytes + 1, expectedSHA256: hash)
        }
        try FileManager.default.removeItem(at: file)
        let target = base.appendingPathComponent("target.wav")
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(throws: MediaReviewError.unavailable) {
            try MediaReviewSnapshot.load(url: file, expectedSize: Int64(original.count), expectedSHA256: hash)
        }
    }

    @Test func fileBackedSnapshotIsUnlinkedAndIndependent() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectFileSnapshot-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("source.wav")
        let original = waveFile()
        let hash = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        try original.write(to: file)
        let snapshot = try FileBackedReviewSnapshot.create(source: file, expectedSize: Int64(original.count),
                                                           expectedSHA256: hash, temporaryRoot: base)
        #expect(snapshot.byteCount == Int64(original.count))
        let descriptor = try #require(Int32(snapshot.descriptorURL.lastPathComponent))
        var status = stat()
        #expect(fstat(descriptor, &status) == 0 && status.st_nlink == 0 && status.st_mode & 0o077 == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path) == ["source.wav"])
        let player = try AVAudioPlayer(contentsOf: snapshot.descriptorURL)
        #expect(abs(player.duration - 1.0) < 0.01)
        var changed = original
        changed[changed.count - 1] = 1
        try changed.write(to: file)
        #expect(try snapshot.read(offset: 0, count: original.count) == original)
        #expect(MediaContainerGate.isQualifiedPCMWave(snapshot))
        #expect(try snapshot.read(offset: 12, count: 4) == Data("fmt ".utf8))
        #expect(throws: MediaReviewError.invalidRead) {
            try snapshot.read(offset: Int64(original.count), count: 1)
        }
        #expect(throws: MediaReviewError.changed) {
            try FileBackedReviewSnapshot.create(source: file, expectedSize: Int64(original.count),
                                                expectedSHA256: hash, temporaryRoot: base)
        }
        #expect(throws: MediaReviewError.fileBackedTooLarge) {
            try FileBackedReviewSnapshot.create(source: file, expectedSize: FileBackedReviewSnapshot.maximumBytes + 1,
                                                expectedSHA256: hash, temporaryRoot: base)
        }
        try FileManager.default.removeItem(at: file)
        let target = base.appendingPathComponent("target.wav")
        try original.write(to: target)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(throws: MediaReviewError.unavailable) {
            try FileBackedReviewSnapshot.create(source: file, expectedSize: Int64(original.count),
                                                expectedSHA256: hash, temporaryRoot: base)
        }
    }

    @Test func largeWAVPreparationKeepsAnIndependentUnlinkedSnapshot() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectLargeReview-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("large.wav")
        var bytes = waveFile()
        bytes.append(Data(repeating: 0, count: Int(MediaReviewSnapshot.maximumBytes)))
        var riffSize = UInt32(bytes.count - 8).littleEndian
        var dataSize = UInt32(bytes.count - 44).littleEndian
        withUnsafeBytes(of: &riffSize) { bytes.replaceSubrange(4..<8, with: $0) }
        withUnsafeBytes(of: &dataSize) { bytes.replaceSubrange(40..<44, with: $0) }
        let expectedSize = Int64(bytes.count)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try bytes.write(to: source)
        #expect(expectedSize > MediaReviewSnapshot.maximumBytes)
        let prepared = try await Task.detached {
            try PreparedAudioReview.prepare(url: source, expectedSize: expectedSize, expectedSHA256: hash)
        }.value
        guard case let .file(snapshot) = prepared else {
            Issue.record("Expected a large PCM WAV to use the file-backed snapshot")
            return
        }
        let (inspection, player) = MediaInspector.inspectQualified(snapshot)
        guard case .playable = inspection else {
            Issue.record("Expected the file-backed synthetic WAV to initialize an audio player")
            return
        }
        #expect(player != nil)
        let playback = try PreparedAudioPlayback(prepared)
        playback.seek(to: 1.25)
        #expect(abs(playback.currentTime - 1.25) < 0.01)
        let writer = try FileHandle(forWritingTo: source)
        try writer.seek(toOffset: UInt64(expectedSize - 1))
        try writer.write(contentsOf: Data([1]))
        try writer.close()
        #expect(try snapshot.read(offset: expectedSize - 1, count: 1) == Data([0]))
    }

    @Test func smallUnsupportedAudioIsNotPreparedForPlayback() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectUnsupportedReview-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("unknown.wav")
        let bytes = Data("unsupported synthetic media".utf8)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try bytes.write(to: source)
        let prepared = try PreparedAudioReview.prepare(url: source, expectedSize: Int64(bytes.count), expectedSHA256: hash)
        guard case .unqualified = prepared else {
            Issue.record("Unsupported bytes must not reach an audio player")
            return
        }
        #expect(throws: MediaReviewError.unqualifiedContainer) {
            try PreparedAudioPlayback(prepared)
        }
    }

    @Test func fileBackedMP3PreflightMatchesMemoryAcrossCacheBoundaries() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectMP3Snapshot-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let fixture = try #require(Bundle.module.url(forResource: "SyntheticTone", withExtension: "mp3", subdirectory: "Fixtures"))
        let tone = try Data(contentsOf: fixture)
        var bytes = Data()
        for _ in 0..<20 { bytes.append(tone) }
        #expect(bytes.count > 65_536 && MPEG3Gate.isQualified(bytes))
        let source = base.appendingPathComponent("audio.mp3")
        try bytes.write(to: source)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let snapshot = try FileBackedReviewSnapshot.create(source: source, expectedSize: Int64(bytes.count),
                                                           expectedSHA256: hash, temporaryRoot: base)
        #expect(MPEG3Gate.isQualified(snapshot))
        #expect(!MediaContainerGate.isQualifiedPCMWave(snapshot))
        var damaged = bytes
        damaged[damaged.count - 1] = 0
        damaged.removeLast() // A truncated final MPEG frame is rejected by both sources.
        try damaged.write(to: source)
        let damagedHash = SHA256.hash(data: damaged).map { String(format: "%02x", $0) }.joined()
        let damagedSnapshot = try FileBackedReviewSnapshot.create(source: source, expectedSize: Int64(damaged.count),
                                                                  expectedSHA256: damagedHash, temporaryRoot: base)
        #expect(!MPEG3Gate.isQualified(damaged))
        #expect(!MPEG3Gate.isQualified(damagedSnapshot))
        #expect(MPEG3Gate.isQualified(snapshot)) // The original unlinked snapshot is independent.
    }

    @Test func fileBackedSnapshotStopsWhenFreeSpaceDrops() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectLowSpace-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("synthetic.bin")
        let bytes = Data(repeating: 0, count: 5 * 1_048_576)
        try bytes.write(to: source)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let space = ReviewSpaceProbe()
        #expect(throws: MediaReviewError.temporaryStorageUnavailable) {
            try FileBackedReviewSnapshot.create(source: source, expectedSize: Int64(bytes.count), expectedSHA256: hash,
                                                temporaryRoot: base, availableSpace: { _ in space.next() })
        }
        #expect(space.calls >= 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path) == ["synthetic.bin"])
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test func fileBackedSnapshotRejectsConcurrentCopies() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectConcurrentSnapshot-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("synthetic.wav")
        let bytes = waveFile()
        try bytes.write(to: source)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let first = Task.detached {
            try FileBackedReviewSnapshot.create(source: source, expectedSize: Int64(bytes.count), expectedSHA256: hash,
                                                temporaryRoot: base, availableSpace: { _ in
                entered.signal()
                _ = release.wait(timeout: .now() + 5)
                return UInt64.max
            })
        }
        defer { release.signal() }
        let didEnter = await Task.detached { waitForReviewSignal(entered) }.value
        #expect(didEnter)
        #expect(throws: MediaReviewError.temporaryStorageBusy) {
            try FileBackedReviewSnapshot.create(source: source, expectedSize: Int64(bytes.count), expectedSHA256: hash,
                                                temporaryRoot: base, availableSpace: { _ in UInt64.max })
        }
        release.signal()
        release.signal() // Initial and final space checks can both invoke the probe.
        let completed = try await first.value
        #expect(try completed.read(offset: 0, count: bytes.count) == bytes)
    }

    @Test func cancelledFileBackedSnapshotLeavesNoNamedCopy() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectCancelledSnapshot-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("source.wav")
        let bytes = waveFile()
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try bytes.write(to: source)
        let task = Task { @MainActor in
            try FileBackedReviewSnapshot.create(source: source, expectedSize: Int64(bytes.count),
                                                expectedSHA256: hash, temporaryRoot: base)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path) == ["source.wav"])
    }

    @Test func pcmGateRejectsTruncationAndForgedMetadata() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectWaveGate-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("source.wav")
        var bytes = waveFile()
        try bytes.write(to: file)
        #expect(MediaContainerGate.isQualifiedPCMWave(try Data(contentsOf: file)))
        bytes.removeLast()
        try bytes.write(to: file)
        #expect(!MediaContainerGate.isQualifiedPCMWave(try Data(contentsOf: file)))
        bytes = waveFile()
        bytes[20] = 3 // 16-bit floating point is unsupported.
        try bytes.write(to: file)
        #expect(!MediaContainerGate.isQualifiedPCMWave(try Data(contentsOf: file)))
        bytes = waveFile()
        bytes[28] = 0 // Incorrect byte rate.
        try bytes.write(to: file)
        #expect(!MediaContainerGate.isQualifiedPCMWave(try Data(contentsOf: file)))
        bytes = waveFile()
        bytes[36] = 0 // Only a direct data chunk is accepted.
        try bytes.write(to: file)
        #expect(!MediaContainerGate.isQualifiedPCMWave(try Data(contentsOf: file)))
    }

    @Test func acceptsWAVPaddingAndInfoButRejectsUnknownChunks() throws {
        func chunk(_ tag: String, _ payload: Data) -> Data {
            var result = Data(tag.utf8)
            var size = UInt32(payload.count).littleEndian
            withUnsafeBytes(of: &size) { result.append(contentsOf: $0) }
            result.append(payload)
            if payload.count % 2 != 0 { result.append(0) }
            return result
        }
        var info = Data("INFO".utf8)
        info.append(chunk("INAM", Data("Test\0".utf8)))
        var wav = waveFile()
        let extra = chunk("JUNK", Data([1, 2, 3])) + chunk("LIST", info)
        wav.insert(contentsOf: extra, at: 36)
        var riffSize = UInt32(wav.count - 8).littleEndian
        withUnsafeBytes(of: &riffSize) { wav.replaceSubrange(4..<8, with: $0) }
        #expect(MediaContainerGate.isQualifiedPCMWave(wav))
        guard case .playable = MediaInspector.inspect(wav).0 else {
            Issue.record("Expected padded PCM WAV with INFO metadata to be playable")
            return
        }
        var unknown = wav
        unknown.replaceSubrange(36..<40, with: Data("url ".utf8))
        #expect(!MediaContainerGate.isQualifiedPCMWave(unknown))
        var unknownInfo = wav
        let name = try #require(unknownInfo.range(of: Data("INAM".utf8)))
        unknownInfo.replaceSubrange(name, with: Data("url ".utf8))
        #expect(!MediaContainerGate.isQualifiedPCMWave(unknownInfo))
        var truncated = wav
        truncated.removeLast()
        #expect(!MediaContainerGate.isQualifiedPCMWave(truncated))
    }

    @Test(arguments: [false, true])
    func acceptsFloatingPointWAVAndRejectsMalformedHeaders(extensible: Bool) throws {
        var wave = floatingWave(extensible: extensible)
        #expect(MediaContainerGate.isQualifiedPCMWave(wave))
        guard case .playable = MediaInspector.inspect(wave).0 else {
            Issue.record("Expected synthetic floating-point WAV to be playable")
            return
        }
        let fact = try #require(wave.range(of: Data("fact".utf8)))
        wave[fact.lowerBound + 8] = 0 // Incorrect frame count.
        #expect(!MediaContainerGate.isQualifiedPCMWave(wave))
        if extensible {
            var unsupported = floatingWave(extensible: true)
            unsupported[44] = 6 // A-law subtype is not qualified.
            #expect(!MediaContainerGate.isQualifiedPCMWave(unsupported))
            var truncatedExtension = floatingWave(extensible: true)
            truncatedExtension[36] = 21 // cbSize must be exactly 22.
            #expect(!MediaContainerGate.isQualifiedPCMWave(truncatedExtension))
        }
    }

    @Test func acceptsSelfContainedAACAndRejectsExternalReferences() async throws {
        // SyntheticTone.m4a is a 0.5-second AAC-LC tone generated with ffmpeg's sine source.
        let fixture = try #require(Bundle.module.url(forResource: "SyntheticTone", withExtension: "m4a", subdirectory: "Fixtures"))
        let original = try Data(contentsOf: fixture)
        #expect(AACM4AGate.isQualified(original))
        guard case .playable = MediaInspector.inspect(original).0 else {
            Issue.record("Expected synthetic self-contained AAC-LC audio to be playable")
            return
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectM4A-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("source.m4a")
        try original.write(to: source)
        let hash = SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined()
        let snapshot = try FileBackedReviewSnapshot.create(source: source, expectedSize: Int64(original.count),
                                                           expectedSHA256: hash, temporaryRoot: base)
        #expect(AACM4AGate.isQualified(snapshot))
        var padded = original
        let media = try #require(padded.range(of: Data("mdat".utf8)))
        let sizeOffset = media.lowerBound - 4
        let size = padded[sizeOffset..<media.lowerBound].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let end = sizeOffset + Int(size)
        padded.insert(contentsOf: Data(repeating: 0, count: 70_000), at: end)
        let enlarged = size + 70_000
        padded.replaceSubrange(sizeOffset..<media.lowerBound, with: [
            UInt8((enlarged >> 24) & 255), UInt8((enlarged >> 16) & 255),
            UInt8((enlarged >> 8) & 255), UInt8(enlarged & 255)
        ])
        #expect(AACM4AGate.isQualified(padded))
        let largeSource = base.appendingPathComponent("padded.m4a")
        try padded.write(to: largeSource)
        let paddedHash = SHA256.hash(data: padded).map { String(format: "%02x", $0) }.joined()
        let paddedSnapshot = try FileBackedReviewSnapshot.create(source: largeSource, expectedSize: Int64(padded.count),
                                                                 expectedSHA256: paddedHash, temporaryRoot: base)
        #expect(AACM4AGate.isQualified(paddedSnapshot))
        let external = try referenceMovie(original, target: source)
        #expect(!AACM4AGate.isQualified(external))
        let externalURL = base.appendingPathComponent("external.m4a")
        try external.write(to: externalURL)
        let externalHash = SHA256.hash(data: external).map { String(format: "%02x", $0) }.joined()
        let externalSnapshot = try FileBackedReviewSnapshot.create(source: externalURL, expectedSize: Int64(external.count),
                                                                   expectedSHA256: externalHash, temporaryRoot: base)
        #expect(!AACM4AGate.isQualified(externalSnapshot))
        let preparedExternal = try PreparedAudioReview.prepare(url: externalURL, expectedSize: Int64(external.count),
                                                              expectedSHA256: externalHash)
        guard case .unqualified = preparedExternal else {
            Issue.record("External-reference M4A must not be prepared for playback")
            return
        }
        let permissiveSource = AVURLAsset(url: source, options: [AVURLAssetReferenceRestrictionsKey: 0])
        let permissiveReference = AVURLAsset(url: externalURL, options: [AVURLAssetReferenceRestrictionsKey: 0])
        let sourceSample = await readSample(permissiveSource)
        let referenceSample = await readSample(permissiveReference)
        #expect(sourceSample != nil && sourceSample == referenceSample)
        var urlDescriptor = original
        let esds = try #require(urlDescriptor.range(of: Data("esds".utf8)))
        urlDescriptor[esds.lowerBound + 15] = 0x40 // ES descriptor URL flag.
        #expect(!AACM4AGate.isQualified(urlDescriptor))
        var encrypted = original
        let codec = try #require(encrypted.range(of: Data("mp4a".utf8)))
        encrypted.replaceSubrange(codec, with: Data("enca".utf8))
        #expect(!AACM4AGate.isQualified(encrypted))
        var videoHandler = original
        let handler = try #require(videoHandler.range(of: Data("soun".utf8)))
        videoHandler.replaceSubrange(handler, with: Data("vide".utf8))
        #expect(!AACM4AGate.isQualified(videoHandler))
        var truncated = original
        truncated.removeLast()
        #expect(!AACM4AGate.isQualified(truncated))
        var unknown = original
        unknown.append(contentsOf: [0, 0, 0, 8] + Array("uuid".utf8))
        #expect(!AACM4AGate.isQualified(unknown))
    }

    @Test func acceptsBoundedM4ATextMetadataAndRejectsUnknownTypes() throws {
        // SyntheticTaggedTone.m4a is a generated AAC tone with synthetic title/artist tags.
        let fixture = try #require(Bundle.module.url(forResource: "SyntheticTaggedTone", withExtension: "m4a", subdirectory: "Fixtures"))
        let original = try Data(contentsOf: fixture)
        #expect(AACM4AGate.isQualified(original))
        guard case .playable = MediaInspector.inspect(original).0 else {
            Issue.record("Expected synthetic text-tagged AAC-LC audio to be playable")
            return
        }
        var unknown = original
        let titleTag = try #require(unknown.range(of: Data([0xa9, 0x6e, 0x61, 0x6d])))
        unknown.replaceSubrange(titleTag, with: Data("url ".utf8))
        #expect(!AACM4AGate.isQualified(unknown))
        var unknownDataType = original
        let list = try #require(unknownDataType.range(of: Data("ilst".utf8)))
        let data = try #require(unknownDataType.range(of: Data("data".utf8), in: list.upperBound..<unknownDataType.endIndex))
        unknownDataType[data.lowerBound + 7] = 15
        #expect(!AACM4AGate.isQualified(unknownDataType))
        var invalidText = original
        let title = try #require(invalidText.range(of: Data("Synthetic title".utf8)))
        invalidText[title.lowerBound] = 0xff
        #expect(!AACM4AGate.isQualified(invalidText))
    }

    @Test(arguments: [3, 4])
    func acceptsBoundedMP3AndRejectsUnknownMetadata(version: UInt8) throws {
        // SyntheticTone.mp3 is a 0.5-second tone generated with ffmpeg's sine filter;
        // it contains no recorded media or private metadata.
        let fixture = try #require(Bundle.module.url(forResource: "SyntheticTone", withExtension: "mp3", subdirectory: "Fixtures"))
        let raw = try Data(contentsOf: fixture)
        #expect(MPEG3Gate.isQualified(raw))
        guard case .playable = MediaInspector.inspect(raw).0 else {
            Issue.record("Expected synthetic MPEG Layer III audio to be playable")
            return
        }
        func metadata(_ name: String) -> Data {
            var data = Data([0x49, 0x44, 0x33, version, 0, 0, 0, 0, 0, 16])
            data.append(contentsOf: name.utf8)
            data.append(contentsOf: [0, 0, 0, 6, 0, 0, 0])
            data.append(contentsOf: "Tone!".utf8)
            return data
        }
        let tagged = metadata("TIT2") + raw
        #expect(MPEG3Gate.isQualified(tagged))
        guard case .playable = MediaInspector.inspect(tagged).0 else {
            Issue.record("Expected a text-tagged synthetic MP3 to be playable")
            return
        }
        #expect(!MPEG3Gate.isQualified(metadata("WXXX") + raw))
        var truncated = raw
        truncated.removeLast()
        #expect(!MPEG3Gate.isQualified(truncated))
        var invalidBitrate = raw
        invalidBitrate[2] = (invalidBitrate[2] & 0x0f) | 0xf0
        #expect(!MPEG3Gate.isQualified(invalidBitrate))
        var invalidTag = tagged
        invalidTag[6] = 0x80 // ID3 sizes must be synchsafe.
        #expect(!MPEG3Gate.isQualified(invalidTag))
    }

    @Test(arguments: [3, 4])
    func acceptsEmbeddedMP3ArtworkButRejectsLinks(version: UInt8) throws {
        let fixture = try #require(Bundle.module.url(forResource: "SyntheticTone", withExtension: "mp3", subdirectory: "Fixtures"))
        let raw = try Data(contentsOf: fixture)
        // These tiny black images were generated locally with ffmpeg's color source.
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAACXBIWXMAAAABAAAAAQBPJcTWAAAAEElEQVR4nGNgGAWjYBTAAAADEAABPywr7AAAAABJRU5ErkJggg=="))
        let jpeg = try #require(Data(base64Encoded: "/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYxLjE5LjEwMQD/2wBDAAgEBAQEBAUFBQUFBQYGBgYGBgYGBgYGBgYHBwcICAgHBwcGBgcHCAgICAkJCQgICAgJCQoKCgwMCwsODg4RERT/xABLAAEBAAAAAAAAAAAAAAAAAAAACAEBAAAAAAAAAAAAAAAAAAAAABABAAAAAAAAAAAAAAAAAAAAABEBAAAAAAAAAAAAAAAAAAAAAP/AABEIABAAEAMBIgACEQADEQD/2gAMAwEAAhEDEQA/AJ/AB//Z"))
        func sizeBytes(_ value: Int, synchsafe: Bool) -> [UInt8] {
            if synchsafe { return [UInt8((value >> 21) & 127), UInt8((value >> 14) & 127), UInt8((value >> 7) & 127), UInt8(value & 127)] }
            return [UInt8((value >> 24) & 255), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)]
        }
        func tagged(mime: String, image: Data) -> Data {
            var payload = Data([0]) // ISO-8859-1, empty description.
            payload.append(contentsOf: mime.utf8)
            payload.append(contentsOf: [0, 3, 0]) // MIME terminator, front cover, description terminator.
            payload.append(image)
            var frame = Data("APIC".utf8)
            frame.append(contentsOf: sizeBytes(payload.count, synchsafe: version == 4))
            frame.append(contentsOf: [0, 0]); frame.append(payload)
            var tag = Data([0x49, 0x44, 0x33, version, 0, 0])
            tag.append(contentsOf: sizeBytes(frame.count, synchsafe: true)); tag.append(frame)
            return tag + raw
        }
        for (mime, image) in [("image/png", png), ("image/jpeg", jpeg)] {
            let mp3 = tagged(mime: mime, image: image)
            #expect(MPEG3Gate.isQualified(mp3))
            guard case .playable = MediaInspector.inspect(mp3).0 else {
                Issue.record("Expected synthetic MP3 with embedded artwork to be playable")
                return
            }
        }
        #expect(!MPEG3Gate.isQualified(tagged(mime: "-->", image: Data("https://invalid.example/cover".utf8))))
        #expect(!MPEG3Gate.isQualified(tagged(mime: "image/png", image: jpeg)))
        #expect(!MPEG3Gate.isQualified(tagged(mime: "image/jpeg", image: Data())))
        let tooLongDescription = Data(repeating: 65, count: 4_097) + Data([0]) + png
        func taggedWithLongDescription() -> Data {
            var payload = Data([0]); payload.append(contentsOf: "image/png".utf8)
            payload.append(contentsOf: [0, 3]); payload.append(tooLongDescription)
            var frame = Data("APIC".utf8)
            frame.append(contentsOf: sizeBytes(payload.count, synchsafe: version == 4))
            frame.append(contentsOf: [0, 0]); frame.append(payload)
            var tag = Data([0x49, 0x44, 0x33, version, 0, 0])
            tag.append(contentsOf: sizeBytes(frame.count, synchsafe: true)); tag.append(frame)
            return tag + raw
        }
        #expect(!MPEG3Gate.isQualified(taggedWithLongDescription()))
    }

    @Test func acceptsExtensiblePCMAndRejectsInvalidValidBits() throws {
        let wave = floatingWave(extensible: true, pcmSubtype: true)
        #expect(MediaContainerGate.isQualifiedPCMWave(wave))
        guard case .playable = MediaInspector.inspect(wave).0 else {
            Issue.record("Expected synthetic extensible PCM WAV to be playable")
            return
        }
        var invalid = wave
        invalid[38] = 0 // Valid bits cannot be zero.
        #expect(!MediaContainerGate.isQualifiedPCMWave(invalid))
        var extendedFormat = waveFile()
        extendedFormat.insert(contentsOf: [0, 0], at: 36)
        extendedFormat[16] = 18 // WAVEFORMATEX with zero extension length.
        var riffSize = UInt32(extendedFormat.count - 8).littleEndian
        withUnsafeBytes(of: &riffSize) { extendedFormat.replaceSubrange(4..<8, with: $0) }
        #expect(MediaContainerGate.isQualifiedPCMWave(extendedFormat))
        guard case .playable = MediaInspector.inspect(extendedFormat).0 else {
            Issue.record("Expected synthetic WAVEFORMATEX PCM to be playable")
            return
        }
    }

    private func floatingWave(extensible: Bool, pcmSubtype: Bool = false) -> Data {
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        let formatSize: UInt32 = extensible ? 40 : 18
        let totalSize = 4 + 8 + Int(formatSize) + 12 + 8 + 32_000
        append(UInt32(totalSize))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(formatSize)
        append(UInt16(extensible ? 0xfffe : 3))
        append(UInt16(1)); append(UInt32(8_000)); append(UInt32(32_000))
        append(UInt16(4)); append(UInt16(32))
        if extensible {
            append(UInt16(22)); append(UInt16(32)); append(UInt32(0))
            data.append(contentsOf: [pcmSubtype ? 1 : 3, 0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71])
        } else {
            append(UInt16(0))
        }
        data.append(contentsOf: "fact".utf8)
        append(UInt32(4)); append(UInt32(8_000))
        data.append(contentsOf: "data".utf8)
        append(UInt32(32_000)); data.append(Data(repeating: 0, count: 32_000))
        return data
    }

    @Test(arguments: [false, true])
    func acceptsSimpleGeneratedCAFAndRejectsUnknownChunks(recorderSettings: Bool) async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectCAFGate-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appendingPathComponent("microphone.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        let samples = try #require(buffer.floatChannelData?[0])
        for frame in 0..<4_800 { samples[frame] = 0 }
        let settings: [String: Any] = recorderSettings ? [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ] : format.settings
        do {
            let writer = try AVAudioFile(forWriting: file, settings: settings)
            try writer.write(from: buffer)
        }
        if !MediaContainerGate.isSimplePCMCAF(try Data(contentsOf: file)) {
            let fixtureBytes = try Data(contentsOf: file)
            var offset = 8
            var chunks: [String] = []
            while offset + 12 <= fixtureBytes.count && chunks.count < 20 {
                let tag = String(data: fixtureBytes[offset..<(offset + 4)], encoding: .ascii) ?? "?"
                let size = fixtureBytes[(offset + 4)..<(offset + 12)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                let start = offset + 12
                let payload = fixtureBytes[start..<min(start + 32, fixtureBytes.count)].map { String(format: "%02x", $0) }.joined()
                chunks.append("\(tag):\(size):\(payload)")
                guard size <= UInt64(fixtureBytes.count - start) else { break }
                offset = start + Int(size)
            }
            Issue.record("Synthetic CAF size=\(fixtureBytes.count) chunks=\(chunks.joined(separator: ","))")
        }
        let inspection = MediaInspector.inspect(try Data(contentsOf: file)).0
        guard case let .playable(audio, video, _) = inspection else {
            Issue.record("Expected the synthetic PCM CAF to be playable: \(inspection)")
            return
        }
        #expect(audio == 1 && video == 0)
        var bytes = try Data(contentsOf: file)
        // Insert an unrecognized empty chunk before the audio data.
        let dataChunk = try #require(bytes.range(of: Data("data".utf8), options: .backwards))
        bytes.insert(contentsOf: Array("xxxx".utf8) + Array(repeating: UInt8(0), count: 8), at: dataChunk.lowerBound)
        try bytes.write(to: file)
        #expect(!MediaContainerGate.isSimplePCMCAF(try Data(contentsOf: file)))
    }

    @Test func externalReferenceIsRejectedByRestrictedInspection() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("RecollectReference-\(UUID())")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("source.mov")
        let reference = base.appendingPathComponent("reference.mov")
        // ReferenceBase.mov is a 0.1-second synthetic silent mono PCM MOV generated with
        // ffmpeg's anullsrc filter; it contains no recorded media.
        let fixture = try #require(Bundle.module.url(forResource: "ReferenceBase", withExtension: "mov", subdirectory: "Fixtures"))
        let original = try Data(contentsOf: fixture)
        try original.write(to: source)
        try referenceMovie(original, target: source).write(to: reference)

        // Reject the reference before invoking AVFoundation. The permissive read below
        // establishes that the fixture actually points to the separate silent source.
        #expect(MediaInspector.inspect(try Data(contentsOf: reference)).0 == .unqualifiedContainer)
        let unrestricted = AVURLAsset(url: reference, options: [AVURLAssetReferenceRestrictionsKey: 0])
        let unrestrictedSample = await readSample(unrestricted)
        #expect(unrestrictedSample?.isEmpty == false)
        #expect(unrestrictedSample?.allSatisfy { $0 == 0 } == true)
    }

    private func readSample(_ asset: AVURLAsset) async -> Data? {
        do {
            let tracks = try await asset.load(.tracks)
            guard let track = tracks.first(where: { $0.mediaType == .audio }) else { return nil }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            guard reader.startReading() else { return nil }
            defer { reader.cancelReading() }
            guard let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
            let size = CMBlockBufferGetDataLength(block)
            guard size > 0 else { return nil }
            var data = Data(count: size)
            let status = data.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: bytes.baseAddress!)
            }
            return status == noErr ? data : nil
        } catch {
            return nil
        }
    }

    private func referenceMovie(_ original: Data, target: URL) throws -> Data {
        var bytes = [UInt8](original)
        func find(_ marker: String, after: Int = 0) throws -> Int {
            let range = try #require(original.range(of: Data(marker.utf8), in: after..<original.count))
            return range.lowerBound
        }
        let ancestors = try ["moov", "trak", "mdia", "minf", "dinf", "dref"].map { try find($0) }
        let url = try find("url ", after: try #require(ancestors.last))
        let mdat = try find("mdat")
        let mediaSize = bytes[(mdat - 4)..<mdat].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let mediaEnd = mdat - 4 + Int(mediaSize)
        guard mediaEnd <= bytes.count, mediaEnd > mdat + 4 else { throw CocoaError(.fileReadCorruptFile) }
        // Distinguish the referenced silent source from the reference container's own bytes.
        for index in (mdat + 4)..<mediaEnd { bytes[index] = 0x7f }
        let targetBytes = Array(target.absoluteString.utf8) + [0]
        // The synthetic container has one self-contained data reference. Convert it to an
        // external URL and expand the containing atom sizes, preserving its sample offsets.
        for position in ancestors + [url] {
            let start = position - 4
            let old = bytes[start..<position].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let size = old + UInt32(targetBytes.count)
            bytes[start] = UInt8((size >> 24) & 0xff)
            bytes[start + 1] = UInt8((size >> 16) & 0xff)
            bytes[start + 2] = UInt8((size >> 8) & 0xff)
            bytes[start + 3] = UInt8(size & 0xff)
        }
        bytes.replaceSubrange((url + 4)..<(url + 8), with: [0, 0, 0, 0])
        bytes.insert(contentsOf: targetBytes, at: url + 8)
        return Data(bytes)
    }

    private func waveFile() -> Data {
        var data = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        append(UInt32(36 + 16_000))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)) // PCM format chunk size
        append(UInt16(1)) // PCM
        append(UInt16(1)) // mono
        append(UInt32(8_000))
        append(UInt32(16_000))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(16_000))
        data.append(Data(repeating: 0, count: 16_000))
        return data
    }
}

private final class ReviewSpaceProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var calls: Int { lock.withLock { value } }
    func next() -> UInt64? {
        lock.withLock {
            value += 1
            return value == 1 ? UInt64.max : 0
        }
    }
}

private func waitForReviewSignal(_ signal: DispatchSemaphore) -> Bool {
    signal.wait(timeout: .now() + 5) == .success
}
