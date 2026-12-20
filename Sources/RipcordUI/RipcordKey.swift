import BarKit

/// The `UserDefaults` keys this app stores. The raw values are an installed
/// contract: renaming one loses the setting for everyone who has the app, so
/// they must never change.
public enum RipcordKey: String, DefaultsKey {
    /// Whether the menu bar item hides while nothing is connected.
    case showOnlyWhileConnected

    /// JSON-encoded stable `DriveID` values included in the one-click action.
    case includedDriveIDs

    /// Opt-in shortcut for refreshing and ejecting on Option-click.
    case optionClickEjects

    /// BarKit's conventional persisted menu-bar symbol spelling.
    case menuBarSymbol = "menuBarSymbolName"

    /// One-shot marker imported during the bundle-identifier migration.
    case migrationLaunchAtLoginEnabled
}
