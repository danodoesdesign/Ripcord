import AppKit
import BarKit
import RipcordCore
import SwiftUI

public struct MenuContentView: View {
    private let model: RipcordModel
    private let settingsInitiallyExpanded: Bool

    public init(model: RipcordModel, settingsInitiallyExpanded: Bool = false) {
        self.model = model
        self.settingsInitiallyExpanded = settingsInitiallyExpanded
    }

    public var body: some View {
        MenuPanel {
            MenuHeaderView(
                title: model.identity.name,
                status: model.statusText,
                isError: model.loadProblem != nil || model.menuBarStatus.phase == .failure,
                isBusy: model.gate.isWorking,
                busyText: model.gate.activity?.statusText,
                busyAccessibilityLabel: model.gate.activity?.statusText ?? "Updating drives"
            )
        } hero: {
        } sections: {
            VStack(alignment: .leading, spacing: MenuTheme.Metrics.labelSpacing) {
                MenuActionRow(
                    "Eject",
                    systemImage: "eject.fill",
                    insetToMatchStack: false,
                    action: model.ejectSelected
                )
                .disabled(model.selectedDrives.isEmpty || model.gate.isWorking)
                .accessibilityHint(ejectAccessibilityHint)

                if let summary = visibleBatchSummary {
                    MenuNote(summary, style: model.menuBarStatus.phase == .failure ? .error : .quiet)
                        .padding(.horizontal, MenuTheme.Metrics.rowHorizontalPadding)
                }
            }

            MenuAccordion(initiallyExpanded: settingsInitiallyExpanded) {
                SettingsStack {
                    DriveSelectionSettings(model: model)
                    SettingRow(
                        title: "Option-click to eject",
                        isOn: Binding(
                            get: { model.optionClickEjects },
                            set: { model.optionClickEjects = $0 }
                        )
                    )
                    .accessibilityHint("Refreshes and ejects selected drives when opening Ripcord with Option held")
                    MenuBarIconPicker(
                        presets: model.presetMenuBarSymbols,
                        current: model.menuBarSymbol,
                        apply: { model.setMenuBarSymbol(from: $0) }
                    )
                    VStack(alignment: .leading, spacing: MenuTheme.Metrics.settingSpacing) {
                        LaunchAtLoginRow(controller: model.loginItem)
                        if let loginError = model.loginItem.lastError {
                            MenuNote(loginError, style: .error)
                        }
                    }
                }
            }
        } footer: {
            MenuFooterView(
                appName: model.identity.name,
                onRefresh: model.refresh,
                onQuit: model.quit
            )
        }
        .onAppear {
            model.menuOpened(optionPressed: NSEvent.modifierFlags.contains(.option))
        }
    }

    private var visibleBatchSummary: String? {
        switch model.menuBarStatus.phase {
        case .success, .failure: model.batchSummary
        case .idle, .working: nil
        }
    }

    private var ejectAccessibilityHint: String {
        if model.gate.isWorking { return "Wait for the current operation to finish" }
        if model.selectedDrives.isEmpty { return "Choose drives in Settings first" }
        return "Safely ejects every selected drive"
    }
}

private struct DriveSelectionSettings: View {
    let model: RipcordModel

    var body: some View {
        VStack(alignment: .leading, spacing: MenuTheme.Metrics.settingSpacing) {
            Text("Drives to eject")
                .font(MenuTheme.Typography.description)
                .foregroundStyle(.secondary)

            if !model.hasLoaded {
                ProgressView("Looking for drives…")
                    .controlSize(.small)
                    .accessibilityLabel("Looking for drives")
            } else if model.ejectableDrives.isEmpty {
                MenuNote("No external drives detected.")
            } else {
                ForEach(model.ejectableDrives) { drive in
                    SettingRow(
                        title: drive.name,
                        isOn: Binding(
                            get: { model.isIncluded(drive) },
                            set: { model.setIncluded($0, for: drive) }
                        )
                    )
                    .accessibilityHint("Includes this drive when you choose Eject")
                }
            }
        }
    }
}

private struct PreviewOperator: PhysicalDriveOperating {
    func safelyEject(_ drive: Drive) async throws {}
}

public enum RipcordPreviewState: String, CaseIterable {
    case drives
    case settings
    case empty
    case loading
    case error
    case busy
    case success
    case partialFailure = "partial-failure"

    public var showsSettings: Bool { self == .settings }
}

private let previewDrives: [Drive] = [
    Drive(
        id: DriveID(rawValue: "sample-external-1"),
        name: "Archive",
        model: "Example drive 1",
        capacity: 4_000_000_000_000,
        bsdName: "disk4",
        volumeNames: ["Archive"]
    ),
    Drive(
        id: DriveID(rawValue: "sample-external-2"),
        name: "Studio SSD",
        model: "Example drive 2",
        capacity: 4_000_000_000_000,
        bsdName: "disk5",
        volumeNames: ["Studio SSD"]
    ),
    Drive(
        id: DriveID(rawValue: "preview:system"),
        name: "Macintosh HD",
        model: "APPLE SSD",
        bsdName: "disk0",
        volumeNames: ["Macintosh HD"],
        ineligibilityReasons: [.internalDrive, .startupVolume, .systemVolume]
    ),
]

extension RipcordModel {
    @MainActor
    public static func preview(_ state: RipcordPreviewState) -> RipcordModel {
        let drives = state == .empty || state == .loading ? [] : previewDrives
        let defaults = UserDefaults(suiteName: "org.example.review.Ripcord.preview.\(UUID().uuidString)")!
        let model = RipcordModel(
            defaults: defaults,
            loginItem: NullLoginItem(),
            discovery: FakeDriveDiscovery(drives: drives),
            operatorService: PreviewOperator(),
            initialDrives: drives,
            initiallyLoaded: state != .loading
        )
        for drive in drives where drive.isEligibleForEjection { model.setIncluded(true, for: drive) }

        switch state {
        case .error:
            model.showLoadProblemForPreview("Could not refresh the drive list.")
        case .busy:
            model.gate.assumeBusy(.ejecting(2))
            model.menuBarStatus.begin()
        case .success:
            model.showBatchForPreview(
                BatchEjectionResult(
                    results: previewDrives.prefix(2).map {
                        DriveEjectionResult(drive: $0, outcome: .ejected)
                    }
                )
            )
            model.showMenuBarResultForPreview(.success)
        case .partialFailure:
            model.showBatchForPreview(
                BatchEjectionResult(
                    results: [
                        DriveEjectionResult(drive: previewDrives[0], outcome: .ejected),
                        DriveEjectionResult(
                            drive: previewDrives[1],
                            outcome: .ejectFailed(
                                DriveOperationError(
                                    message: "The device is busy.",
                                    status: 0x10,
                                    stage: .eject
                                )
                            )
                        ),
                    ]
                )
            )
            model.showMenuBarResultForPreview(.failure)
        case .drives, .settings, .empty, .loading:
            break
        }
        return model
    }
}

#Preview("Drives") {
    MenuContentView(model: .preview(.drives))
        .padding()
}

#Preview("Settings") {
    MenuContentView(model: .preview(.settings), settingsInitiallyExpanded: true)
        .padding()
}

#Preview("Empty") {
    MenuContentView(model: .preview(.empty))
        .padding()
}

#Preview("Loading") {
    MenuContentView(model: .preview(.loading))
        .padding()
}

#Preview("Error") {
    MenuContentView(model: .preview(.error))
        .padding()
}

#Preview("Busy") {
    MenuContentView(model: .preview(.busy))
        .padding()
}

#Preview("Success") {
    MenuContentView(model: .preview(.success))
        .padding()
}

#Preview("Partial failure") {
    MenuContentView(model: .preview(.partialFailure))
        .padding()
}
