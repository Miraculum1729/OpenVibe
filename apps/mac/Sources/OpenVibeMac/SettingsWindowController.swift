import AppKit
import AVFoundation
import Foundation

final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout, NSTableViewDataSource, NSTableViewDelegate {
    private let historyTextMaximumLines = 3
    private let settings: SettingsStore
    private let serverController: ServerController
    private let history = HistoryStore.shared

    private let serverToggleButton = NSButton(title: "启动本地服务", target: nil, action: nil)
    private let serverStatusLabel = NSTextField(labelWithString: "")
    private let hostField = NSTextField(string: "")
    private let portField = NSTextField(string: "")
    private let hotKeyLabel = NSTextField(labelWithString: "")
    private let hotKeyButton = NSButton(title: "设置快捷键", target: nil, action: nil)
    private let tempPathField = NSTextField(string: "")
    private let tempPathButton = NSButton(title: "选择...", target: nil, action: nil)
    private let historyField = NSTextField(string: "")
    private let historyStepper = NSStepper()
    private let chineseVariantPopup = NSPopUpButton()
    private let outputModePopup = NSPopUpButton()
    private let modelModePopup = NSPopUpButton()
    private let liveDraftCheckbox = NSButton(checkboxWithTitle: "边录边写", target: nil, action: nil)
    private let historySearchField = NSSearchField()
    private let historyScrollView = NSScrollView()
    private let historyTableView = NSTableView()
    private let emptyHistoryLabel = NSTextField(labelWithString: "暂无最近记录")
    private let durationColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("duration"))
    private let appColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
    private let textColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("text"))
    private let actionsColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("actions"))
    private let manualTermField = NSTextField(string: "")
    private let addManualTermButton = NSButton(title: "添加", target: nil, action: nil)
    private let manualDictionaryCollectionView = NSCollectionView()
    private let autoDictionaryCollectionView = NSCollectionView()

    private var hotKeyMonitor: Any?
    private var claudeCodeHotKeyMonitor: Any?
    private let claudeCodeStatusLabel = NSTextField(labelWithString: "")
    private let claudeCodeInstallButton = NSButton(title: "安装指南", target: nil, action: nil)
    private let claudeCodeHotKeyLabel = NSTextField(labelWithString: "")
    private let claudeCodeHotKeyButton = NSButton(title: "设置快捷键", target: nil, action: nil)
    private var allHistoryItems: [HistoryItem] = []
    private var historyItems: [HistoryItem] = []
    private var manualDictionaryTerms: [String] = []
    private var autoDictionaryTerms: [AutoDictionaryTerm] = []
    private var audioPlayer: AVQueuePlayer?

    init(settings: SettingsStore, serverController: ServerController) {
        self.settings = settings
        self.serverController = serverController

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "设置"
        window.minSize = NSSize(width: 740, height: 460)
        window.center()

        super.init(window: window)
        window.delegate = self

        buildUI()
        refreshFromSettings()
        refreshServerState()
        reloadHistory()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(serverStateChanged),
            name: .openVibeServerStateChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(historyChanged),
            name: .openVibeHistoryChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(dictionaryChanged),
            name: .openVibeDictionaryChanged,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func showWindow(_ sender: Any?) {
        refreshFromSettings()
        refreshServerState()
        reloadHistory()
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        NSApp.activate(ignoringOtherApps: true)
        resizeHistoryColumns()
    }

    private func buildUI() {
        guard let window else { return }
        let rootView = NSView()
        let tabView = NSTabView()
        tabView.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(tabView)
        window.contentView = rootView

        let settingsItem = NSTabViewItem(identifier: "settings")
        settingsItem.label = "通用"
        settingsItem.view = buildSettingsView()
        tabView.addTabViewItem(settingsItem)

        let historyItem = NSTabViewItem(identifier: "history")
        historyItem.label = "最近"
        historyItem.view = buildHistoryView()
        tabView.addTabViewItem(historyItem)

        let dictionaryItem = NSTabViewItem(identifier: "dictionary")
        dictionaryItem.label = "词典"
        dictionaryItem.view = buildDictionaryView()
        tabView.addTabViewItem(dictionaryItem)

        let integrationsItem = NSTabViewItem(identifier: "integrations")
        integrationsItem.label = "集成"
        integrationsItem.view = buildIntegrationsView()
        tabView.addTabViewItem(integrationsItem)

        NSLayoutConstraint.activate([
            tabView.topAnchor.constraint(equalTo: rootView.topAnchor, constant: 12),
            tabView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor, constant: 12),
            tabView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor, constant: -12),
            tabView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor, constant: -12)
        ])
    }

    private func buildSettingsView() -> NSView {
        let contentView = NSView()

        let title = NSTextField(labelWithString: "OpenVibe 设置")
        title.font = NSFont.boldSystemFont(ofSize: 15)

        serverToggleButton.target = self
        serverToggleButton.action = #selector(toggleServer)

        serverStatusLabel.textColor = .secondaryLabelColor

        hostField.placeholderString = "127.0.0.1"
        portField.placeholderString = "8765"
        hostField.delegate = self
        portField.delegate = self

        let portFormatter = NumberFormatter()
        portFormatter.minimum = 1
        portFormatter.maximum = 65535
        portField.formatter = portFormatter

        hotKeyButton.target = self
        hotKeyButton.action = #selector(beginHotKeyCapture)

        tempPathField.delegate = self
        tempPathButton.target = self
        tempPathButton.action = #selector(selectTempPath)

        chineseVariantPopup.addItems(withTitles: ["简体中文", "繁体中文（台湾）", "繁体中文（香港）"])
        chineseVariantPopup.target = self
        chineseVariantPopup.action = #selector(chineseVariantChanged)

        outputModePopup.addItems(withTitles: ["智能听写与修正", "原样转写", "简短回复", "正式润色"])
        outputModePopup.target = self
        outputModePopup.action = #selector(outputModeChanged)

        modelModePopup.addItems(withTitles: ["自动模式", "快速模式", "准确模式"])
        modelModePopup.target = self
        modelModePopup.action = #selector(modelModeChanged)

        liveDraftCheckbox.target = self
        liveDraftCheckbox.action = #selector(liveDraftChanged)

        let grid = NSGridView(views: [
            [label("本地服务"), serverToggleButton, serverStatusLabel],
            [label("服务地址"), hostField, portField],
            [label("快捷键"), hotKeyLabel, hotKeyButton],
            [label("临时语音路径"), tempPathField, tempPathButton],
            [label("中文类型"), chineseVariantPopup, NSView()],
            [label("输出模式"), outputModePopup, NSView()],
            [label("模型模式"), modelModePopup, NSView()],
            [label("实时输入"), liveDraftCheckbox, NSView()]
        ])
        grid.rowSpacing = 12
        grid.columnSpacing = 12
        grid.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(title)
        contentView.addSubview(grid)

        title.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            title.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            grid.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18),
            grid.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -20)
        ])

        grid.column(at: 0).width = 110
        grid.column(at: 2).width = 150
        return contentView
    }

    private func buildHistoryView() -> NSView {
        let contentView = NSView()

        historySearchField.placeholderString = "搜索最近记录"
        historySearchField.target = self
        historySearchField.action = #selector(historySearchChanged)
        historySearchField.translatesAutoresizingMaskIntoConstraints = false

        let limitLabel = NSTextField(labelWithString: "历史上限")
        limitLabel.translatesAutoresizingMaskIntoConstraints = false
        historyField.delegate = self
        historyField.alignment = .right
        historyField.translatesAutoresizingMaskIntoConstraints = false
        historyStepper.minValue = 1
        historyStepper.maxValue = 200
        historyStepper.increment = 1
        historyStepper.target = self
        historyStepper.action = #selector(historyStepperChanged)
        historyStepper.translatesAutoresizingMaskIntoConstraints = false

        historyScrollView.hasVerticalScroller = true
        historyScrollView.hasHorizontalScroller = false
        historyScrollView.borderType = .bezelBorder
        historyScrollView.translatesAutoresizingMaskIntoConstraints = false

        historyTableView.usesAlternatingRowBackgroundColors = true
        historyTableView.columnAutoresizingStyle = .noColumnAutoresizing
        historyTableView.rowHeight = 48
        historyTableView.intercellSpacing = NSSize(width: 0, height: 0)
        historyTableView.delegate = self
        historyTableView.dataSource = self
        historyTableView.target = self
        historyTableView.doubleAction = #selector(playSelectedHistoryAudio)
        historyTableView.autoresizingMask = [.width]

        durationColumn.title = "时长"
        durationColumn.width = 64
        durationColumn.minWidth = 64
        durationColumn.maxWidth = 64
        durationColumn.resizingMask = []
        historyTableView.addTableColumn(durationColumn)

        appColumn.title = "APP"
        appColumn.width = 110
        appColumn.minWidth = 90
        appColumn.maxWidth = 130
        appColumn.resizingMask = []
        historyTableView.addTableColumn(appColumn)

        actionsColumn.title = "操作"
        actionsColumn.width = 156
        actionsColumn.minWidth = 156
        actionsColumn.maxWidth = 156
        actionsColumn.resizingMask = []
        historyTableView.addTableColumn(actionsColumn)

        textColumn.title = "文字"
        textColumn.width = 320
        textColumn.minWidth = 180
        textColumn.resizingMask = []
        historyTableView.addTableColumn(textColumn)

        let menu = NSMenu()
        let copyItem = NSMenuItem(title: "复制文字", action: #selector(copyHistoryText), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)
        historyTableView.menu = menu

        historyScrollView.documentView = historyTableView

        emptyHistoryLabel.textColor = .secondaryLabelColor
        emptyHistoryLabel.alignment = .center
        emptyHistoryLabel.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(historySearchField)
        contentView.addSubview(limitLabel)
        contentView.addSubview(historyField)
        contentView.addSubview(historyStepper)
        contentView.addSubview(historyScrollView)
        contentView.addSubview(emptyHistoryLabel)

        NSLayoutConstraint.activate([
            historySearchField.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            historySearchField.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            historySearchField.widthAnchor.constraint(equalToConstant: 260),

            limitLabel.centerYAnchor.constraint(equalTo: historySearchField.centerYAnchor),
            limitLabel.trailingAnchor.constraint(equalTo: historyField.leadingAnchor, constant: -8),
            historyField.centerYAnchor.constraint(equalTo: historySearchField.centerYAnchor),
            historyField.widthAnchor.constraint(equalToConstant: 48),
            historyStepper.centerYAnchor.constraint(equalTo: historySearchField.centerYAnchor),
            historyStepper.leadingAnchor.constraint(equalTo: historyField.trailingAnchor, constant: 6),
            historyStepper.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),

            historyScrollView.topAnchor.constraint(equalTo: historySearchField.bottomAnchor, constant: 12),
            historyScrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            historyScrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            historyScrollView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20),

            emptyHistoryLabel.centerXAnchor.constraint(equalTo: historyScrollView.centerXAnchor),
            emptyHistoryLabel.centerYAnchor.constraint(equalTo: historyScrollView.centerYAnchor)
        ])

        DispatchQueue.main.async { [weak self] in
            self?.resizeHistoryColumns()
            self?.historyTableView.reloadData()
        }

        return contentView
    }

    private func buildDictionaryView() -> NSView {
        let contentView = NSView()

        let manualLabel = NSTextField(labelWithString: "手动词典")
        manualLabel.font = NSFont.boldSystemFont(ofSize: 13)
        let autoLabel = NSTextField(labelWithString: "自动词典")
        autoLabel.font = NSFont.boldSystemFont(ofSize: 13)

        manualTermField.placeholderString = "输入词条，支持逗号、空格或换行分隔"
        manualTermField.delegate = self
        addManualTermButton.target = self
        addManualTermButton.action = #selector(addManualTerms)

        let manualInputStack = NSStackView(views: [manualTermField, addManualTermButton])
        manualInputStack.orientation = .horizontal
        manualInputStack.spacing = 8
        manualInputStack.translatesAutoresizingMaskIntoConstraints = false

        let manualScroll = tagScrollView(collectionView: manualDictionaryCollectionView)
        let autoScroll = tagScrollView(collectionView: autoDictionaryCollectionView)

        contentView.addSubview(manualLabel)
        contentView.addSubview(manualInputStack)
        contentView.addSubview(manualScroll)
        contentView.addSubview(autoLabel)
        contentView.addSubview(autoScroll)

        manualLabel.translatesAutoresizingMaskIntoConstraints = false
        autoLabel.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            manualLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            manualLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            manualInputStack.topAnchor.constraint(equalTo: manualLabel.bottomAnchor, constant: 8),
            manualInputStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            manualInputStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            addManualTermButton.widthAnchor.constraint(equalToConstant: 72),

            manualScroll.topAnchor.constraint(equalTo: manualInputStack.bottomAnchor, constant: 8),
            manualScroll.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            manualScroll.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            manualScroll.heightAnchor.constraint(equalTo: contentView.heightAnchor, multiplier: 0.36),

            autoLabel.topAnchor.constraint(equalTo: manualScroll.bottomAnchor, constant: 14),
            autoLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            autoScroll.topAnchor.constraint(equalTo: autoLabel.bottomAnchor, constant: 8),
            autoScroll.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            autoScroll.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            autoScroll.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -20)
        ])

        return contentView
    }

    private func buildIntegrationsView() -> NSView {
        let contentView = NSView()

        let title = NSTextField(labelWithString: "集成设置")
        title.font = NSFont.boldSystemFont(ofSize: 15)

        let sectionLabel = NSTextField(labelWithString: "Claude Code")
        sectionLabel.font = NSFont.boldSystemFont(ofSize: 13)

        claudeCodeStatusLabel.textColor = .secondaryLabelColor
        claudeCodeStatusLabel.lineBreakMode = .byTruncatingTail

        claudeCodeInstallButton.target = self
        claudeCodeInstallButton.action = #selector(openClaudeCodeInstallGuide)
        claudeCodeInstallButton.bezelStyle = .rounded

        claudeCodeHotKeyLabel.stringValue = settings.claudeCodeHotKeyDisplay

        claudeCodeHotKeyButton.target = self
        claudeCodeHotKeyButton.action = #selector(beginClaudeCodeHotKeyCapture)

        let hotKeyRow = NSGridView(views: [
            [label("Claude Code 快捷键"), claudeCodeHotKeyLabel, claudeCodeHotKeyButton]
        ])
        hotKeyRow.columnSpacing = 12
        hotKeyRow.translatesAutoresizingMaskIntoConstraints = false
        hotKeyRow.column(at: 0).width = 110
        hotKeyRow.column(at: 2).width = 150

        let stack = NSStackView(views: [
            claudeCodeStatusLabel,
            claudeCodeInstallButton,
            hotKeyRow,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(title)
        contentView.addSubview(sectionLabel)
        contentView.addSubview(stack)

        title.translatesAutoresizingMaskIntoConstraints = false
        sectionLabel.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            title.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            sectionLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 18),
            sectionLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),

            stack.topAnchor.constraint(equalTo: sectionLabel.bottomAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -20),
        ])

        refreshClaudeCodeStatus()
        return contentView
    }

    private func refreshClaudeCodeStatus() {
        let status = ClaudeCodeService.checkInstallation()
        switch status {
        case .installed(let version):
            claudeCodeStatusLabel.stringValue = "已安装 \(version)"
            claudeCodeStatusLabel.textColor = .systemGreen
            claudeCodeInstallButton.isHidden = true
            claudeCodeHotKeyLabel.stringValue = settings.claudeCodeHotKeyDisplay
            claudeCodeHotKeyLabel.textColor = .labelColor
        case .notInstalled:
            claudeCodeStatusLabel.stringValue = "未安装 Claude Code"
            claudeCodeStatusLabel.textColor = .secondaryLabelColor
            claudeCodeInstallButton.isHidden = false
            claudeCodeHotKeyLabel.stringValue = "请先安装 Claude Code"
            claudeCodeHotKeyLabel.textColor = .secondaryLabelColor
        }
    }

    @objc private func openClaudeCodeInstallGuide() {
        NSWorkspace.shared.open(URL(string: "https://claude.ai/code")!)
    }

    private func tagScrollView(collectionView: NSCollectionView) -> NSScrollView {
        let layout = NSCollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)

        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = false
        collectionView.register(DictionaryTagItem.self, forItemWithIdentifier: DictionaryTagItem.identifier)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = collectionView
        return scrollView
    }

    private func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        return label
    }

    private func refreshFromSettings() {
        hostField.stringValue = settings.serverHost
        portField.stringValue = "\(settings.serverPort)"
        hotKeyLabel.stringValue = settings.hotKeyDisplay
        tempPathField.stringValue = settings.temporaryAudioDirectory
        historyField.stringValue = "\(settings.historyLimit)"
        historyStepper.integerValue = settings.historyLimit
        chineseVariantPopup.selectItem(withTitle: chineseVariantTitle(settings.chineseVariant))
        outputModePopup.selectItem(withTitle: outputModeTitle(settings.outputMode))
        modelModePopup.selectItem(withTitle: modelModeTitle(settings.modelMode))
        liveDraftCheckbox.state = settings.liveDraftEnabled ? .on : .off
        reloadDictionary()
        refreshAutoDictionary()
        claudeCodeHotKeyLabel.stringValue = settings.claudeCodeHotKeyDisplay
        refreshClaudeCodeStatus()
    }

    @objc private func toggleServer() {
        switch serverController.state {
        case .runningManaged:
            serverController.stop()
        case .runningExternal:
            serverController.refreshExternalState(host: settings.serverHost, port: settings.serverPort)
        case .starting:
            return
        case .stopped, .failed:
            do {
                try serverController.start(host: settings.serverHost, port: settings.serverPort)
            } catch {
                presentError(error)
            }
        }
        refreshServerState()
    }

    @objc private func serverStateChanged() {
        refreshServerState()
    }

    private func refreshServerState() {
        serverController.refreshExternalState(host: settings.serverHost, port: settings.serverPort)

        switch serverController.state {
        case .starting:
            serverToggleButton.title = "启动中..."
            serverToggleButton.isEnabled = false
            serverStatusLabel.stringValue = "正在启动"
        case .runningManaged:
            serverToggleButton.title = "停止本地服务"
            serverToggleButton.isEnabled = true
            serverStatusLabel.stringValue = "运行中（OpenVibe 启动）"
        case .runningExternal:
            serverToggleButton.title = "重新检测"
            serverToggleButton.isEnabled = true
            serverStatusLabel.stringValue = "运行中（外部服务）"
        case .stopped:
            serverToggleButton.title = "启动本地服务"
            serverToggleButton.isEnabled = true
            serverStatusLabel.stringValue = "已停止"
        case .failed(let message):
            serverToggleButton.title = "重新启动"
            serverToggleButton.isEnabled = true
            serverStatusLabel.stringValue = "启动失败：\(firstLine(message))"
        }
    }

    private func firstLine(_ message: String) -> String {
        message.split(separator: "\n").first.map(String.init) ?? message
    }

    @objc private func beginHotKeyCapture() {
        hotKeyLabel.stringValue = "请按下新的快捷键"
        hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return nil }
            self.finishHotKeyCapture(event)
            return nil
        }
    }

    private func finishHotKeyCapture(_ event: NSEvent) {
        let display = hotKeyDisplayString(for: event)
        settings.setHotKey(keyCode: UInt32(event.keyCode), modifierFlags: event.modifierFlags, display: display)
        hotKeyLabel.stringValue = display
        if let monitor = hotKeyMonitor {
            NSEvent.removeMonitor(monitor)
            hotKeyMonitor = nil
        }
    }

    @objc private func beginClaudeCodeHotKeyCapture() {
        claudeCodeHotKeyLabel.stringValue = "请按下新的快捷键"
        claudeCodeHotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self else { return nil }
            self.finishClaudeCodeHotKeyCapture(event)
            return nil
        }
    }

    private func finishClaudeCodeHotKeyCapture(_ event: NSEvent) {
        let display = hotKeyDisplayString(for: event)
        settings.setClaudeCodeHotKey(keyCode: UInt32(event.keyCode), modifierFlags: event.modifierFlags, display: display)
        claudeCodeHotKeyLabel.stringValue = display
        claudeCodeHotKeyLabel.textColor = .labelColor
        if let monitor = claudeCodeHotKeyMonitor {
            NSEvent.removeMonitor(monitor)
            claudeCodeHotKeyMonitor = nil
        }
    }

    @objc private func selectTempPath() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: tempPathField.stringValue)
        panel.beginSheetModal(for: window!) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.tempPathField.stringValue = url.path
            self?.settings.temporaryAudioDirectory = url.path
        }
    }

    @objc private func historyStepperChanged() {
        let value = historyStepper.integerValue
        historyField.stringValue = "\(value)"
        settings.historyLimit = value
        history.pruneToLimit()
    }

    @objc private func historySearchChanged() {
        applyHistoryFilter()
    }

    @objc private func addManualTerms() {
        let newTerms = splitTerms(manualTermField.stringValue)
        guard !newTerms.isEmpty else { return }
        DictionaryStore.shared.manualTerms = DictionaryStore.shared.manualTerms + newTerms
        manualTermField.stringValue = ""
        reloadDictionary()
    }

    @objc private func chineseVariantChanged() {
        settings.chineseVariant = chineseVariantValue(chineseVariantPopup.titleOfSelectedItem ?? "简体中文")
    }

    @objc private func outputModeChanged() {
        settings.outputMode = outputModeValue(outputModePopup.titleOfSelectedItem ?? "智能听写与修正")
    }

    @objc private func modelModeChanged() {
        settings.modelMode = modelModeValue(modelModePopup.titleOfSelectedItem ?? "自动模式")
    }

    @objc private func liveDraftChanged() {
        settings.liveDraftEnabled = liveDraftCheckbox.state == .on
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }

        switch field {
        case hostField:
            settings.serverHost = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        case portField:
            settings.serverPort = Int(portField.stringValue) ?? settings.serverPort
        case tempPathField:
            settings.temporaryAudioDirectory = tempPathField.stringValue
        case historyField:
            let value = Int(historyField.stringValue) ?? settings.historyLimit
            settings.historyLimit = value
            historyField.stringValue = "\(settings.historyLimit)"
            historyStepper.integerValue = settings.historyLimit
            history.pruneToLimit()
        case manualTermField:
            addManualTerms()
        default:
            break
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        historyItems.count
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        collectionView === manualDictionaryCollectionView ? manualDictionaryTerms.count : autoDictionaryTerms.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: DictionaryTagItem.identifier, for: indexPath) as! DictionaryTagItem
        if collectionView === manualDictionaryCollectionView {
            let term = manualDictionaryTerms[indexPath.item]
            item.configure(
                text: "#\(term)",
                color: NSColor.systemBlue.withAlphaComponent(0.18),
                onEdit: { [weak self] in self?.editManualTerm(term) },
                onDelete: { [weak self] in self?.deleteManualTerm(term) }
            )
        } else {
            let term = autoDictionaryTerms[indexPath.item]
            item.configure(
                text: "#\(term.term)",
                color: NSColor.systemGreen.withAlphaComponent(0.18),
                onEdit: { [weak self] in self?.editAutoTerm(term.term) },
                onDelete: { [weak self] in self?.deleteAutoTerm(term.term) }
            )
        }
        return item
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        layout collectionViewLayout: NSCollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> NSSize {
        let text: String
        if collectionView === manualDictionaryCollectionView {
            text = "#\(manualDictionaryTerms[indexPath.item])"
        } else {
            let term = autoDictionaryTerms[indexPath.item]
            text = "#\(term.term)"
        }
        let width = min(max((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width + 82, 112), 260)
        return NSSize(width: width, height: 28)
    }

    func windowDidResize(_ notification: Notification) {
        resizeHistoryColumns()
    }

    private func resizeHistoryColumns() {
        let availableWidth = max(historyScrollView.contentSize.width - 20, 0)
        guard availableWidth > 0 else { return }

        durationColumn.width = 64
        appColumn.width = 110
        actionsColumn.width = 156
        textColumn.width = max(availableWidth - durationColumn.width - appColumn.width - actionsColumn.width, 220)
        historyTableView.reloadData()
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard historyItems.indices.contains(row) else { return 48 }
        let textWidth = max(textColumn.width - 18, 120)
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let lineHeight = font.boundingRectForFont.height
        let boundingRect = NSString(string: historyItems[row].text).boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        let cappedTextHeight = min(ceil(boundingRect.height), ceil(lineHeight * CGFloat(historyTextMaximumLines)))
        return max(48, cappedTextHeight + 18)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard historyItems.indices.contains(row), let identifier = tableColumn?.identifier else {
            return nil
        }

        let item = historyItems[row]
        if identifier.rawValue == "actions" {
            return actionCell(for: item, row: row)
        }

        let cell = NSTableCellView()
        let textField = NSTextField(labelWithString: "")
        textField.lineBreakMode = identifier.rawValue == "text" ? .byWordWrapping : .byTruncatingTail
        textField.maximumNumberOfLines = identifier.rawValue == "text" ? historyTextMaximumLines : 1
        textField.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(textField)
        cell.textField = textField

        if identifier.rawValue == "text" {
            NSLayoutConstraint.activate([
                textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                textField.topAnchor.constraint(equalTo: cell.topAnchor, constant: 8),
                textField.bottomAnchor.constraint(lessThanOrEqualTo: cell.bottomAnchor, constant: -8)
            ])
        } else {
            NSLayoutConstraint.activate([
                textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }

        switch identifier.rawValue {
        case "duration":
            textField.stringValue = formatDuration(item.durationSeconds)
            textField.textColor = .secondaryLabelColor
        case "app":
            textField.stringValue = displayApp(item.activeApp)
            textField.textColor = .secondaryLabelColor
        case "text":
            textField.stringValue = item.text
        default:
            return nil
        }
        return cell
    }

    private func actionCell(for item: HistoryItem, row: Int) -> NSView {
        let cell = NSTableCellView()
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fillEqually
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        let playButton = NSButton(title: "播放", target: self, action: #selector(playHistoryAudio(_:)))
        playButton.bezelStyle = .rounded
        playButton.controlSize = .small
        playButton.tag = row
        playButton.isEnabled = !item.allAudioPaths.isEmpty
        playButton.translatesAutoresizingMaskIntoConstraints = false

        let deleteButton = NSButton(title: "删除", target: self, action: #selector(deleteHistoryItem(_:)))
        deleteButton.bezelStyle = .rounded
        deleteButton.controlSize = .small
        deleteButton.tag = row
        deleteButton.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(playButton)
        stack.addArrangedSubview(deleteButton)
        cell.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            playButton.widthAnchor.constraint(equalToConstant: 66),
            deleteButton.widthAnchor.constraint(equalToConstant: 66)
        ])

        return cell
    }

    @objc private func historyChanged() {
        reloadHistory()
    }

    @objc private func dictionaryChanged() {
        reloadDictionary()
    }

    private func reloadHistory() {
        allHistoryItems = history.items
        applyHistoryFilter()
        refreshAutoDictionary()
    }

    private func applyHistoryFilter() {
        let query = historySearchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if query.isEmpty {
            historyItems = allHistoryItems
        } else {
            historyItems = allHistoryItems.filter { item in
                item.text.lowercased().contains(query)
                    || displayApp(item.activeApp).lowercased().contains(query)
                    || (item.activeApp ?? "").lowercased().contains(query)
            }
        }
        historyTableView.reloadData()
        emptyHistoryLabel.isHidden = !historyItems.isEmpty
    }

    private func refreshAutoDictionary() {
        autoDictionaryTerms = Array(DictionaryStore.shared.autoTerms.prefix(80))
        autoDictionaryCollectionView.reloadData()
    }

    private func editManualTerm(_ oldTerm: String) {
        guard let newTerm = promptForTerm(title: "修改手动词条", currentValue: oldTerm) else { return }
        var terms = DictionaryStore.shared.manualTerms.filter { $0 != oldTerm }
        terms.append(newTerm)
        DictionaryStore.shared.manualTerms = terms
        reloadDictionary()
    }

    private func deleteManualTerm(_ term: String) {
        DictionaryStore.shared.manualTerms = DictionaryStore.shared.manualTerms.filter { $0 != term }
        reloadDictionary()
    }

    private func editAutoTerm(_ oldTerm: String) {
        guard let newTerm = promptForTerm(title: "修改自动词条", currentValue: oldTerm) else { return }
        DictionaryStore.shared.renameAutoTerm(from: oldTerm, to: newTerm)
        refreshAutoDictionary()
    }

    private func deleteAutoTerm(_ term: String) {
        DictionaryStore.shared.deleteAutoTerm(term)
        refreshAutoDictionary()
    }

    private func promptForTerm(title: String, currentValue: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.alertStyle = .informational
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        let field = NSTextField(string: currentValue)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue
            .trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t"))
        return value.isEmpty ? nil : value
    }

    private func reloadDictionary() {
        manualDictionaryTerms = DictionaryStore.shared.manualTerms
        autoDictionaryTerms = Array(DictionaryStore.shared.autoTerms.prefix(80))
        manualDictionaryCollectionView.reloadData()
        autoDictionaryCollectionView.reloadData()
    }

    private func splitTerms(_ text: String) -> [String] {
        text
            .components(separatedBy: CharacterSet(charactersIn: ",，#\n\t "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    @objc private func copyHistoryText() {
        let row = historyTableView.clickedRow >= 0 ? historyTableView.clickedRow : historyTableView.selectedRow
        guard historyItems.indices.contains(row) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(historyItems[row].text, forType: .string)
    }

    @objc private func playSelectedHistoryAudio() {
        let row = historyTableView.clickedRow >= 0 ? historyTableView.clickedRow : historyTableView.selectedRow
        playHistoryAudio(at: row)
    }

    @objc private func playHistoryAudio(_ sender: NSButton) {
        playHistoryAudio(at: sender.tag)
    }

    @objc private func deleteHistoryItem(_ sender: NSButton) {
        guard historyItems.indices.contains(sender.tag) else { return }
        history.delete(id: historyItems[sender.tag].id)
    }

    private func playHistoryAudio(at row: Int) {
        guard historyItems.indices.contains(row) else {
            return
        }
        let audioPaths = historyItems[row].allAudioPaths
        guard !audioPaths.isEmpty else { return }

        let items = audioPaths.map { AVPlayerItem(url: URL(fileURLWithPath: $0)) }
        let player = AVQueuePlayer(items: items)
        audioPlayer = player
        player.play()
    }

    private func formatDuration(_ seconds: Double?) -> String {
        guard let seconds else { return "--:--" }
        let totalSeconds = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    private func chineseVariantTitle(_ value: String) -> String {
        switch value {
        case "traditional_taiwan":
            return "繁体中文（台湾）"
        case "traditional_hongkong":
            return "繁体中文（香港）"
        default:
            return "简体中文"
        }
    }

    private func chineseVariantValue(_ title: String) -> String {
        switch title {
        case "繁体中文（台湾）":
            return "traditional_taiwan"
        case "繁体中文（香港）":
            return "traditional_hongkong"
        default:
            return "simplified"
        }
    }

    private func outputModeTitle(_ value: String) -> String {
        switch value {
        case "verbatim":
            return "原样转写"
        case "brief":
            return "简短回复"
        case "formal":
            return "正式润色"
        default:
            return "智能听写与修正"
        }
    }

    private func outputModeValue(_ title: String) -> String {
        switch title {
        case "原样转写":
            return "verbatim"
        case "简短回复":
            return "brief"
        case "正式润色":
            return "formal"
        default:
            return "dictate"
        }
    }

    private func modelModeTitle(_ value: String) -> String {
        switch value {
        case "fast":
            return "快速模式"
        case "accurate":
            return "准确模式"
        default:
            return "自动模式"
        }
    }

    private func modelModeValue(_ title: String) -> String {
        switch title {
        case "快速模式":
            return "fast"
        case "准确模式":
            return "accurate"
        default:
            return "auto"
        }
    }

    private func displayApp(_ bundleID: String?) -> String {
        guard let bundleID, !bundleID.isEmpty, bundleID != "unknown" else { return "-" }
        return bundleID
            .split(separator: ".")
            .last
            .map(String.init) ?? bundleID
    }

    private func hotKeyDisplayString(for event: NSEvent) -> String {
        var parts: [String] = []
        let flags = event.modifierFlags
        if flags.contains(.control) { parts.append("Control") }
        if flags.contains(.option) { parts.append("Option") }
        if flags.contains(.shift) { parts.append("Shift") }
        if flags.contains(.command) { parts.append("Command") }

        let key: String
        if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            switch chars {
            case " ":
                key = "Space"
            case "\r":
                key = "Return"
            case "\u{1b}":
                key = "Escape"
            default:
                key = chars.uppercased()
            }
        } else {
            key = "KeyCode \(event.keyCode)"
        }
        parts.append(key)
        return parts.joined(separator: " + ")
    }
}

private final class DictionaryTagItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("DictionaryTagItem")

    private let pillView = NSView()
    private let label = NSTextField(labelWithString: "")
    private let deleteButton = NSButton(title: "×", target: nil, action: nil)
    private var onEdit: (() -> Void)?
    private var onDelete: (() -> Void)?

    override func loadView() {
        view = NSView()
        pillView.wantsLayer = true
        pillView.layer?.cornerRadius = 8
        pillView.translatesAutoresizingMaskIntoConstraints = false

        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        deleteButton.bezelStyle = .inline
        deleteButton.controlSize = .small
        deleteButton.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        deleteButton.target = self
        deleteButton.action = #selector(delete)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(pillView)
        pillView.addSubview(label)
        pillView.addSubview(deleteButton)

        let clickRecognizer = NSClickGestureRecognizer(target: self, action: #selector(edit))
        pillView.addGestureRecognizer(clickRecognizer)

        NSLayoutConstraint.activate([
            pillView.topAnchor.constraint(equalTo: view.topAnchor),
            pillView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pillView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pillView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            label.leadingAnchor.constraint(equalTo: pillView.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: pillView.centerYAnchor),

            deleteButton.trailingAnchor.constraint(equalTo: pillView.trailingAnchor, constant: -8),
            deleteButton.centerYAnchor.constraint(equalTo: pillView.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 18)
        ])
    }

    func configure(text: String, color: NSColor, onEdit: @escaping () -> Void, onDelete: @escaping () -> Void) {
        label.stringValue = text
        label.textColor = .labelColor
        pillView.layer?.backgroundColor = color.cgColor
        self.onEdit = onEdit
        self.onDelete = onDelete
    }

    @objc private func edit() {
        onEdit?()
    }

    @objc private func delete() {
        onDelete?()
    }
}
