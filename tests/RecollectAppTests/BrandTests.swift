import AppKit
import Foundation
import SwiftUI
import Testing
@testable import RecollectApp

@MainActor
struct BrandTests {
    @Test func suppliedArtworkAndTemplateDecodeFromTheRuntimeBundle() throws {
        for name in ["LockupLight", "LockupDark", "VerticalLight", "VerticalDark", "AppIconMaster"] {
            let image = BrandAssets.image(name)
            #expect(image.isValid)
            #expect(image.representations.contains { $0.pixelsWide >= 1000 })
        }
        #expect(BrandAssets.menuGlyph.isTemplate)
        #expect(BrandAssets.menuGlyph.size == NSSize(width: 18, height: 18))
    }

    @Test func actionAndStateColorsRemainReadableAcrossSystemAppearances() throws {
        let appearances: [NSAppearance.Name] = [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]
        for name in appearances {
            let appearance = try #require(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                #expect(ratio(BrandPalette.ink, BrandPalette.recallLime) >= 4.5)
                #expect(ratio(BrandPalette.actionOutline, BrandPalette.canvas) >= 3)
                for background in [BrandPalette.canvas, BrandPalette.surface, BrandPalette.sidebar, BrandPalette.selection] {
                    #expect(ratio(Color(nsColor: .labelColor), background) >= 4.5)
                    #expect(ratio(BrandPalette.secondaryText, background) >= 4.5)
                }
                for state in [BrandPalette.recording, BrandPalette.warning, BrandPalette.information, BrandPalette.verified] {
                    #expect(ratio(state, BrandPalette.surface) >= 4.5)
                }
            }
        }
    }

    private func ratio(_ a: Color, _ b: Color) -> Double {
        func luminance(_ color: NSColor) -> Double {
            let values = [color.redComponent, color.greenComponent, color.blueComponent].map { component -> Double in
                let x = Double(component)
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return values[0] * 0.2126 + values[1] * 0.7152 + values[2] * 0.0722
        }
        let foreground = NSColor(a).usingColorSpace(.sRGB)!
        let background = NSColor(b).usingColorSpace(.sRGB)!
        let alpha = foreground.alphaComponent
        let rendered = NSColor(srgbRed: foreground.redComponent * alpha + background.redComponent * (1 - alpha),
            green: foreground.greenComponent * alpha + background.greenComponent * (1 - alpha),
            blue: foreground.blueComponent * alpha + background.blueComponent * (1 - alpha), alpha: 1)
        let x = luminance(rendered), y = luminance(background)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
