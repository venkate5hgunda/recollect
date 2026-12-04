import SwiftUI

struct AboutView: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                BrandLockup().padding(32)
                Text("Capture everything. Recall anything.").font(.title3.weight(.medium))
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0")")
                    .foregroundStyle(BrandPalette.secondaryText)
                Divider().padding(.vertical, 8)
                Text("A local-first, native macOS application for authorized capture and evidence-backed recall.")
                    .multilineTextAlignment(.center)
                BrandNotice(text: "Development build · microphone-only capture. Screen/remote audio, inference and integrations are not available.")
                VStack(alignment: .leading, spacing: 12) {
                    Text("License & credits").font(.headline)
                    Text("Copyright © 2026 Venkatesh Gunda. Recollect is free software under the GNU Affero General Public License, version 3 only (AGPL-3.0-only). You may redistribute and modify it under that license. This program comes with no warranty, to the extent permitted by applicable law.")
                    Text("GRDB and Mermaid retain their MIT notices. The supplied wordmark contains Montserrat Bold outlines; the Montserrat SIL Open Font License is bundled with the brand assets. Full licenses and notices are included in the application’s Resources folder.")
                        .foregroundStyle(BrandPalette.secondaryText)
                    HStack(spacing: 16) {
                        Link("Source code", destination: URL(string: "https://github.com/venkate5hgunda/recollect")!)
                            .foregroundStyle(BrandPalette.information)
                        Link("License terms", destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!)
                            .foregroundStyle(BrandPalette.information)
                    }
                }.font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.padding(24).frame(maxWidth: .infinity)
        }
        .background(BrandPalette.canvas).tint(BrandPalette.information)
        .frame(minWidth: 500, minHeight: 600)
    }
}
