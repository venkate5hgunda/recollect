import SwiftUI

@main
struct RecollectApp: App {
    @State private var library = LibraryModel()

    var body: some Scene {
        WindowGroup {
            LibraryView(model: library)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1050, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import Files…") { library.chooseFiles() }
                    .keyboardShortcut("o")
                    .disabled(library.isBusy)
            }
        }
    }
}
