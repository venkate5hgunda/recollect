import RecollectCore
import SwiftUI

struct LibraryStatusPanel: View {
    let isBusy: Bool
    let status: String
    let issues: [LibraryIssue]
    var isChoosingImport = false
    let cancel: () -> Void

    var body: some View {
        if isBusy {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text(isChoosingImport ? "Waiting for selection…" : (status.isEmpty ? "Opening library…" : status))
                Spacer()
                if !isChoosingImport && !status.isEmpty { Button("Cancel", action: cancel) }
            }
            .padding(16).background(BrandPalette.surface)
        } else if let first = issues.first {
            VStack(alignment: .leading, spacing: 8) {
                BrandNotice(text: "\(issues.count) library item(s) need attention", kind: .warning)
                Text(first.message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if issues.count > 1 {
                    DisclosureGroup("Other issues") {
                        ForEach(issues.dropFirst()) { issue in Text(issue.message).textSelection(.enabled) }
                    }
                }
            }
            .font(.callout).padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(BrandPalette.surface)
        }
    }
}

struct LibraryEmptyMessage: View {
    let isFiltered: Bool
    var hasPendingDeletion = false
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: isFiltered ? "magnifyingglass" : "tray")
                .font(.title).accessibilityHidden(true)
            Text(isFiltered ? "No matching files" : (hasPendingDeletion ? "No available recordings" : "No recordings yet")).font(.headline)
            Text(isFiltered ? "Try another filename or change the source or date filters." : (hasPendingDeletion ? "Retry pending local deletions below or import another source." : "Record microphone audio, import, or drop files and folders here to begin."))
                .font(.callout)
        }
        .foregroundStyle(BrandPalette.secondaryText).multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true).padding(20)
    }
}
