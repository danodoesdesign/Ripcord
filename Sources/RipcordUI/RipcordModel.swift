import AppKit
import BarKit
import Foundation
import Observation
import RipcordCore

public enum RipcordActivity: MenuActivity {
    case refreshing
    case ejecting(Int)

    public var statusText: String? {
        switch self {
        case .refreshing: "Refreshing"
        case .ejecting(let count): count == 1 ? "Ejecting drive" : "Ejecting \(count) drives"
        }
    }
}

/// A narrow seam over Core's actor so previews and UI tests never touch disks.
public protocol DriveBatchEjecting: Sendable {
    func eject(_ drives: [Drive]) async -> BatchEjectionResult
}

extension BatchEjector: DriveBatchEjecting {}

@Observable
@MainActor
public final class RipcordModel: MenuBarAppModel {
    public static let shared = RipcordModel()

    private static let statusSymbols = MenuBarStatusSymbols(
        idle: .name("eject"),
        working: .name("arrow.triangle.2.circlepath"),
        success: .name("checkmark.circle.fill"),
        failure: .name("exclamationmark.triangle.fill")
    )

    public let identity: AppIdentity
    public let presence: MenuBarPresence
    public let loginItem: LoginItemController
    public let gate: OperationGate<RipcordActivity>
    public let menuBarStatus: MenuBarStatusController

    public let presetMenuBarSymbols = [
        "eject",
        "eject.fill",
        "externaldrive",
        "externaldrive.fill",
        "arrow.up.circle",
    ]

    public private(set) var drives: [Drive]
    public private(set) var hasLoaded: Bool
    public private(set) var lastBatch: BatchEjectionResult?
    public private(set) var loadProblem: String?
    public private(set) var menuBarSymbol: MenuBarSymbol
    public var optionClickEjects: Bool {
        get { defaults.bool(forKey: RipcordKey.optionClickEjects.rawValue) }
        set { defaults.set(newValue, forKey: RipcordKey.optionClickEjects.rawValue) }
    }

    private let defaults: UserDefaults
    private let discovery: any DriveDiscovering
    private let batchEjector: any DriveBatchEjecting
    private var includedDriveIDs: Set<DriveID>

    public var statusSymbol: MenuBarSymbol {
        menuBarStatus.phase == .idle ? menuBarSymbol : menuBarStatus.symbol
    }
    public var statusSymbolShowsActivity: Bool { menuBarStatus.isWorking }

    public var statusText: String {
        if let loadProblem { return loadProblem }
        if menuBarStatus.phase == .failure {
            return failureStatusText
        }
        if menuBarStatus.phase == .success, let result = lastBatch {
            return result.ejectedCount == 1 ? "1 drive ejected" : "\(result.ejectedCount) drives ejected"
        }
        guard hasLoaded else { return "Looking for drives…" }
        let ready = selectedDrives.count
        if ready > 0 { return ready == 1 ? "1 drive selected" : "\(ready) drives selected" }
        return drives.isEmpty ? "No drives detected" : "No drives selected"
    }

    public var isConnected: Bool {
        drives.contains(where: \.isEligibleForEjection)
    }

    public var selectedDrives: [Drive] {
        drives.filter { includedDriveIDs.contains($0.id) && $0.isEligibleForEjection }
    }

    public var ejectableDrives: [Drive] { drives.filter(\.isEligibleForEjection) }

    public var batchSummary: String? {
        guard let result = lastBatch, !result.results.isEmpty else { return nil }
        let ejected = result.ejectedCount
        let failed = result.failedCount
        if failed == 0 { return ejected == 1 ? "1 drive ejected." : "\(ejected) drives ejected." }
        if let detail = firstFailureDetail { return detail }
        return "\(failed) could not be ejected."
    }

    public init(
        defaults: UserDefaults = .standard,
        loginItem: any LoginItemManaging = SMAppServiceLoginItem(),
        discovery: any DriveDiscovering = DiskArbitrationDriveDiscovery(),
        operatorService: any PhysicalDriveOperating = DiskArbitrationDriveOperator(),
        clock: any Clock<Duration> = ContinuousClock(),
        initialDrives: [Drive] = [],
        initiallyLoaded: Bool = false
    ) {
        let identity = AppIdentity(name: "Ripcord", bundleIdentifier: "org.example.review.Ripcord")
        self.identity = identity
        self.defaults = defaults
        self.discovery = discovery
        batchEjector = BatchEjector(operatorService: operatorService)
        drives = initialDrives
        hasLoaded = initiallyLoaded
        includedDriveIDs = Self.readIncludedIDs(from: defaults)
        menuBarSymbol = Self.readMenuBarSymbol(from: defaults)

        let preferences = Preferences(defaults: defaults)
        presence = MenuBarPresence(
            preferences: preferences,
            key: RipcordKey.showOnlyWhileConnected,
            identity: identity
        )
        self.loginItem = LoginItemController(loginItem: loginItem, identity: identity)
        gate = OperationGate(clock: clock)
        menuBarStatus = MenuBarStatusController(
            symbols: Self.statusSymbols,
            confirmationDwell: .seconds(2),
            clock: clock
        )
        presence.isConnected = initialDrives.contains(where: \.isEligibleForEjection)
    }

    /// Test/preview initializer that can replace the complete batch operation.
    public init(
        defaults: UserDefaults,
        loginItem: any LoginItemManaging,
        discovery: any DriveDiscovering,
        batchEjector: any DriveBatchEjecting,
        clock: any Clock<Duration> = ContinuousClock(),
        initialDrives: [Drive] = [],
        initiallyLoaded: Bool = false
    ) {
        let identity = AppIdentity(name: "Ripcord", bundleIdentifier: "org.example.review.Ripcord")
        self.identity = identity
        self.defaults = defaults
        self.discovery = discovery
        self.batchEjector = batchEjector
        drives = initialDrives
        hasLoaded = initiallyLoaded
        includedDriveIDs = Self.readIncludedIDs(from: defaults)
        menuBarSymbol = Self.readMenuBarSymbol(from: defaults)

        let preferences = Preferences(defaults: defaults)
        presence = MenuBarPresence(
            preferences: preferences,
            key: RipcordKey.showOnlyWhileConnected,
            identity: identity
        )
        self.loginItem = LoginItemController(loginItem: loginItem, identity: identity)
        gate = OperationGate(clock: clock)
        menuBarStatus = MenuBarStatusController(
            symbols: Self.statusSymbols,
            confirmationDwell: .seconds(2),
            clock: clock
        )
        presence.isConnected = initialDrives.contains(where: \.isEligibleForEjection)
    }

    public func start() async {
        migrateLaunchAtLoginIfNeeded()
        await refreshDrives()
    }
    public func stop() {}

    public func refresh() {
        Task { await refreshDrives() }
    }

    public func refreshDrives() async {
        await gate.perform(.refreshing) { _ = await loadDrives() }
    }

    /// Called on every menu appearance. Keep the refresh and optional eject in
    /// the same gate so an old snapshot can never be used by the shortcut.
    public func menuOpened(optionPressed: Bool) {
        let shouldEject = optionPressed && optionClickEjects
        Task { await refreshForMenu(ejectAfterRefresh: shouldEject) }
    }

    public func refreshForMenu(ejectAfterRefresh: Bool) async {
        await gate.perform(.refreshing) {
            guard await loadDrives(), ejectAfterRefresh else { return }
            let selected = selectedDrives
            guard !selected.isEmpty else { return }
            await performEjection(selected)
        }
    }

    private func loadDrives() async -> Bool {
        do {
            drives = try await discovery.attachedDrives()
            loadProblem = nil
            lastBatch = nil
            removeIneligibleSelections()
            presence.isConnected = isConnected
            hasLoaded = true
            return true
        } catch {
            loadProblem = error.localizedDescription
            hasLoaded = true
            return false
        }
    }

    public func isIncluded(_ drive: Drive) -> Bool {
        drive.isEligibleForEjection && includedDriveIDs.contains(drive.id)
    }

    public func setIncluded(_ included: Bool, for drive: Drive) {
        guard drive.isEligibleForEjection else {
            includedDriveIDs.remove(drive.id)
            persistIncludedIDs()
            return
        }
        if included { includedDriveIDs.insert(drive.id) } else { includedDriveIDs.remove(drive.id) }
        lastBatch = nil
        persistIncludedIDs()
    }

    @discardableResult
    public func setMenuBarSymbol(from input: String) -> Bool {
        guard let symbol = MenuBarSymbol(userInput: input) else { return false }
        menuBarSymbol = symbol
        defaults.set(symbol.encoded, forKey: RipcordKey.menuBarSymbol.rawValue)
        return true
    }

    public func ejectSelected() {
        Task { await ejectSelectedNow() }
    }

    public func ejectSelectedNow() async {
        let selected = selectedDrives
        guard !selected.isEmpty else { return }
        await gate.perform(.ejecting(selected.count), queued: false) {
            await performEjection(selected)
        }
    }

    private func performEjection(_ selected: [Drive]) async {
        let statusOperation = menuBarStatus.begin()
        let result = await batchEjector.eject(selected)
        lastBatch = result
        menuBarStatus.finish(
            result.failedCount == 0 ? .success : .failure,
            operation: statusOperation
        )

        // Successful drives can remain in a Disk Arbitration snapshot for
        // a moment. Refresh now, but suppress those stale rows until the
        // next user refresh (which also clears this batch result).
        let ejectedIDs = Set(
            result.results.compactMap { result in
                result.outcome == .ejected ? result.drive.id : nil
            }
        )
        do {
            drives = try await discovery.attachedDrives().filter { !ejectedIDs.contains($0.id) }
            loadProblem = nil
        } catch {
            drives.removeAll { ejectedIDs.contains($0.id) }
            loadProblem =
                "The drives were processed, but the list could not be refreshed: \(error.localizedDescription)"
        }
        hasLoaded = true
        removeIneligibleSelections()
        presence.isConnected = isConnected
    }

    public func outcome(for drive: Drive) -> DriveEjectionOutcome? {
        lastBatch?.results.first { $0.drive.id == drive.id }?.outcome
    }

    public func showLoadProblemForPreview(_ message: String) {
        hasLoaded = true
        loadProblem = message
    }

    public func showBatchForPreview(_ result: BatchEjectionResult) {
        hasLoaded = true
        lastBatch = result
        let ejectedIDs = Set(
            result.results.compactMap { result in
                result.outcome == .ejected ? result.drive.id : nil
            }
        )
        drives.removeAll { ejectedIDs.contains($0.id) }
        presence.isConnected = isConnected
    }

    public func showMenuBarResultForPreview(_ outcome: MenuBarStatusOutcome) {
        let operation = menuBarStatus.begin()
        menuBarStatus.finish(outcome, operation: operation)
    }

    public func quit() { NSApplication.shared.terminate(nil) }

    private func persistIncludedIDs() {
        let rawValues = includedDriveIDs.map(\.rawValue).sorted()
        if let data = try? JSONEncoder().encode(rawValues) {
            defaults.set(data, forKey: RipcordKey.includedDriveIDs.rawValue)
        }
    }

    private func migrateLaunchAtLoginIfNeeded() {
        let key = RipcordKey.migrationLaunchAtLoginEnabled.rawValue
        guard defaults.bool(forKey: key) else { return }
        loginItem.setEnabled(true)
        if loginItem.isEnabled { defaults.removeObject(forKey: key) }
    }

    private func removeIneligibleSelections() {
        let ineligibleIDs = Set(drives.lazy.filter { !$0.isEligibleForEjection }.map(\.id))
        let oldIDs = includedDriveIDs
        includedDriveIDs.subtract(ineligibleIDs)
        if includedDriveIDs != oldIDs { persistIncludedIDs() }
    }

    private var failureStatusText: String {
        guard let result = lastBatch else { return "Could not eject" }
        return result.failedCount == 1
            ? "1 drive could not be ejected"
            : "\(result.failedCount) drives could not be ejected"
    }

    private var firstFailureDetail: String? {
        guard
            let failed = lastBatch?.results.first(where: { result in
                switch result.outcome {
                case .preparationFailed, .unmountFailed, .ejectFailed: true
                case .ejected, .skipped: false
                }
            })
        else { return nil }

        switch failed.outcome {
        case .preparationFailed(let error):
            return "\(failed.drive.name) could not be prepared for ejection: \(error.localizedDescription)"
        case .unmountFailed(let error):
            return "\(failed.drive.name) could not be unmounted: \(error.localizedDescription)"
        case .ejectFailed(let error):
            return "\(failed.drive.name) could not be ejected after unmounting: \(error.localizedDescription)"
        case .ejected, .skipped:
            return nil
        }
    }

    private static func readIncludedIDs(from defaults: UserDefaults) -> Set<DriveID> {
        guard
            let data = defaults.data(forKey: RipcordKey.includedDriveIDs.rawValue),
            let rawValues = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return Set(rawValues.map { DriveID(rawValue: $0) })
    }

    private static func readMenuBarSymbol(from defaults: UserDefaults) -> MenuBarSymbol {
        defaults.string(forKey: RipcordKey.menuBarSymbol.rawValue)
            .flatMap(MenuBarSymbol.init(encoded:)) ?? .name("eject")
    }
}
