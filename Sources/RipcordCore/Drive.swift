import Foundation

/// A persistent identity for a physical drive.
///
/// Disk Arbitration BSD names (for example `disk4`) are deliberately not used:
/// macOS can assign a different BSD name after every attachment.
public struct DriveID: RawRepresentable, Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }
}

public enum DriveIneligibilityReason: String, CaseIterable, Codable, Hashable, Sendable {
    case internalDrive
    case startupVolume
    case networkVolume
    case diskImage
    case systemVolume
    case recoveryVolume
    case ambiguousDiskLayout
}

/// One attached physical drive, including drives which are intentionally unsafe
/// to include in an Ripcord batch.
public struct Drive: Identifiable, Hashable, Sendable {
    public let id: DriveID
    public let name: String
    public let model: String?
    public let capacity: UInt64?
    /// The outer physical device used for display and diagnostics. It is not identity.
    public let bsdName: String
    /// The whole disk obtained from a mounted leaf with `DADiskCopyWholeDisk`.
    /// For APFS this is usually the synthesized container rather than `bsdName`.
    public let ejectionBSDName: String
    public let volumeNames: [String]
    public let ineligibilityReasons: Set<DriveIneligibilityReason>

    public init(
        id: DriveID,
        name: String,
        model: String? = nil,
        capacity: UInt64? = nil,
        bsdName: String,
        ejectionBSDName: String? = nil,
        volumeNames: [String] = [],
        ineligibilityReasons: Set<DriveIneligibilityReason> = []
    ) {
        self.id = id
        self.name = name
        self.model = model
        self.capacity = capacity
        self.bsdName = bsdName
        self.ejectionBSDName = ejectionBSDName ?? bsdName
        self.volumeNames = volumeNames
        self.ineligibilityReasons = ineligibilityReasons
    }

    public var isEligibleForEjection: Bool { ineligibilityReasons.isEmpty }
}

public protocol DriveDiscovering: Sendable {
    /// Returns every attached local physical drive. Safety filtering is expressed
    /// on each `Drive`; callers must not hide ineligible drives from Settings.
    func attachedDrives() async throws -> [Drive]
}

public struct FakeDriveDiscovery: DriveDiscovering {
    public var drives: [Drive]

    public init(drives: [Drive]) {
        self.drives = drives
    }

    public func attachedDrives() async throws -> [Drive] { drives }
}
