import Foundation

extension Notification.Name {
    static let appPreferencesLanguageChanged = Notification.Name("AppPreferencesLanguageChanged")
    static let hotkeySettingsChanged = Notification.Name("HotkeySettingsChanged")
    /// ⌘F on the Transcriptions tab: the window's shortcut lives in the Settings sidebar, but
    /// on that tab the search the user means is the one over their transcriptions.
    static let focusTranscriptionSearch = Notification.Name("FocusTranscriptionSearch")
    /// The status menu's "Open OpenSuperWhisper" item: the window comes back on its home page.
    static let showTranscriptions = Notification.Name("ShowTranscriptions")
    static let indicatorWindowDidHide = Notification.Name("IndicatorWindowDidHide")
    /// Posted when Translate-to-English changes (via TranslateStore), so an open Settings
    /// window re-syncs. Language reuses `appPreferencesLanguageChanged`.
    static let translateSettingDidChange = Notification.Name("TranslateSettingDidChange")
    /// "Hide menu bar icon" changed, so the status item shows or hides without a relaunch.
    static let menuBarIconVisibilityChanged = Notification.Name("MenuBarIconVisibilityChanged")
}
