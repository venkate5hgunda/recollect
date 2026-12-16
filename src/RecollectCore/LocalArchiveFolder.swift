import Foundation

/// The exact directory approved for manual source-package mirroring on this Mac.
public struct LocalArchiveFolder: Codable, Equatable, Sendable {
    public let path: String
    let device: Int32
    let inode: UInt64
}
