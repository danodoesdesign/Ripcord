import DiskArbitration
import Foundation

/// The production physical-disk operator. It intentionally exposes no force mode.
public struct DiskArbitrationDriveOperator: PhysicalDriveOperating {
    private let discovery: any DriveDiscovering

    public init(discovery: any DriveDiscovering = DiskArbitrationDriveDiscovery()) {
        self.discovery = discovery
    }

    public func safelyEject(_ drive: Drive) async throws {
        let bsdName = try await currentEjectionBSDName(for: drive)
        try await unmountThenEject(bsdName: bsdName)
    }

    /// Resolves the persistent identity immediately before creating the one
    /// Disk Arbitration object used by both callbacks. A stale `diskN` is
    /// never trusted after the selected media disconnects or macOS reassigns it.
    private func currentEjectionBSDName(for expected: Drive) async throws -> String {
        let attached = try await discovery.attachedDrives()
        guard let current = attached.first(where: { $0.id == expected.id }) else {
            throw DriveOperationError(message: "The selected drive is no longer attached.")
        }
        guard current.isEligibleForEjection else {
            throw DriveOperationError(message: "The selected drive is no longer safe to eject.")
        }
        return current.ejectionBSDName
    }

    /// Apple's Disk Arbitration sequence is deliberately one callback chain:
    /// the eject starts from the successful whole-disk unmount callback using
    /// the same session and DADisk. Rediscovering between the two lets APFS or
    /// another client reacquire the disk and produced device-busy failures.
    private func unmountThenEject(bsdName: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            guard let session = DASessionCreate(kCFAllocatorDefault) else {
                continuation.resume(
                    throwing: DriveOperationError(message: "Could not create a Disk Arbitration session."))
                return
            }
            guard
                let disk = bsdName.withCString({
                    DADiskCreateFromBSDName(kCFAllocatorDefault, session, $0)
                })
            else {
                continuation.resume(
                    throwing: DriveOperationError(message: "The drive \(bsdName) is no longer attached."))
                return
            }

            let queue = DispatchQueue(label: "org.example.review.Ripcord.disk-arbitration.safe-eject")
            DASessionSetDispatchQueue(session, queue)
            let completion = ArbitrationCompletion(
                session: session,
                disk: disk,
                continuation: continuation
            )
            DADiskUnmount(
                disk,
                UInt32(kDADiskUnmountOptionWhole),
                unmountCompleted,
                Unmanaged.passRetained(completion).toOpaque()
            )
        }
    }
}

/// Disk Arbitration retains neither the session, disk, nor callback context.
/// This object owns all three across the asynchronous unmount-to-eject chain;
/// its single retained reference is consumed only at a terminal callback.
private final class ArbitrationCompletion: @unchecked Sendable {
    let session: DASession
    let disk: DADisk
    let continuation: CheckedContinuation<Void, any Error>

    init(
        session: DASession,
        disk: DADisk,
        continuation: CheckedContinuation<Void, any Error>
    ) {
        self.session = session
        self.disk = disk
        self.continuation = continuation
    }

    func finish(dissenter: DADissenter?, stage: DriveOperationError.Stage) {
        DASessionSetDispatchQueue(session, nil)
        guard let dissenter else {
            continuation.resume()
            return
        }

        let status = DADissenterGetStatus(dissenter)
        let reason = DADissenterGetStatusString(dissenter) as String?
        let statusHex = String(format: "0x%08X", UInt32(bitPattern: status))
        let action = stage == .unmount ? "unmount" : "eject"
        continuation.resume(
            throwing: DriveOperationError(
                message: reason ?? "Disk Arbitration could not \(action) the drive (\(statusHex)).",
                status: status,
                stage: stage
            ))
    }
}

private let unmountCompleted: DADiskUnmountCallback = { disk, dissenter, context in
    guard let context else { return }
    if let dissenter {
        let completion = Unmanaged<ArbitrationCompletion>.fromOpaque(context).takeRetainedValue()
        completion.finish(dissenter: dissenter, stage: .unmount)
        return
    }

    // Do not rediscover or yield here. Starting eject synchronously with the
    // callback's whole-disk object is the sequence required by Disk Arbitration.
    DADiskEject(disk, UInt32(kDADiskEjectOptionDefault), ejectCompleted, context)
}

private let ejectCompleted: DADiskEjectCallback = { _, dissenter, context in
    guard let context else { return }
    let completion = Unmanaged<ArbitrationCompletion>.fromOpaque(context).takeRetainedValue()
    completion.finish(dissenter: dissenter, stage: .eject)
}
