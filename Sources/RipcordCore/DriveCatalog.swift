import Foundation

struct DiskSnapshot: Hashable, Sendable {
    let bsdName: String
    let wholeBSDName: String
    let isWhole: Bool
    let mediaUUID: String?
    let deviceGUID: Data?
    let deviceSerial: String?
    let devicePath: String?
    let mediaPath: String?
    let mediaName: String?
    let volumeName: String?
    let volumePath: String?
    let model: String?
    let vendor: String?
    let deviceProtocol: String?
    let capacity: UInt64?
    let isInternal: Bool
    let isNetwork: Bool
}

enum DriveCatalog {
    static func build(from snapshots: [DiskSnapshot]) -> [Drive] {
        // APFS exposes both the outer physical media (for example disk4) and a
        // synthesized container (disk5) as whole disks. They share the same I/O
        // Registry device path, so group on that physical path to show one row
        // and issue one eject operation per actual device.
        let groups = Dictionary(grouping: snapshots, by: physicalGroupKey)

        return groups.compactMap { _, members in
            guard
                let whole = members.filter(\.isWhole).max(by: {
                    ($0.capacity ?? 0) < ($1.capacity ?? 0)
                })
            else { return nil }

            let allVolumeNames = members.compactMap(\.volumeName).map(trimmed).filter { !$0.isEmpty }
            let volumeNames = members.filter { $0.volumePath != nil }.compactMap(\.volumeName)
                .map(trimmed)
                .filter { !$0.isEmpty }
                .uniqued()
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let paths = members.compactMap(\.volumePath)
            let ejectionBSDName = ejectionTarget(in: members, physicalWhole: whole)
            let targetVolumeNames =
                members
                .filter { !$0.isWhole && $0.wholeBSDName == ejectionBSDName }
                .compactMap(\.volumeName)
                .map(trimmed)
                .filter { !$0.isEmpty }
                .uniqued()
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let protocolName = whole.deviceProtocol?.lowercased() ?? ""
            let devicePath = whole.devicePath?.lowercased() ?? ""
            let mediaPath = whole.mediaPath?.lowercased() ?? ""
            let isDiskImage =
                protocolName.contains("disk image") || devicePath.contains("diskimages")
                || mediaPath.contains("diskimages")

            // Virtual disk images and simulator runtimes are volumes, not
            // physical drives the user can detach from the computer.
            guard !isDiskImage else { return nil }

            var reasons: Set<DriveIneligibilityReason> = []
            if members.contains(where: \.isInternal) { reasons.insert(.internalDrive) }
            if members.contains(where: \.isNetwork) { reasons.insert(.networkVolume) }
            if paths.contains(where: isStartupPath) { reasons.insert(.startupVolume) }
            if paths.contains(where: isSystemPath) { reasons.insert(.systemVolume) }
            if allVolumeNames.contains(where: isRecoveryName) { reasons.insert(.recoveryVolume) }
            if ejectionBSDName == nil { reasons.insert(.ambiguousDiskLayout) }

            let startupName = members.first { snapshot in
                snapshot.volumePath.map(isStartupPath) == true
            }?.volumeName
            let name =
                nonempty(startupName)
                ?? volumeNames.first
                ?? targetVolumeNames.first
                ?? nonempty(whole.mediaName)
                ?? nonempty(whole.model)
                ?? whole.bsdName

            return Drive(
                id: stableID(in: members, representative: whole),
                name: name,
                model: nonempty(whole.model),
                capacity: whole.capacity,
                bsdName: whole.bsdName,
                ejectionBSDName: ejectionBSDName ?? whole.bsdName,
                volumeNames: volumeNames,
                ineligibilityReasons: reasons
            )
        }
        .sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.rawValue < $1.id.rawValue : order == .orderedAscending
        }
    }

    private static func physicalGroupKey(for disk: DiskSnapshot) -> String {
        nonempty(disk.devicePath) ?? "bsd:\(disk.wholeBSDName)"
    }

    /// Finder starts from a mounted leaf and asks Disk Arbitration for its
    /// whole disk. Prefer that exact relationship. When no volume is mounted,
    /// an APFS container remains identifiable as the UUID-bearing whole disk
    /// referenced by its leaves. More than one target is fail-closed.
    private static func ejectionTarget(
        in members: [DiskSnapshot],
        physicalWhole: DiskSnapshot
    ) -> String? {
        let mountedTargets = Set(
            members.lazy.filter { $0.volumePath != nil }.map(\.wholeBSDName)
        )
        if mountedTargets.count == 1 { return mountedTargets.first }
        if mountedTargets.count > 1 { return nil }

        // An unmounted APFS leaf still records the synthesized whole disk that
        // owns it. This is the ordinary device-node relationship and is more
        // reliable than metadata such as a container UUID, which some external
        // NVMe bridges omit after safe removal.
        let referencedNonPhysicalWholes = Set(
            members.lazy
                .filter { !$0.isWhole && $0.wholeBSDName != physicalWhole.bsdName }
                .map(\.wholeBSDName)
        )
        if referencedNonPhysicalWholes.count == 1 { return referencedNonPhysicalWholes.first }
        if referencedNonPhysicalWholes.count > 1 { return nil }

        let uuidBearingWholes = Set(
            members.lazy
                .filter { $0.isWhole && $0.mediaUUID != nil && $0.bsdName != physicalWhole.bsdName }
                .map(\.bsdName)
        )
        if uuidBearingWholes.count == 1 { return uuidBearingWholes.first }
        if uuidBearingWholes.count > 1 { return nil }
        return physicalWhole.bsdName
    }

    private static func stableID(in members: [DiskSnapshot], representative disk: DiskSnapshot) -> DriveID {
        if let guid = members.compactMap(\.deviceGUID).first(where: { !$0.isEmpty }) {
            return DriveID(rawValue: "guid:" + guid.map { String(format: "%02x", $0) }.joined())
        }
        if let serial = members.compactMap(\.deviceSerial).compactMap(nonempty).sorted().first {
            return DriveID(rawValue: "serial:" + serial.lowercased())
        }
        if let uuid = members.compactMap(\.mediaUUID).compactMap(nonempty).sorted().first {
            return DriveID(rawValue: "media-uuid:" + uuid.lowercased())
        }

        // Device path describes the physical attachment in I/O Registry and does
        // not contain the transient BSD assignment. Vendor and model add evidence
        // when metadata is sparse.
        let fingerprint = [disk.devicePath, disk.vendor, disk.model]
            .compactMap(nonempty)
            .joined(separator: "|")
        return DriveID(rawValue: "device:" + fingerprint)
    }

    private static func isStartupPath(_ path: String) -> Bool {
        URL(fileURLWithPath: path).standardizedFileURL.path == "/"
    }

    private static func isSystemPath(_ path: String) -> Bool {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        return normalized == "/" || normalized.hasPrefix("/System/Volumes/")
    }

    private static func isRecoveryName(_ name: String) -> Bool {
        name.localizedCaseInsensitiveContains("recovery")
            || name.localizedCaseInsensitiveContains("preboot")
            || name.localizedCaseInsensitiveCompare("vm") == .orderedSame
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value else { return nil }
        let result = trimmed(value)
        return result.isEmpty ? nil : result
    }
}

private extension Sequence where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }
}
