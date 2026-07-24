import AppKit
import Carbon
import Foundation

extension Notification.Name {
    static let openVibeSettingsChanged = Notification.Name("openvibe.settings.changed")
    static let openVibeHotKeyChanged = Notification.Name("openvibe.hotkey.changed")
    static let openVibeClaudeCodeHotKeyChanged = Notification.Name("openvibe.claudecode.hotkey.changed")
}

final class SettingsStore {
    static let shared = SettingsStore()

    private enum Keys {
        static let serverHost = "openvibe.server.host"
        static let serverPort = "openvibe.server.port"
        static let hotKeyKeyCode = "openvibe.hotkey.keycode"
        static let hotKeyModifiers = "openvibe.hotkey.modifiers"
        static let hotKeyDisplay = "openvibe.hotkey.display"
        static let tempAudioDirectory = "openvibe.audio.temp.path"
        static let historyLimit = "openvibe.history.limit"
        static let chineseVariant = "openvibe.chinese.variant"
        static let outputMode = "openvibe.output.mode"
        static let modelMode = "openvibe.model.mode"
        static let liveDraftEnabled = "openvibe.liveDraft.enabled"
        static let claudeCodeHotKeyKeyCode = "openvibe.claudecode.hotkey.keycode"
        static let claudeCodeHotKeyModifiers = "openvibe.claudecode.hotkey.modifiers"
        static let claudeCodeHotKeyDisplay = "openvibe.claudecode.hotkey.display"
    }

    private let defaults = UserDefaults.standard

    private let defaultHost = "127.0.0.1"
    private let defaultPort = 8765
    private let defaultHistoryLimit = 50
    private var defaultTemporaryAudioDirectory: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("OpenVibe/Recordings", isDirectory: true).path
    }

    var serverHost: String {
        get { defaults.string(forKey: Keys.serverHost) ?? defaultHost }
        set {
            defaults.set(newValue, forKey: Keys.serverHost)
            notifyChanged()
        }
    }

    var serverPort: Int {
        get {
            let value = defaults.integer(forKey: Keys.serverPort)
            return value > 0 ? value : defaultPort
        }
        set {
            defaults.set(newValue, forKey: Keys.serverPort)
            notifyChanged()
        }
    }

    var hotKeyKeyCode: UInt32 {
        get {
            if defaults.object(forKey: Keys.hotKeyKeyCode) != nil {
                return UInt32(defaults.integer(forKey: Keys.hotKeyKeyCode))
            }
            return openVibeSpaceKeyCode
        }
        set {
            defaults.set(Int(newValue), forKey: Keys.hotKeyKeyCode)
            notifyChanged()
        }
    }

    var hotKeyModifiers: UInt32 {
        get {
            if defaults.object(forKey: Keys.hotKeyModifiers) != nil {
                return UInt32(defaults.integer(forKey: Keys.hotKeyModifiers))
            }
            return openVibeOptionModifier
        }
        set {
            defaults.set(Int(newValue), forKey: Keys.hotKeyModifiers)
            notifyChanged()
        }
    }

    var hotKeyDisplay: String {
        get { defaults.string(forKey: Keys.hotKeyDisplay) ?? "Option + Space" }
        set {
            defaults.set(newValue, forKey: Keys.hotKeyDisplay)
            notifyChanged()
        }
    }

    var temporaryAudioDirectory: String {
        get {
            defaults.string(forKey: Keys.tempAudioDirectory)
                ?? defaultTemporaryAudioDirectory
        }
        set {
            defaults.set(newValue, forKey: Keys.tempAudioDirectory)
            notifyChanged()
        }
    }

    var historyLimit: Int {
        get {
            let value = defaults.integer(forKey: Keys.historyLimit)
            return value > 0 ? value : defaultHistoryLimit
        }
        set {
            let clamped = max(1, min(newValue, 200))
            defaults.set(clamped, forKey: Keys.historyLimit)
            notifyChanged()
        }
    }

    var chineseVariant: String {
        get { defaults.string(forKey: Keys.chineseVariant) ?? "simplified" }
        set {
            defaults.set(newValue, forKey: Keys.chineseVariant)
            notifyChanged()
        }
    }

    var outputMode: String {
        get { defaults.string(forKey: Keys.outputMode) ?? "dictate" }
        set {
            defaults.set(newValue, forKey: Keys.outputMode)
            notifyChanged()
        }
    }

    var modelMode: String {
        get { defaults.string(forKey: Keys.modelMode) ?? "auto" }
        set {
            defaults.set(newValue, forKey: Keys.modelMode)
            notifyChanged()
        }
    }

    var liveDraftEnabled: Bool {
        get { defaults.bool(forKey: Keys.liveDraftEnabled) }
        set {
            defaults.set(newValue, forKey: Keys.liveDraftEnabled)
            notifyChanged()
        }
    }

    var claudeCodeHotKeyKeyCode: UInt32 {
        get {
            if defaults.object(forKey: Keys.claudeCodeHotKeyKeyCode) != nil {
                return UInt32(defaults.integer(forKey: Keys.claudeCodeHotKeyKeyCode))
            }
            return openVibeCKeyCode
        }
        set {
            defaults.set(Int(newValue), forKey: Keys.claudeCodeHotKeyKeyCode)
            notifyChanged()
        }
    }

    var claudeCodeHotKeyModifiers: UInt32 {
        get {
            if defaults.object(forKey: Keys.claudeCodeHotKeyModifiers) != nil {
                return UInt32(defaults.integer(forKey: Keys.claudeCodeHotKeyModifiers))
            }
            return openVibeOptionModifier
        }
        set {
            defaults.set(Int(newValue), forKey: Keys.claudeCodeHotKeyModifiers)
            notifyChanged()
        }
    }

    var claudeCodeHotKeyDisplay: String {
        get { defaults.string(forKey: Keys.claudeCodeHotKeyDisplay) ?? "Option + C" }
        set {
            defaults.set(newValue, forKey: Keys.claudeCodeHotKeyDisplay)
            notifyChanged()
        }
    }

    func setHotKey(keyCode: UInt32, modifierFlags: NSEvent.ModifierFlags, display: String) {
        hotKeyKeyCode = keyCode
        hotKeyModifiers = carbonModifiers(from: modifierFlags)
        hotKeyDisplay = display
        NotificationCenter.default.post(name: .openVibeHotKeyChanged, object: self)
    }

    func setClaudeCodeHotKey(keyCode: UInt32, modifierFlags: NSEvent.ModifierFlags, display: String) {
        claudeCodeHotKeyKeyCode = keyCode
        claudeCodeHotKeyModifiers = carbonModifiers(from: modifierFlags)
        claudeCodeHotKeyDisplay = display
        NotificationCenter.default.post(name: .openVibeClaudeCodeHotKeyChanged, object: self)
    }

    func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        return modifiers
    }

    func serverBaseURL() -> URL {
        URL(string: "http://\(serverHost):\(serverPort)")!
    }

    func temporaryAudioDirectoryURL() -> URL {
        URL(fileURLWithPath: temporaryAudioDirectory)
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .openVibeSettingsChanged, object: self)
    }
}
