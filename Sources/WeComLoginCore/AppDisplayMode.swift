import Foundation

package enum AppDisplayMode: String, CaseIterable {
    case menuBarOnly
    case menuBarAndDock
    case dockOnly

    package var showsMenuBar: Bool { self != .dockOnly }
    package var showsDock: Bool { self != .menuBarOnly }

    private static let key = "WeComLoginHelper.displayMode"

    package static func load(from defaults: UserDefaults, domain: String) -> Self {
        if let raw = defaults.string(forKey: key), let saved = Self(rawValue: raw) {
            return saved
        }

        // Resolve once, before AppKit or the welcome screen writes first-launch preferences.
        let existing = defaults.persistentDomain(forName: domain) ?? [:]
        let upgrading = existing[key] == nil && existing.keys.contains {
            $0.hasPrefix("WeComLoginHelper.") || $0.hasPrefix("NSStatusItem Preferred Position ")
        }
        let mode: Self = upgrading ? .menuBarOnly : .menuBarAndDock
        mode.save(to: defaults)
        return mode
    }

    package func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.key)
    }
}
