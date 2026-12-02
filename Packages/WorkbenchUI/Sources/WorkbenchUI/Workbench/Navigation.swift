import Observation

@Observable
final class Navigation {
    var requested: SidebarSelection?
    var settingsSection = SettingsSection.general
    var focusesQuickAdd = false

    func addTask() {
        requested = .mochi
        focusesQuickAdd = true
    }

    func openSettings(_ section: SettingsSection = .general) {
        settingsSection = section
        requested = .settings
    }
}
