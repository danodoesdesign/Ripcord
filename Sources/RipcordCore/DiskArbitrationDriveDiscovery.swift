import DiskArbitration
import Foundation
import IOKit

/// One-shot discovery using Disk Arbitration's appeared callback. Registering the
/// callback supplies the session's existing disks as well as newly appeared ones.
public struct DiskArbitrationDriveDiscovery: DriveDiscovering {
    private let collectionWindow: Duration

    public init(collectionWindow: Duration = .milliseconds(250)) {
        self.collectionWindow = collectionWindow
    }

    public func attachedDrives() async throws -> [Drive] {
        let window = collectionWindow
        return try await Task.detached(priority: .userInitiated) {
            try collectDiskSnapshots(for: window)
        }.value
    }
}

private final class SnapshotCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [DiskSnapshot] = []

    func append(_ snapshot: DiskSnapshot) {
        lock.withLock { storage.append(snapshot) }
    }

    var snapshots: [DiskSnapshot] {
        lock.withLock { storage }
    }
}

private func collectDiskSnapshots(for window: Duration) throws -> [Drive] {
    guard let session = DASessionCreate(kCFAllocatorDefault) else {
        throw DriveOperationError(message: "Could not create a Disk Arbitration discovery session.")
    }
    let collector = SnapshotCollector()
    let context = Unmanaged.passUnretained(collector).toOpaque()
    guard let runLoop = CFRunLoopGetCurrent(), let mode = CFRunLoopMode.defaultMode else {
        throw DriveOperationError(message: "Could not start the drive discovery run loop.")
    }

    DARegisterDiskAppearedCallback(session, nil, diskAppeared, context)
    DASessionScheduleWithRunLoop(session, runLoop, mode.rawValue)

    let seconds = max(
        0.05,
        Double(window.components.seconds)
            + Double(window.components.attoseconds) / 1_000_000_000_000_000_000)
    CFRunLoopRunInMode(mode, seconds, false)

    DASessionUnscheduleFromRunLoop(session, runLoop, mode.rawValue)
    DAUnregisterCallback(
        session, unsafeBitCast(diskAppeared as DADiskAppearedCallback, to: UnsafeMutableRawPointer.self), context)
    return DriveCatalog.build(from: collector.snapshots)
}

private let diskAppeared: DADiskAppearedCallback = { disk, context in
    guard let context, let snapshot = snapshot(of: disk) else { return }
    Unmanaged<SnapshotCollector>.fromOpaque(context).takeUnretainedValue().append(snapshot)
}

private func snapshot(of disk: DADisk) -> DiskSnapshot? {
    guard
        let bsdPointer = DADiskGetBSDName(disk),
        let description = DADiskCopyDescription(disk) as? [CFString: Any]
    else { return nil }

    let bsdName = String(cString: bsdPointer)
    let wholeDisk = DADiskCopyWholeDisk(disk)
    let wholeBSDName = wholeDisk.flatMap(DADiskGetBSDName).map(String.init(cString:)) ?? bsdName
    let uuid =
        description[kDADiskDescriptionMediaUUIDKey] as? UUID
        ?? description[kDADiskDescriptionVolumeUUIDKey] as? UUID
    let volumeURL = description[kDADiskDescriptionVolumePathKey] as? URL
    let deviceSerial = hardwareSerial(of: disk)

    return DiskSnapshot(
        bsdName: bsdName,
        wholeBSDName: wholeBSDName,
        isWhole: boolean(description, kDADiskDescriptionMediaWholeKey),
        mediaUUID: uuid?.uuidString,
        deviceGUID: description[kDADiskDescriptionDeviceGUIDKey] as? Data,
        deviceSerial: deviceSerial,
        devicePath: description[kDADiskDescriptionDevicePathKey] as? String,
        mediaPath: description[kDADiskDescriptionMediaPathKey] as? String,
        mediaName: description[kDADiskDescriptionMediaNameKey] as? String,
        volumeName: description[kDADiskDescriptionVolumeNameKey] as? String,
        volumePath: volumeURL?.path,
        model: description[kDADiskDescriptionDeviceModelKey] as? String,
        vendor: description[kDADiskDescriptionDeviceVendorKey] as? String,
        deviceProtocol: description[kDADiskDescriptionDeviceProtocolKey] as? String,
        capacity: (description[kDADiskDescriptionMediaSizeKey] as? NSNumber)?.uint64Value,
        isInternal: boolean(description, kDADiskDescriptionDeviceInternalKey),
        isNetwork: boolean(description, kDADiskDescriptionVolumeNetworkKey)
    )
}

private func hardwareSerial(of disk: DADisk) -> String? {
    let media = DADiskCopyIOMedia(disk)
    guard media != IO_OBJECT_NULL else { return nil }
    defer { IOObjectRelease(media) }

    let keys = ["USB Serial Number", "kUSBSerialNumberString", "Serial Number", "SerialNumber"]
    let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
    for key in keys {
        guard
            let value = IORegistryEntrySearchCFProperty(
                media, kIOServicePlane, key as CFString, kCFAllocatorDefault, options)
        else { continue }
        if let serial = value as? String {
            let trimmed = serial.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let data = value as? Data, !data.isEmpty {
            return data.map { String(format: "%02x", $0) }.joined()
        }
    }
    return nil
}

private func boolean(_ dictionary: [CFString: Any], _ key: CFString) -> Bool {
    (dictionary[key] as? NSNumber)?.boolValue ?? false
}
