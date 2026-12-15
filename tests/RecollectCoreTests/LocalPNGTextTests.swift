import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RecollectCore

@Suite(.enabled(if: ProcessInfo.processInfo.environment["RECOLLECT_RUN_VISION_TESTS"] == "1"), .serialized)
struct LocalVisualTextTests {
    @Test func recognizesAHighContrastStillAndRejectsNonImages() throws {
        let context = try #require(CGContext(data: nil, width: 720, height: 160, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 720, height: 160))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 52, nil)
        let title = NSAttributedString(string: "RECOLLECT 2026", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ])
        context.textPosition = CGPoint(x: 40, y: 55)
        CTLineDraw(CTLineCreateWithAttributedString(title), context)
        let image = try #require(context.makeImage())
        let bytes = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, image, nil)
        try #require(CGImageDestinationFinalize(encoder))

        let result = try LocalVisualText.recognizePNG(bytes as Data)
        #expect(result.lines.contains { $0.uppercased().contains("RECOLLECT 2026") })
        #expect(!result.truncated)
        #expect(throws: LocalVisualText.Failure.invalidImage) { try LocalVisualText.recognizePNG(Data([1, 2, 3])) }
    }
}
