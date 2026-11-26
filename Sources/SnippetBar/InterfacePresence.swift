import AppKit
import Foundation

/// Dock and menu-bar presence are independent. Both can be hidden while
/// macros remain available; Finder/Spotlight and `snippet-bar open` recover
/// the Dashboard. New installs retain menu bar on, Dock off.
struct InterfacePresence: Equatable {
    static let dockDefaultsKey = "interface.showInDock"
    static let menuBarDefaultsKey = "interface.showInMenuBar"
    static let dockDefault = false
    static let menuBarDefault = true

    static var dockTitle: String { L("Show in Dock") }
    static var menuBarTitle: String { L("Show in menu bar") }
    static var detail: String { L("Both may be off. Open from Finder, Spotlight or snippet-bar open to show the Dashboard.") }

    let showInDock: Bool
    let showInMenuBar: Bool

    /// Preserve all four owner-selected presence states.
    init(showInDock: Bool, showInMenuBar: Bool) {
        self.showInDock = showInDock
        self.showInMenuBar = showInMenuBar
    }

    static let defaultValue = InterfacePresence(showInDock: dockDefault, showInMenuBar: menuBarDefault)

    /// A missing or non-boolean value is its default.
    static func resolve(defaults: UserDefaults = .standard) -> Self {
        Self(showInDock: defaults.object(forKey: dockDefaultsKey) as? Bool ?? dockDefault,
             showInMenuBar: defaults.object(forKey: menuBarDefaultsKey) as? Bool ?? menuBarDefault)
    }

    /// Changing Dock presence leaves menu-bar presence untouched.
    func settingDock(_ on: Bool) -> Self {
        Self(showInDock: on, showInMenuBar: showInMenuBar)
    }

    /// Changing menu-bar presence leaves Dock presence untouched.
    func settingMenuBar(_ on: Bool) -> Self {
        Self(showInDock: showInDock, showInMenuBar: on)
    }

    func store(in defaults: UserDefaults = .standard) {
        defaults.set(showInDock, forKey: Self.dockDefaultsKey)
        defaults.set(showInMenuBar, forKey: Self.menuBarDefaultsKey)
    }

    /// Dock on: a regular app at all times. Dock off: menu-bar only (Snippet
    /// Bar never turned regular while a window was open, so it stays so).
    var activationPolicy: NSApplication.ActivationPolicy { showInDock ? .regular : .accessory }

    enum ReopenAction: Equatable { case front, openDashboard }

    func reopenAction(windowVisible: Bool) -> ReopenAction {
        windowVisible ? .front : .openDashboard
    }

    /// Login startup stays quiet, including when both icons are hidden.
    func opensDashboardAtLaunch(launchedAsLoginItem: Bool) -> Bool {
        !launchedAsLoginItem
    }
}
