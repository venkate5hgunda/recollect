import AppKit
import SwiftUI

/// Final Notion brand contract. Lime is an action color, never a selection or health color.
enum BrandPalette {
    static let recallLime = Color(red: 199 / 255, green: 245 / 255, blue: 71 / 255)
    static let ink = Color(red: 23 / 255, green: 32 / 255, blue: 9 / 255)
    static let canvas = adaptive(light: 0xF6F7F9, dark: 0x181A1E, accessible: .windowBackgroundColor)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x22252A, accessible: .controlBackgroundColor)
    static let sidebar = adaptive(light: 0xEEF0F3, dark: 0x202328, accessible: .windowBackgroundColor)
    static let selection = adaptive(light: 0xE9EDF1, dark: 0x333941, accessible: .unemphasizedSelectedContentBackgroundColor)
    static let secondaryText = adaptive(light: 0x626B76, dark: 0xA5ADB8, accessible: .secondaryLabelColor, foreground: true)
    static let information = adaptive(light: 0x5A708A, dark: 0x98A9BF, accessible: .linkColor, foreground: true)
    static let verified = adaptive(light: 0x28745A, dark: 0x79BAA0, accessible: .systemGreen, foreground: true)
    static let recording = semantic(.systemRed)
    static let warning = semantic(.systemOrange)
    static let actionOutline = adaptive(light: 0x708526, dark: 0xC7F547, accessible: .labelColor)
    static let separator = Color(nsColor: .separatorColor)

    // Native semantic hues with readable small-text contrast on the actual neutral surfaces.
    // System orange/red alone can be too light on white; do not use lime to compensate.
    private static func semantic(_ source: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { adjusted(source, appearance: $0) })
    }

    private static func adjusted(_ source: NSColor, appearance: NSAppearance) -> NSColor {
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        var resolved = source
        appearance.performAsCurrentDrawingAppearance {
            resolved = (source.usingColorSpace(.sRGB) ?? source).withAlphaComponent(1)
        }
        let background = dark ? NSColor(srgbRed: 34 / 255, green: 37 / 255, blue: 42 / 255, alpha: 1)
            : NSColor(srgbRed: 236 / 255, green: 236 / 255, blue: 236 / 255, alpha: 1)
        var backgrounds = [background]
        let match = appearance.bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua])
        if match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua {
            appearance.performAsCurrentDrawingAppearance {
                backgrounds += [NSColor.windowBackgroundColor, .controlBackgroundColor, .unemphasizedSelectedContentBackgroundColor]
                    .map { $0.usingColorSpace(.sRGB) ?? $0 }
            }
        }
        let target: NSColor = dark ? .white : .black
        var result = resolved
        for step in 0...100 {
            result = resolved.blended(withFraction: CGFloat(step) / 100, of: target) ?? resolved
            if backgrounds.allSatisfy({ contrast(result, $0) >= 4.5 }) { break }
        }
        return result
    }

    private static func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        func luminance(_ value: NSColor) -> Double {
            guard let color = value.usingColorSpace(.sRGB) else { return 0 }
            let channels = [color.redComponent, color.greenComponent, color.blueComponent].map { channel -> Double in
                let x = Double(channel)
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722
        }
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private static func adaptive(light: UInt32, dark: UInt32, accessible: NSColor, foreground: Bool = false) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua, .aqua, .darkAqua])
            if match == .accessibilityHighContrastAqua || match == .accessibilityHighContrastDarkAqua {
                return foreground ? adjusted(accessible, appearance: appearance) : accessible
            }
            let value = match == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

@MainActor
enum BrandAssets {
    private static var cache: [String: NSImage] = [:]
    static let bundle: Bundle = {
        // SwiftPM's build-path fallback is useful for tests, but must not be required by
        // a relocated .app. Resolve its copied bundle from Contents/Resources first.
        if let resources = Bundle.main.resourceURL,
           let bundled = Bundle(url: resources.appendingPathComponent("Recollect_RecollectApp.bundle")) {
            return bundled
        }
        return Bundle.module
    }()
    static func image(_ name: String, extension ext: String = "png") -> NSImage {
        let key = name + "." + ext
        if let image = cache[key] { return image }
        guard let url = bundle.url(forResource: name, withExtension: ext, subdirectory: "Brand"),
              let image = NSImage(contentsOf: url) else {
            preconditionFailure("Missing bundled Recollect brand asset: \(name).\(ext)")
        }
        cache[key] = image
        return image
    }

    static let menuGlyph: NSImage = {
        let image = Self.image("MenuGlyph", extension: "pdf")
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()
}

struct BrandLockup: View {
    @Environment(\.colorScheme) private var appearance
    var vertical = false

    var body: some View {
        Image(nsImage: BrandAssets.image((vertical ? "Vertical" : "Lockup") + (appearance == .dark ? "Dark" : "Light")))
            .resizable().scaledToFit()
            .frame(width: vertical ? 240 : 400, height: vertical ? 259.2 : 143.75)
            .accessibilityLabel("Recollect")
    }
}

struct BrandPrimaryButton: View {
    let title: String
    var symbol: String? = nil
    var requestsInitialFocus = false
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .buttonStyle(BrandPrimaryStyle(focused: focused))
        .focusable()
        .focused($focused)
        .onAppear { if requestsInitialFocus { focused = true } }
    }
}

private struct BrandPrimaryStyle: ButtonStyle {
    let focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(enabled ? BrandPalette.ink : Color(nsColor: .disabledControlTextColor))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(enabled ? BrandPalette.recallLime : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .fill(BrandPalette.ink.opacity(configuration.isPressed && enabled ? 0.12 : 0))
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(enabled ? BrandPalette.actionOutline : BrandPalette.separator, lineWidth: contrast == .increased ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3)
                        .padding(-4).allowsHitTesting(false)
                }
            }
    }
}

enum NoticeKind {
    case information, warning, verified, critical
    var symbol: String {
        switch self {
        case .information: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .verified: "checkmark.shield"
        case .critical: "exclamationmark.octagon"
        }
    }
    var color: Color {
        switch self {
        case .information: BrandPalette.information
        case .warning: BrandPalette.warning
        case .verified: BrandPalette.verified
        case .critical: BrandPalette.recording
        }
    }
}

struct BrandNotice: View {
    let text: String
    var kind: NoticeKind = .information
    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true).foregroundStyle(.primary)
        } icon: {
            Image(systemName: kind.symbol).foregroundStyle(kind.color)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

struct LibraryWelcome: View {
    let importFiles: () -> Void
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ViewThatFits(in: .horizontal) {
                    BrandLockup()
                    BrandLockup(vertical: true)
                }
                .padding(32)
                Text("Your local library").font(.title2.weight(.semibold))
                Text("Record microphone audio or import a file to begin.")
                    .foregroundStyle(BrandPalette.secondaryText).multilineTextAlignment(.center)
                Button("Import Files…", action: importFiles).buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 32)
        }
        .background(BrandPalette.canvas)
    }
}
