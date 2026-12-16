import Foundation
import Observation
import RecollectCore

@MainActor @Observable
final class LocalArchiveDestinations {
    struct Destination: Codable, Equatable, Identifiable {
        let id: UUID
        var revision: UUID
        var name: String
        var folder: LocalArchiveFolder
        var enabled: Bool
    }

    private static let key = "localArchiveDestinations.v1"
    private let defaults: UserDefaults
    private(set) var destinations: [Destination]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        destinations = Self.read(defaults)
    }

    private static func read(_ defaults: UserDefaults) -> [Destination] {
        guard let bytes = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode([Destination].self, from: bytes) else { return [] }
        return saved
    }

    func refresh() {
        let saved = Self.read(defaults)
        if saved != destinations { destinations = saved }
    }

    func current(_ target: Destination, requiresEnabled: Bool = true) -> Bool {
        refresh()
        return (!requiresEnabled || target.enabled) && destinations.contains(target)
    }

    func save(name: String, folder: LocalArchiveFolder, reconnecting previous: Destination?) throws {
        refresh()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(name.utf8.count), name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Error.invalidName
        }
        if let previous {
            guard let index = destinations.firstIndex(of: previous) else { throw Error.changed }
            destinations[index] = Destination(id: previous.id, revision: UUID(), name: name, folder: folder, enabled: previous.enabled)
        } else {
            destinations.append(Destination(id: UUID(), revision: UUID(), name: name, folder: folder, enabled: true))
        }
        persist()
    }

    func setEnabled(_ enabled: Bool, for target: Destination) {
        refresh()
        guard let index = destinations.firstIndex(of: target), target.enabled != enabled else { return }
        destinations[index].enabled = enabled
        destinations[index].revision = UUID()
        persist()
    }

    func remove(_ target: Destination) {
        refresh()
        guard let index = destinations.firstIndex(of: target) else { return }
        destinations.remove(at: index)
        persist()
    }

    private func persist() {
        if let bytes = try? JSONEncoder().encode(destinations) { defaults.set(bytes, forKey: Self.key) }
    }

    enum Error: LocalizedError {
        case changed, invalidName
        var errorDescription: String? {
            switch self {
            case .changed: "This archive destination changed. Review it in Settings and try again."
            case .invalidName: "Enter an archive name of up to 80 UTF-8 bytes on one line."
            }
        }
    }
}
