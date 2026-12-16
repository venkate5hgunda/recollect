import Darwin
import Foundation
import RecollectCore

@main
struct RecollectCLI {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let usage = "Usage: recollect-cli verify-package <source-package-folder>"
        if arguments == ["--help"] || arguments == ["help"] {
            print(usage)
            return
        }
        guard arguments.count == 2, arguments[0] == "verify-package", !arguments[1].isEmpty else {
            writeError(usage)
            exit(EX_USAGE)
        }
        do {
            let package = URL(fileURLWithPath: arguments[1], isDirectory: true)
            let verification = try RecordingLibrary.verifySourcePackage(at: package)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var result = try encoder.encode(verification)
            result.append(0x0a)
            try FileHandle.standardOutput.write(contentsOf: result)
        } catch let error as RecordingLibraryError {
            switch error {
            case .unsupportedManifestVersion:
                writeError("This package uses an unsupported manifest version.")
            default:
                writeError("Source package verification failed. Check the folder and its checksums.")
            }
            exit(EXIT_FAILURE)
        } catch {
            writeError("Source package verification failed.")
            exit(EXIT_FAILURE)
        }
    }

    private static func writeError(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }
}
