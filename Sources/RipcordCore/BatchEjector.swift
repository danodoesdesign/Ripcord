import Foundation

public struct DriveOperationError: Error, Hashable, Sendable, LocalizedError {
    public enum Stage: Hashable, Sendable {
        case preparation
        case unmount
        case eject
    }

    public let message: String
    public let status: Int32?
    public let stage: Stage

    public init(message: String, status: Int32? = nil, stage: Stage = .preparation) {
        self.message = message
        self.status = status
        self.stage = stage
    }

    public var errorDescription: String? { message }
}

public protocol PhysicalDriveOperating: Sendable {
    /// Revalidates, unmounts, then immediately ejects one physical disk using
    /// the same Disk Arbitration object. No force option is exposed.
    func safelyEject(_ drive: Drive) async throws
}

public enum DriveEjectionOutcome: Hashable, Sendable {
    case ejected
    case skipped(Set<DriveIneligibilityReason>)
    case preparationFailed(DriveOperationError)
    case unmountFailed(DriveOperationError)
    case ejectFailed(DriveOperationError)
}

public struct DriveEjectionResult: Hashable, Sendable {
    public let drive: Drive
    public let outcome: DriveEjectionOutcome

    public init(drive: Drive, outcome: DriveEjectionOutcome) {
        self.drive = drive
        self.outcome = outcome
    }
}

public struct BatchEjectionResult: Hashable, Sendable {
    public let results: [DriveEjectionResult]

    public init(results: [DriveEjectionResult]) {
        self.results = results
    }

    public var ejectedCount: Int {
        results.count { $0.outcome == .ejected }
    }

    public var failedCount: Int {
        results.count {
            switch $0.outcome {
            case .preparationFailed, .unmountFailed, .ejectFailed: true
            case .ejected, .skipped: false
            }
        }
    }
}

/// Performs one complete unmount-then-eject operation before starting the next.
/// This actor also serialises overlapping batch requests from UI and shortcuts.
public actor BatchEjector {
    private let operatorService: any PhysicalDriveOperating

    public init(operatorService: any PhysicalDriveOperating) {
        self.operatorService = operatorService
    }

    public func eject(_ drives: [Drive]) async -> BatchEjectionResult {
        var seen: Set<DriveID> = []
        var results: [DriveEjectionResult] = []

        for drive in drives where seen.insert(drive.id).inserted {
            guard drive.isEligibleForEjection else {
                results.append(.init(drive: drive, outcome: .skipped(drive.ineligibilityReasons)))
                continue
            }

            do {
                try await operatorService.safelyEject(drive)
                results.append(.init(drive: drive, outcome: .ejected))
            } catch {
                let operationError = operationError(error)
                let outcome: DriveEjectionOutcome =
                    switch operationError.stage {
                    case .preparation: .preparationFailed(operationError)
                    case .unmount: .unmountFailed(operationError)
                    case .eject: .ejectFailed(operationError)
                    }
                results.append(.init(drive: drive, outcome: outcome))
            }
        }

        return BatchEjectionResult(results: results)
    }

    private func operationError(_ error: any Error) -> DriveOperationError {
        if let error = error as? DriveOperationError { return error }
        return DriveOperationError(message: error.localizedDescription)
    }
}
