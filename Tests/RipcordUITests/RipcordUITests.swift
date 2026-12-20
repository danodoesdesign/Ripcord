import BarKitTestSupport
import Foundation
import RipcordCore
import RipcordUI
import Testing

private let portable = Drive(
    id: DriveID(rawValue: "test:portable"),
    name: "Portable",
    bsdName: "disk8",
    volumeNames: ["Portable"]
)

private let backup = Drive(
    id: DriveID(rawValue: "test:backup"),
    name: "Backup",
    bsdName: "disk9",
    volumeNames: ["Backup"]
)

private let startup = Drive(
    id: DriveID(rawValue: "test:startup"),
    name: "Macintosh HD",
    bsdName: "disk0",
    volumeNames: ["Macintosh HD"],
    ineligibilityReasons: [.internalDrive, .startupVolume, .systemVolume]
)

private actor FakeBatchEjector: DriveBatchEjecting {
    private(set) var received: [[Drive]] = []

    func eject(_ drives: [Drive]) async -> BatchEjectionResult {
        received.append(drives)
        return BatchEjectionResult(
            results: drives.map { DriveEjectionResult(drive: $0, outcome: .ejected) }
        )
    }

    func lastReceived() -> [Drive]? { received.last }
}

private actor BlockingBatchEjector: DriveBatchEjecting {
    private(set) var callCount = 0
    private var startedWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false

    func eject(_ drives: [Drive]) async -> BatchEjectionResult {
        callCount += 1
        let waiters = startedWaiters
        startedWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if !isReleased {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        return BatchEjectionResult(
            results: drives.map { DriveEjectionResult(drive: $0, outcome: .ejected) }
        )
    }

    func waitUntilStarted() async {
        if callCount > 0 { return }
        await withCheckedContinuation { startedWaiters.append($0) }
    }

    func release() {
        isReleased = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

@MainActor
private func makeModel(
    defaults: UserDefaults,
    drives: [Drive],
    batch: FakeBatchEjector = FakeBatchEjector(),
    loginItem: FakeLoginItem = FakeLoginItem()
) -> RipcordModel {
    RipcordModel(
        defaults: defaults,
        loginItem: loginItem,
        discovery: FakeDriveDiscovery(drives: drives),
        batchEjector: batch,
        clock: ImmediateClock()
    )
}

@MainActor
@Test func discoveryKeepsEligibleAndProtectedDrivesVisible() async {
    let model = makeModel(defaults: .isolated(), drives: [portable, startup])

    await model.start()

    #expect(model.drives == [portable, startup])
    #expect(model.hasLoaded)
    #expect(model.isConnected)
}

@MainActor
@Test func idleMenuBarIconUsesOutlinedEjectSymbol() {
    let model = makeModel(defaults: .isolated(), drives: [])

    #expect(model.statusSymbol == .name("eject"))
}

@MainActor
@Test func chosenMenuBarIconPersistsAndRejectsUnknownSymbols() {
    let defaults = UserDefaults.isolated()
    let model = makeModel(defaults: defaults, drives: [])

    #expect(model.setMenuBarSymbol(from: "externaldrive"))
    #expect(model.statusSymbol == .name("externaldrive"))
    #expect(!model.setMenuBarSymbol(from: "definitely.not.a.real.sf.symbol"))
    #expect(model.statusSymbol == .name("externaldrive"))

    let restored = makeModel(defaults: defaults, drives: [])
    #expect(restored.statusSymbol == .name("externaldrive"))
}

@MainActor
@Test func operationFeedbackTemporarilyOverridesChosenIdleIcon() {
    let model = makeModel(defaults: .isolated(), drives: [])
    #expect(model.setMenuBarSymbol(from: "externaldrive"))

    let successOperation = model.menuBarStatus.begin()
    #expect(model.statusSymbol == .name("arrow.triangle.2.circlepath"))
    model.menuBarStatus.finish(.success, operation: successOperation)
    #expect(model.statusSymbol == .name("checkmark.circle.fill"))
    model.menuBarStatus.reset()
    #expect(model.statusSymbol == .name("externaldrive"))

    let failureOperation = model.menuBarStatus.begin()
    model.menuBarStatus.finish(.failure, operation: failureOperation)
    #expect(model.statusSymbol == .name("exclamationmark.triangle.fill"))
    model.menuBarStatus.reset()
    #expect(model.statusSymbol == .name("externaldrive"))
}

@MainActor
@Test func launchAtLoginMigrationRegistersOnce() async {
    let defaults = UserDefaults.isolated()
    defaults.set(true, forKey: RipcordKey.migrationLaunchAtLoginEnabled.rawValue)
    let loginItem = FakeLoginItem()
    let model = makeModel(defaults: defaults, drives: [], loginItem: loginItem)

    await model.start()

    #expect(model.loginItem.isEnabled)
    #expect(loginItem.isEnabled)
    #expect(defaults.object(forKey: RipcordKey.migrationLaunchAtLoginEnabled.rawValue) == nil)
}

@MainActor
@Test func includedDriveIDsPersistAcrossModels() async {
    let defaults = UserDefaults.isolated()
    let first = makeModel(defaults: defaults, drives: [portable, backup])
    await first.start()

    first.setIncluded(true, for: portable)

    let restored = makeModel(defaults: defaults, drives: [portable, backup])
    await restored.start()
    #expect(restored.isIncluded(portable))
    #expect(!restored.isIncluded(backup))
    #expect(restored.selectedDrives == [portable])
}

@MainActor
@Test func protectedDriveCannotBeIncluded() async {
    let model = makeModel(defaults: .isolated(), drives: [startup])
    await model.start()

    model.setIncluded(true, for: startup)

    #expect(!model.isIncluded(startup))
    #expect(model.selectedDrives.isEmpty)
}

@MainActor
@Test func persistedSelectionIsHiddenAndRemovedWhenDriveBecomesProtected() async throws {
    let defaults = UserDefaults.isolated()
    let original = makeModel(defaults: defaults, drives: [portable])
    await original.start()
    original.setIncluded(true, for: portable)

    let nowProtected = Drive(
        id: portable.id,
        name: portable.name,
        bsdName: portable.bsdName,
        volumeNames: portable.volumeNames,
        ineligibilityReasons: [.systemVolume]
    )
    let restored = makeModel(defaults: defaults, drives: [nowProtected])
    await restored.start()

    #expect(!restored.isIncluded(nowProtected))
    let data = try #require(defaults.data(forKey: RipcordKey.includedDriveIDs.rawValue))
    #expect(try JSONDecoder().decode([String].self, from: data).isEmpty)
}

@MainActor
@Test func ejectActionReceivesEverySelectedEligibleDrive() async {
    let batch = FakeBatchEjector()
    let model = makeModel(defaults: .isolated(), drives: [portable, backup, startup], batch: batch)
    await model.start()
    model.setIncluded(true, for: portable)
    model.setIncluded(true, for: backup)
    model.setIncluded(true, for: startup)

    await model.ejectSelectedNow()

    #expect(await batch.lastReceived() == [portable, backup])
    #expect(model.lastBatch?.ejectedCount == 2)
    #expect(model.drives == [startup])
}

@MainActor
@Test func repeatedEjectActionIsDroppedWhileOneIsRunning() async {
    let batch = BlockingBatchEjector()
    let defaults = UserDefaults.isolated()
    let model = RipcordModel(
        defaults: defaults,
        loginItem: FakeLoginItem(),
        discovery: FakeDriveDiscovery(drives: [portable]),
        batchEjector: batch,
        clock: ImmediateClock()
    )
    await model.start()
    model.setIncluded(true, for: portable)

    let first = Task { await model.ejectSelectedNow() }
    await batch.waitUntilStarted()
    await model.ejectSelectedNow()
    #expect(await batch.callCount == 1)

    await batch.release()
    await first.value
    #expect(await batch.callCount == 1)
}

@MainActor
@Test func launchAtLoginControllerUsesInjectedService() {
    let loginItem = FakeLoginItem()
    let model = makeModel(defaults: .isolated(), drives: [], loginItem: loginItem)

    model.loginItem.setEnabled(true)

    #expect(model.loginItem.isEnabled)
    #expect(loginItem.isEnabled)
}

private struct FailingDiscovery: DriveDiscovering {
    func attachedDrives() async throws -> [Drive] { throw CocoaError(.fileReadUnknown) }
}

@MainActor
@Test func menuRefreshEjectsOnlyFreshSavedSelection() async {
    let defaults = UserDefaults.isolated()
    let batch = FakeBatchEjector()
    let model = makeModel(defaults: defaults, drives: [portable, backup, startup], batch: batch)
    model.setIncluded(true, for: portable)
    model.setIncluded(true, for: startup)
    await model.refreshForMenu(ejectAfterRefresh: true)
    #expect(await batch.lastReceived() == [portable])
}

@MainActor
@Test func failedMenuRefreshNeverEjectsStaleSelection() async {
    let batch = FakeBatchEjector()
    let model = RipcordModel(
        defaults: .isolated(), loginItem: FakeLoginItem(),
        discovery: FailingDiscovery(), batchEjector: batch,
        initialDrives: [portable], initiallyLoaded: true)
    model.setIncluded(true, for: portable)
    await model.refreshForMenu(ejectAfterRefresh: true)
    #expect(await batch.lastReceived() == nil)
    #expect(model.loadProblem != nil)
}

@MainActor
@Test func ordinaryMenuRefreshDoesNotEject() async {
    let batch = FakeBatchEjector()
    let model = makeModel(defaults: .isolated(), drives: [portable], batch: batch)
    model.setIncluded(true, for: portable)
    await model.refreshForMenu(ejectAfterRefresh: false)
    #expect(model.selectedDrives == [portable])
    #expect(await batch.lastReceived() == nil)
}
