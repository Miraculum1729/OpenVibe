import AppKit
import ApplicationServices
import AVFoundation
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let recorder = VoiceRecorder()
    private let client = DictationClient()
    private let inserter = TextInserter()
    private lazy var correctionObserver = CorrectionObserver(inserter: inserter)
    private let settings = SettingsStore.shared
    private let serverController = ServerController()
    private var settingsWindowController: SettingsWindowController?
    private var hotKey: HotKey?
    private var claudeCodeHotKey: HotKey?
    private var isRecording = false
    private var isClaudeCodeRecording = false
    private var usesIcon = false
    private var recordingTimer: Timer?
    private var draftTimer: Timer?
    private var draftRequestInFlight = false
    private var draftChunkQueue: [URL] = []
    private var draftText = ""
    private var draftSessionID = UUID()
    private var dictationTarget: TextInsertionTarget?
    private var dictationActiveApp: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureStatusItem()
        refreshHotKey()
        refreshClaudeCodeHotKey()
        requestMicrophoneAccess()
        requestAccessibilityAccess()
        requestNotificationAuthorization()
        DictionaryStore.shared.pruneAutoTerms()
        startLocalServerOnLaunch()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(hotKeyChanged),
            name: .openVibeHotKeyChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(claudeCodeHotKeyChanged),
            name: .openVibeClaudeCodeHotKeyChanged,
            object: nil
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        correctionObserver.stop()
        releaseManagedServerPort()
    }

    private func configureStatusItem() {
        if let icon = MenuBarIconLoader.loadIcon() {
            statusItem.length = NSStatusItem.squareLength
            statusItem.button?.image = icon
            statusItem.button?.imagePosition = .imageOnly
            statusItem.button?.title = ""
            usesIcon = true
        } else {
            statusItem.button?.title = "OpenVibe"
        }
        statusItem.button?.target = nil
        statusItem.button?.action = nil

        let menu = NSMenu()
        let settingsItem = NSMenuItem(title: "设置", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())
        let quitItem = NSMenuItem(title: "退出 OpenVibe", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.menu = menu
    }

    private func setRecordingUI(_ recording: Bool) {
        isRecording = recording
        recordingTimer?.invalidate()
        recordingTimer = nil
        draftTimer?.invalidate()
        draftTimer = nil
        if usesIcon {
            statusItem.button?.toolTip = recording ? "OpenVibe Recording" : "OpenVibe"
            statusItem.length = recording ? NSStatusItem.variableLength : NSStatusItem.squareLength
            statusItem.button?.imagePosition = recording ? .imageLeading : .imageOnly
            statusItem.button?.title = recording ? "● 00:00" : ""
        } else {
            statusItem.button?.title = recording ? "OpenVibe Rec" : "OpenVibe"
        }
        if recording {
            recordingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.updateRecordingDurationUI()
            }
            if settings.liveDraftEnabled {
                draftTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    self?.updateDraftText()
                }
            }
        }
    }

    private func requestMicrophoneAccess() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status == .notDetermined else {
            if status != .authorized {
                presentAlert(
                    title: "Microphone permission needed",
                    message: "Open System Settings > Privacy & Security > Microphone and allow OpenVibe."
                )
            }
            return
        }

        AVCaptureDevice.requestAccess(for: .audio) { granted in
            if !granted {
                DispatchQueue.main.async {
                    self.presentAlert(
                        title: "Microphone permission needed",
                        message: "Open System Settings > Privacy & Security > Microphone and allow OpenVibe."
                    )
                }
            }
        }
    }

    private func requestAccessibilityAccess() {
        guard !AXIsProcessTrusted() else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    private func requestNotificationAuthorization() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        registerNotificationCategories(on: center)
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            self.registerNotificationCategories(on: center)
        }
    }

    private func registerNotificationCategories(on center: UNUserNotificationCenter) {
        let confirmAction = UNNotificationAction(
            identifier: "CONFIRM_CLAUDE_CODE",
            title: "确认",
            options: []
        )
        let cancelAction = UNNotificationAction(
            identifier: "CANCEL_CLAUDE_CODE",
            title: "撤销",
            options: .destructive
        )
        let confirmCategory = UNNotificationCategory(
            identifier: "CLAUDE_CODE_CONFIRM",
            actions: [confirmAction, cancelAction],
            intentIdentifiers: [],
            options: .customDismissAction
        )

        let overrideAction = UNNotificationAction(
            identifier: "OVERRIDE_CLAUDE_CODE",
            title: "仍要执行",
            options: []
        )
        let warningCancelAction = UNNotificationAction(
            identifier: "CANCEL_CLAUDE_CODE_WARNING",
            title: "取消",
            options: .destructive
        )
        let warningCategory = UNNotificationCategory(
            identifier: "CLAUDE_CODE_WARNING",
            actions: [overrideAction, warningCancelAction],
            intentIdentifiers: [],
            options: .customDismissAction
        )

        center.setNotificationCategories([confirmCategory, warningCategory])
    }

    private func updateRecordingDurationUI() {
        let duration = recorder.currentDuration
        let text = "● \(formatDuration(duration))"
        statusItem.button?.toolTip = "OpenVibe Recording \(formatDuration(duration))"
        if usesIcon {
            statusItem.button?.imagePosition = .imageLeading
            statusItem.button?.title = text
        } else {
            statusItem.button?.title = "OpenVibe \(formatDuration(duration))"
        }
    }

    @objc private func toggleRecording() {
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    @objc private func toggleClaudeCodeRecording() {
        if isRecording || isClaudeCodeRecording {
            stopClaudeCodeRecording()
        } else {
            startClaudeCodeRecording()
        }
    }

    private func startRecording() {
        do {
            correctionObserver.stop()
            draftText = ""
            draftRequestInFlight = false
            draftChunkQueue.removeAll()
            draftSessionID = UUID()
            dictationTarget = inserter.captureTarget()
            dictationActiveApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            try recorder.start(draftChunksEnabled: settings.liveDraftEnabled)
            setRecordingUI(true)
        } catch {
            presentAlert(title: "Could not start recording", message: error.localizedDescription)
        }
    }

    private func stopRecording() {
        guard let recording = recorder.stop() else {
            setRecordingUI(false)
            return
        }

        setRecordingUI(false)
        let finalDraftText = draftText
        draftSessionID = UUID()
        for url in draftChunkQueue {
            try? FileManager.default.removeItem(at: url)
        }
        draftChunkQueue.removeAll()
        if usesIcon {
            statusItem.button?.toolTip = "OpenVibe Processing"
        } else {
            statusItem.button?.title = "OpenVibe ..."
        }

        Task {
            do {
                let activeApp = self.dictationActiveApp
                let response = try await client.dictate(audioURL: recording.fileURLs[0], activeApp: activeApp)
                await MainActor.run {
                    HistoryStore.shared.append(
                        text: response.text,
                        audioURLs: recording.fileURLs,
                        durationSeconds: recording.durationSeconds,
                        activeApp: activeApp
                    )
                    let insertionTarget = self.dictationTarget
                    self.inserter.replaceDraft(draftText: finalDraftText, with: response.text, target: insertionTarget) { [weak self] inserted in
                        guard let self else { return }
                        if inserted {
                            self.correctionObserver.observe(insertedText: response.text, target: insertionTarget)
                            return
                        }
                        self.presentAlert(
                            title: "Could not auto-insert text",
                            message: "OpenVibe copied the text to the clipboard, but macOS did not allow automatic insertion. Open System Settings > Privacy & Security > Accessibility, remove old OpenVibe entries, then add and enable this OpenVibe.app."
                        )
                    }
                    self.draftText = ""
                    self.dictationTarget = nil
                    self.dictationActiveApp = nil
                    if self.usesIcon {
                        self.statusItem.button?.toolTip = "OpenVibe"
                        self.statusItem.length = NSStatusItem.squareLength
                        self.statusItem.button?.imagePosition = .imageOnly
                        self.statusItem.button?.title = ""
                    } else {
                        self.statusItem.button?.title = "OpenVibe"
                    }
                }
            } catch {
                await MainActor.run {
                    if self.usesIcon {
                        self.statusItem.button?.toolTip = "OpenVibe"
                        self.statusItem.length = NSStatusItem.squareLength
                        self.statusItem.button?.imagePosition = .imageOnly
                        self.statusItem.button?.title = ""
                    } else {
                        self.statusItem.button?.title = "OpenVibe"
                    }
                    self.dictationTarget = nil
                    self.dictationActiveApp = nil
                    self.draftText = ""
                    self.presentAlert(title: "Dictation failed", message: error.localizedDescription)
                }
            }
        }
    }

    private func startClaudeCodeRecording() {
        do {
            draftText = ""
            draftRequestInFlight = false
            draftChunkQueue.removeAll()
            dictationActiveApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            try recorder.start(draftChunksEnabled: false)
            isClaudeCodeRecording = true
            setRecordingUI(true)
        } catch {
            presentAlert(title: "Could not start recording", message: error.localizedDescription)
        }
    }

    private func stopClaudeCodeRecording() {
        guard let recording = recorder.stop() else {
            isClaudeCodeRecording = false
            setRecordingUI(false)
            return
        }

        isClaudeCodeRecording = false
        setRecordingUI(false)
        draftSessionID = UUID()
        for url in draftChunkQueue {
            try? FileManager.default.removeItem(at: url)
        }
        draftChunkQueue.removeAll()
        resetStatusBarToIdle()

        Task {
            do {
                let activeApp = self.dictationActiveApp
                let response = try await client.dictate(audioURL: recording.fileURLs[0], activeApp: activeApp)
                let text = response.text
                await MainActor.run {
                    HistoryStore.shared.append(
                        text: text,
                        audioURLs: recording.fileURLs,
                        durationSeconds: recording.durationSeconds,
                        activeApp: activeApp
                    )
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    self.dictationActiveApp = nil
                }
                // Audit the command for safety
                do {
                    let audit = try await client.auditCommand(text: text)
                    await MainActor.run {
                        self.showClaudeCodeNotification(text: text, safe: audit.safe, reason: audit.reason)
                    }
                } catch {
                    // If audit fails, require explicit confirmation before handing text to Claude Code.
                    await MainActor.run {
                        self.showClaudeCodeNotification(text: text, safe: true, reason: nil)
                    }
                }
            } catch {
                await MainActor.run {
                    self.resetStatusBarToIdle()
                    self.dictationActiveApp = nil
                    self.draftText = ""
                    self.presentAlert(title: "Dictation failed", message: error.localizedDescription)
                }
            }
        }
    }

    private func showClaudeCodeNotification(text: String, safe: Bool, reason: String?) {
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()

        if safe {
            content.title = "OpenVibe × Claude Code"
            content.body = "让 Claude Code 执行：\(text)"
            content.categoryIdentifier = "CLAUDE_CODE_CONFIRM"
        } else {
            content.title = "⚠️ 安全警告：该操作有潜在风险"
            content.body = reason.map { "\($0)\n\n\(text)" } ?? text
            content.categoryIdentifier = "CLAUDE_CODE_WARNING"
        }
        content.userInfo = ["text": text]

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        center.add(request)
    }

    private func executeClaudeCode(text: String) {
        resetStatusBarToIdle()
        let prompt = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let commandText = prompt?.isEmpty == false ? prompt! : text
        let workspace = defaultClaudeCodeWorkingDirectory()
        ClaudeCodeService.execute(prompt: commandText, workingDirectory: workspace) { success, output in
            if success {
                let resultContent = UNMutableNotificationContent()
                resultContent.title = "Claude Code 执行完成"
                resultContent.body = output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "命令已执行完毕（无文本输出）"
                    : output.trimmingCharacters(in: .whitespacesAndNewlines)
                let resultRequest = UNNotificationRequest(
                    identifier: UUID().uuidString,
                    content: resultContent,
                    trigger: nil
                )
                UNUserNotificationCenter.current().add(resultRequest)
            } else {
                let failureContent = UNMutableNotificationContent()
                failureContent.title = "Claude Code 执行失败"
                failureContent.body = output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "命令未能执行，请确认 Claude Code 可用。"
                    : output.trimmingCharacters(in: .whitespacesAndNewlines)
                let failureRequest = UNNotificationRequest(
                    identifier: UUID().uuidString,
                    content: failureContent,
                    trigger: nil
                )
                UNUserNotificationCenter.current().add(failureRequest)
            }
        }
    }

    private func defaultClaudeCodeWorkingDirectory() -> String {
        let bundleURL = Bundle.main.bundleURL
        let packagedRoot = bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        if FileManager.default.fileExists(atPath: packagedRoot.appendingPathComponent("Package.swift").path) {
            return packagedRoot.path
        }

        return URL(fileURLWithPath: settings.temporaryAudioDirectory).deletingLastPathComponent().path
    }

    private func resetStatusBarToIdle() {
        if usesIcon {
            statusItem.button?.toolTip = "OpenVibe"
            statusItem.length = NSStatusItem.squareLength
            statusItem.button?.imagePosition = .imageOnly
            statusItem.button?.title = ""
        } else {
            statusItem.button?.title = "OpenVibe"
        }
    }

    private func updateDraftText() {
        guard isRecording, recorder.currentDuration >= 1.0 else { return }
        draftChunkQueue.append(contentsOf: recorder.drainCompletedDraftChunks())
        processNextDraftChunkIfNeeded()
    }

    private func processNextDraftChunkIfNeeded() {
        guard isRecording, !draftRequestInFlight, !draftChunkQueue.isEmpty else { return }
        let chunkURL = draftChunkQueue.removeFirst()

        draftRequestInFlight = true
        let sessionID = draftSessionID
        Task {
            defer {
                try? FileManager.default.removeItem(at: chunkURL)
            }

            do {
                let response = try await client.transcribeDraft(audioURL: chunkURL)
                await MainActor.run {
                    guard self.isRecording, self.draftSessionID == sessionID else { return }
                    self.appendDraftSegment(response.text)
                    self.draftRequestInFlight = false
                    self.processNextDraftChunkIfNeeded()
                }
            } catch {
                await MainActor.run {
                    guard self.draftSessionID == sessionID else { return }
                    self.draftRequestInFlight = false
                    self.processNextDraftChunkIfNeeded()
                }
            }
        }
    }

    private func appendDraftSegment(_ transcript: String) {
        let cleaned = cleanDraftSegment(transcript)
        guard !cleaned.isEmpty else { return }
        let delta = draftSeparator(before: cleaned) + cleaned
        guard !delta.isEmpty else { return }
        inserter.insert(delta, target: dictationTarget) { [weak self] inserted in
            guard inserted else { return }
            self?.draftText += delta
        }
    }

    private func cleanDraftSegment(_ transcript: String) -> String {
        transcript
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？.!?"))
    }

    private func draftSeparator(before newSegment: String) -> String {
        guard let last = draftText.trimmingCharacters(in: .whitespacesAndNewlines).last,
              let first = newSegment.first,
              isASCIILetterOrNumber(last),
              isASCIILetterOrNumber(first) else {
            return ""
        }
        return " "
    }

    private func isASCIILetterOrNumber(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else {
            return false
        }
        return (65...90).contains(Int(scalar.value))
            || (97...122).contains(Int(scalar.value))
            || (48...57).contains(Int(scalar.value))
    }

    private func formatDuration(_ seconds: Double) -> String {
        let totalSeconds = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    @objc private func openSettings() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(settings: settings, serverController: serverController)
        }
        settingsWindowController?.showWindow(self)
    }

    @objc private func hotKeyChanged() {
        refreshHotKey()
    }

    private func startLocalServerOnLaunch() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            do {
                try self.serverController.start(
                    host: self.settings.serverHost,
                    port: self.settings.serverPort,
                    releaseExistingPort: true
                )
            } catch {
                self.presentAlert(title: "Could not start local service", message: error.localizedDescription)
            }
        }
    }

    private func refreshHotKey() {
        hotKey = HotKey(keyCode: settings.hotKeyKeyCode, modifiers: settings.hotKeyModifiers) { [weak self] in
            self?.toggleRecording()
        }
    }

    private func refreshClaudeCodeHotKey() {
        claudeCodeHotKey = HotKey(keyCode: settings.claudeCodeHotKeyKeyCode, modifiers: settings.claudeCodeHotKeyModifiers) { [weak self] in
            self?.toggleClaudeCodeRecording()
        }
    }

    @objc private func claudeCodeHotKeyChanged() {
        refreshClaudeCodeHotKey()
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let text = response.notification.request.content.userInfo["text"] as? String
        switch response.actionIdentifier {
        case "CONFIRM_CLAUDE_CODE", "OVERRIDE_CLAUDE_CODE":
            if let text { executeClaudeCode(text: text) }
        default:
            break
        }
        completionHandler()
    }

    @objc private func quit() {
        recordingTimer?.invalidate()
        correctionObserver.stop()
        releaseManagedServerPort()
        NSApplication.shared.terminate(nil)
    }

    private func releaseManagedServerPort() {
        serverController.stop()
    }

    private func presentAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }
}
