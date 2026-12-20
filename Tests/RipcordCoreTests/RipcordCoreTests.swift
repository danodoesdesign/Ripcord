import Testing

@testable import RipcordCore

@Suite("Drive catalog")
struct DriveCatalogTests {
    @Test("returns all physical drives and marks unsafe drives ineligible")
    func includesUnsafeDrivesForSettings() {
        let snapshots = [
            snapshot(whole: "disk0", internal: true, model: "APPLE SSD"),
            snapshot(bsd: "disk0s1", whole: "disk0", volume: "Macintosh HD", path: "/"),
            snapshot(whole: "disk4", uuid: "EXTERNAL", model: "Example drive 1"),
            snapshot(bsd: "disk4s1", whole: "disk4", volume: "Backup SSD", path: "/Volumes/Backup SSD"),
            snapshot(whole: "disk8", protocolName: "Disk Image", model: "Virtual Disk"),
        ]

        let drives = DriveCatalog.build(from: snapshots)

        #expect(drives.count == 2)
        let startup = drives.first { $0.bsdName == "disk0" }
        #expect(startup?.ineligibilityReasons.contains(.internalDrive) == true)
        #expect(startup?.ineligibilityReasons.contains(.startupVolume) == true)
        #expect(startup?.ineligibilityReasons.contains(.systemVolume) == true)
        #expect(drives.first { $0.bsdName == "disk4" }?.isEligibleForEjection == true)
        #expect(drives.allSatisfy { $0.bsdName != "disk8" })
    }

    @Test("uses media identity rather than transient BSD name")
    func stableIdentity() {
        let first = DriveCatalog.build(from: [snapshot(whole: "disk4", uuid: "A-B-C")])
        let reattached = DriveCatalog.build(from: [snapshot(whole: "disk9", uuid: "A-B-C")])

        #expect(first.first?.id == reattached.first?.id)
        #expect(first.first?.bsdName != reattached.first?.bsdName)
    }

    @Test("prefers hardware serial identity over attachment path")
    func hardwareSerialIdentity() {
        let first = DriveCatalog.build(from: [
            snapshot(whole: "disk4", serial: "SERIAL-123", devicePath: "IODeviceTree:/port/one")
        ])
        let moved = DriveCatalog.build(from: [
            snapshot(whole: "disk9", serial: "SERIAL-123", devicePath: "IODeviceTree:/port/two")
        ])

        #expect(first.first?.id == DriveID(rawValue: "serial:serial-123"))
        #expect(first.first?.id == moved.first?.id)
    }

    @Test("recognises network and recovery members")
    func memberSafetyEvidence() {
        let drives = DriveCatalog.build(from: [
            snapshot(whole: "disk5"),
            snapshot(bsd: "disk5s2", whole: "disk5", volume: "Recovery", network: true),
        ])

        #expect(drives.first?.ineligibilityReasons == [.networkVolume, .recoveryVolume])
    }

    @Test("collapses APFS physical media and synthesized container")
    func collapsesAPFSContainer() {
        let devicePath = "IODeviceTree:/external/device"
        let drives = DriveCatalog.build(from: [
            snapshot(whole: "disk4", model: "Example drive 1", capacity: 4_000, devicePath: devicePath),
            snapshot(
                bsd: "disk4s1", whole: "disk4", volume: "EFI", model: "Example drive 1",
                capacity: 200, devicePath: devicePath),
            snapshot(
                whole: "disk5", uuid: "CONTAINER", model: "Example drive 1", capacity: 3_900,
                devicePath: devicePath),
            snapshot(
                bsd: "disk5s1", whole: "disk5", volume: "My Drive", path: "/Volumes/My Drive",
                model: "Example drive 1", capacity: 3_900, devicePath: devicePath),
        ])

        #expect(drives.count == 1)
        #expect(drives.first?.bsdName == "disk4")
        #expect(drives.first?.ejectionBSDName == "disk5")
        #expect(drives.first?.name == "My Drive")
        #expect(drives.first?.volumeNames == ["My Drive"])
    }

    @Test("uses the physical whole disk for a mounted non-APFS partition")
    func nonAPFSEjectionTarget() {
        let drives = DriveCatalog.build(from: [
            snapshot(whole: "disk4", model: "Example drive 2"),
            snapshot(
                bsd: "disk4s1", whole: "disk4", volume: "Archive", path: "/Volumes/Archive",
                model: "Example drive 2"),
        ])

        #expect(drives.count == 1)
        #expect(drives.first?.bsdName == "disk4")
        #expect(drives.first?.ejectionBSDName == "disk4")
    }

    @Test("keeps the APFS whole-disk target when its volume is unmounted")
    func unmountedAPFSEjectionTarget() {
        let devicePath = "IODeviceTree:/external/device"
        let drives = DriveCatalog.build(from: [
            snapshot(
                whole: "disk4", model: "Example drive 1", capacity: 1_000,
                devicePath: devicePath),
            snapshot(
                whole: "disk5", model: "Example drive 1",
                capacity: 900, devicePath: devicePath),
            snapshot(
                bsd: "disk5s1", whole: "disk5", volume: "Archive", model: "Example drive 1",
                capacity: 900, devicePath: devicePath),
        ])

        #expect(drives.count == 1)
        #expect(drives.first?.ejectionBSDName == "disk5")
        #expect(drives.first?.name == "Archive")
        #expect(drives.first?.isEligibleForEjection == true)
    }

    @Test("falls back to the hardware label when no volume node has a name")
    func unnamedMediaUsesHardwareName() {
        let drives = DriveCatalog.build(from: [
            snapshot(whole: "disk4", model: "Example drive 1")
        ])

        #expect(drives.first?.name == "Example drive 1")
    }

    @Test("fails closed when one physical device has multiple mounted whole disks")
    func ambiguousEjectionTarget() {
        let devicePath = "IODeviceTree:/external/device"
        let drives = DriveCatalog.build(from: [
            snapshot(whole: "disk4", model: "Example drive 1", devicePath: devicePath),
            snapshot(
                bsd: "disk5s1", whole: "disk5", volume: "One", path: "/Volumes/One",
                devicePath: devicePath),
            snapshot(
                bsd: "disk6s1", whole: "disk6", volume: "Two", path: "/Volumes/Two",
                devicePath: devicePath),
        ])

        #expect(drives.count == 1)
        #expect(drives.first?.ineligibilityReasons.contains(.ambiguousDiskLayout) == true)
        #expect(drives.first?.isEligibleForEjection == false)
    }

    @Test("treats a grouped device as internal when any disk layer is internal")
    func aggregatesInternalSafety() {
        let devicePath = "IODeviceTree:/internal/device"
        let drives = DriveCatalog.build(from: [
            snapshot(
                whole: "disk0", model: "Internal SSD", capacity: 1_000,
                devicePath: devicePath),
            snapshot(
                whole: "disk1", uuid: "CONTAINER", internal: true, model: "Internal SSD",
                capacity: 900, devicePath: devicePath),
            snapshot(
                bsd: "disk1s1", whole: "disk1", volume: "Data", path: "/Volumes/Data",
                model: "Internal SSD", capacity: 900, devicePath: devicePath),
        ])

        #expect(drives.first?.ineligibilityReasons.contains(.internalDrive) == true)
        #expect(drives.first?.isEligibleForEjection == false)
    }
}

@Suite("Batch ejection")
struct BatchEjectorTests {
    @Test("finishes each unmount-then-eject before starting the next drive")
    func sequentialOperations() async {
        let service = RecordingDriveOperator()
        let ejector = BatchEjector(operatorService: service)
        let result = await ejector.eject([drive("one", bsd: "disk4"), drive("two", bsd: "disk5")])

        #expect(await service.events == ["unmount:disk4", "eject:disk4", "unmount:disk5", "eject:disk5"])
        #expect(result.ejectedCount == 2)
        #expect(result.failedCount == 0)
    }

    @Test("skips unsafe drives and continues after a per-drive failure")
    func aggregateFailures() async {
        let service = RecordingDriveOperator(failingUnmounts: ["disk4"])
        let ejector = BatchEjector(operatorService: service)
        let unsafe = drive("startup", bsd: "disk0", reasons: [.internalDrive])
        let result = await ejector.eject([
            unsafe,
            drive("busy", bsd: "disk4"),
            drive("ready", bsd: "disk5"),
        ])

        #expect(await service.events == ["unmount:disk4", "unmount:disk5", "eject:disk5"])
        #expect(result.results.count == 3)
        #expect(result.ejectedCount == 1)
        #expect(result.failedCount == 1)
        #expect(result.results[0].outcome == .skipped([.internalDrive]))
        if case .unmountFailed(let error) = result.results[1].outcome {
            #expect(error.message == "busy")
        } else {
            Issue.record("Expected the second drive to report its unmount failure")
        }
    }

    @Test("reports an eject-stage failure and continues with the next drive")
    func ejectFailureClassification() async {
        let service = RecordingDriveOperator(failingEjects: ["disk4"])
        let ejector = BatchEjector(operatorService: service)
        let result = await ejector.eject([
            drive("refused", bsd: "disk4"),
            drive("ready", bsd: "disk5"),
        ])

        #expect(
            await service.events
                == ["unmount:disk4", "eject:disk4", "unmount:disk5", "eject:disk5"])
        #expect(result.ejectedCount == 1)
        #expect(result.failedCount == 1)
        if case .ejectFailed(let error) = result.results[0].outcome {
            #expect(error.message == "eject refused")
            #expect(error.stage == .eject)
        } else {
            Issue.record("Expected the first drive to report its eject failure")
        }
    }

    @Test("deduplicates the same physical identity")
    func deduplicatesDriveIdentity() async {
        let service = RecordingDriveOperator()
        let ejector = BatchEjector(operatorService: service)
        let same = drive("same", bsd: "disk4")
        let result = await ejector.eject([same, same])

        #expect(result.results.count == 1)
        #expect(await service.events == ["unmount:disk4", "eject:disk4"])
    }

    @Test("passes persistent identity to every operation instead of only a stale BSD name")
    func preservesIdentityForRevalidation() async {
        let service = RecordingDriveOperator()
        let ejector = BatchEjector(operatorService: service)

        _ = await ejector.eject([drive("persistent-id", bsd: "disk4")])

        #expect(await service.identities == ["persistent-id"])
    }
}

private actor RecordingDriveOperator: PhysicalDriveOperating {
    private(set) var events: [String] = []
    private(set) var identities: [String] = []
    let failingUnmounts: Set<String>
    let failingEjects: Set<String>

    init(failingUnmounts: Set<String> = [], failingEjects: Set<String> = []) {
        self.failingUnmounts = failingUnmounts
        self.failingEjects = failingEjects
    }

    func safelyEject(_ drive: Drive) async throws {
        let bsdName = drive.bsdName
        identities.append(drive.id.rawValue)
        events.append("unmount:\(bsdName)")
        if failingUnmounts.contains(bsdName) {
            throw DriveOperationError(message: "busy", stage: .unmount)
        }
        events.append("eject:\(bsdName)")
        if failingEjects.contains(bsdName) {
            throw DriveOperationError(message: "eject refused", stage: .eject)
        }
    }
}

private func drive(
    _ id: String,
    bsd: String,
    reasons: Set<DriveIneligibilityReason> = []
) -> Drive {
    Drive(
        id: DriveID(rawValue: id),
        name: id,
        bsdName: bsd,
        ineligibilityReasons: reasons
    )
}

private func snapshot(
    bsd: String? = nil,
    whole: String,
    uuid: String? = nil,
    serial: String? = nil,
    internal isInternal: Bool = false,
    volume: String? = nil,
    path: String? = nil,
    network: Bool = false,
    protocolName: String? = "USB",
    model: String? = "External Drive",
    capacity: UInt64 = 1_000,
    devicePath: String? = nil
) -> DiskSnapshot {
    DiskSnapshot(
        bsdName: bsd ?? whole,
        wholeBSDName: whole,
        isWhole: bsd == nil,
        mediaUUID: uuid,
        deviceGUID: nil,
        deviceSerial: serial,
        devicePath: devicePath ?? "IODeviceTree:/test/\(whole)",
        mediaPath: nil,
        mediaName: model,
        volumeName: volume,
        volumePath: path,
        model: model,
        vendor: "Test",
        deviceProtocol: protocolName,
        capacity: capacity,
        isInternal: isInternal,
        isNetwork: network
    )
}
