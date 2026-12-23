import Foundation

/// Decides when to ask for an App Store rating: after a few successful exports,
/// or once somebody has come back on several days. At most once per version;
/// the system limits it further.
enum ReviewPrompt {
    static let exportsNeeded = 3
    static let daysNeeded = 4

    private static let exportsKey = "reviewExportCount"
    private static let daysKey = "reviewActiveDays"
    private static let lastDayKey = "reviewLastActiveDay"
    private static let promptedVersionKey = "reviewPromptedVersion"

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    static func recordExport(defaults: UserDefaults = .standard) {
        defaults.set(defaults.integer(forKey: exportsKey) + 1, forKey: exportsKey)
    }

    /// Counts the days on which a document was opened.
    static func recordActiveDay(_ date: Date = .now, calendar: Calendar = .current, defaults: UserDefaults = .standard) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let day = "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
        guard defaults.string(forKey: lastDayKey) != day else { return }
        defaults.set(day, forKey: lastDayKey)
        defaults.set(defaults.integer(forKey: daysKey) + 1, forKey: daysKey)
    }

    /// True when it's time to ask. Asking counts, so the next call returns false.
    static func shouldAsk(version: String = currentVersion, defaults: UserDefaults = .standard) -> Bool {
        guard defaults.string(forKey: promptedVersionKey) != version,
              defaults.integer(forKey: exportsKey) >= exportsNeeded || defaults.integer(forKey: daysKey) >= daysNeeded
        else { return false }
        defaults.set(version, forKey: promptedVersionKey)
        return true
    }
}
