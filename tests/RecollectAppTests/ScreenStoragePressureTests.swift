import Testing
@testable import RecollectApp

@MainActor
struct ScreenStoragePressureTests {
    @Test func captureStopsBelowTheReserveOrWhenCapacityIsUnknown() {
        guard #available(macOS 15, *) else { return }
        let reserve: Int64 = 128 * 1_048_576
        #expect(ScreenClipWriter.storageFailure(freeBytes: nil) == .storageUnavailable)
        #expect(ScreenClipWriter.storageFailure(freeBytes: 0) == .insufficientSpace)
        #expect(ScreenClipWriter.storageFailure(freeBytes: reserve - 1) == .insufficientSpace)
        #expect(ScreenClipWriter.storageFailure(freeBytes: reserve) == nil)
    }
}
