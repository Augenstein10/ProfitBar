import AppKit
import Foundation

private struct ProfitMessage: Decodable {
    let profit: Double
    let currency: String?
}

/// AllTick WebSocket 通用标准头。请求和应答共用这套外层结构，data 体随接口变化。
private struct AllTickEnvelope<T: Decodable>: Decodable {
    let cmd_id: Int?
    let seq_id: Int?
    let trace: String?
    let data: T?
}

/// 订阅最新成交价请求体 (cmd_id 22004)。
private struct AllTickSubscribeData: Codable {
    let symbol_list: [AllTickSymbol]
}

private struct AllTickSymbol: Codable {
    let code: String
}

/// 实时 tick 推送体 (cmd_id 22998)。price 为字符串形式报价值。
private struct AllTickTickData: Decodable {
    let code: String?
    let price: String?
}

private enum SettingsKeys {
    static let host = "host"
    static let port = "port"
    static let token = "token"
    static let alltickToken = "alltickToken"
    static let alltickSymbol = "alltickSymbol"
    static let alltickURL = "alltickURL"
}

private struct AppSettings {
    var host: String
    var port: String
    var token: String
    var alltickToken: String
    var alltickSymbol: String
    var alltickURL: String

    static let defaults = AppSettings(
        host: "127.0.0.1",
        port: "8765",
        token: "vt-watch-secret",
        alltickToken: "",
        alltickSymbol: "GOLD",
        alltickURL: "wss://quote.alltick.co/quote-b-ws-api"
    )

    static func load() -> AppSettings {
        let d = UserDefaults.standard
        return AppSettings(
            host: d.string(forKey: SettingsKeys.host) ?? Self.defaults.host,
            port: d.string(forKey: SettingsKeys.port) ?? Self.defaults.port,
            token: d.string(forKey: SettingsKeys.token) ?? Self.defaults.token,
            alltickToken: d.string(forKey: SettingsKeys.alltickToken) ?? Self.defaults.alltickToken,
            alltickSymbol: {
                let v = d.string(forKey: SettingsKeys.alltickSymbol)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (v?.isEmpty ?? true) ? Self.defaults.alltickSymbol : v!
            }(),
            alltickURL: {
                let v = d.string(forKey: SettingsKeys.alltickURL)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (v?.isEmpty ?? true) ? Self.defaults.alltickURL : v!
            }()
        )
    }

    func save() {
        let d = UserDefaults.standard
        d.set(host, forKey: SettingsKeys.host)
        d.set(port, forKey: SettingsKeys.port)
        d.set(token, forKey: SettingsKeys.token)
        d.set(alltickToken, forKey: SettingsKeys.alltickToken)
        d.set(alltickSymbol, forKey: SettingsKeys.alltickSymbol)
        d.set(alltickURL, forKey: SettingsKeys.alltickURL)
    }

    var webSocketURL: URL? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedHost.hasPrefix("ws://") || trimmedHost.hasPrefix("wss://") {
            return URL(string: trimmedHost)
        }

        var components = URLComponents()
        components.scheme = "ws"
        components.host = trimmedHost.isEmpty ? Self.defaults.host : trimmedHost
        components.port = Int(trimmedPort)

        if !trimmedToken.isEmpty {
            components.queryItems = [
                URLQueryItem(name: "token", value: trimmedToken)
            ]
        }

        return components.url
    }

    /// AllTick 贵金属/外汇/加密货币 WebSocket 地址，自动追加 token query 参数。
    var alltickWebSocketURL: URL? {
        let trimmedToken = alltickToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return nil }

        let trimmedURL = alltickURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmedURL.isEmpty ? Self.defaults.alltickURL : trimmedURL

        // 已经手填了带 token 的完整 URL，直接用。
        if let comps = URLComponents(string: base),
           let tokenItem = comps.queryItems?.first(where: { $0.name == "token" }),
           let value = tokenItem.value, !value.isEmpty {
            return URL(string: base)
        }

        guard var components = URLComponents(string: base) else { return nil }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "token", value: trimmedToken))
        components.queryItems = items
        return components.url
    }
}

// MARK: - In-memory logger (ring buffer, capped at 1000 entries)

private enum LogLevel: Int {
    case info, warn, error

    var label: String {
        switch self {
        case .info: return "INFO"
        case .warn: return "WARN"
        case .error: return "ERROR"
        }
    }

    var color: NSColor {
        switch self {
        case .info: return .secondaryLabelColor
        case .warn: return NSColor.systemOrange
        case .error: return NSColor.systemRed
        }
    }
}

private struct LogEntry {
    let timestamp: String
    let level: LogLevel
    let message: String
}

@MainActor
private final class Logger {
    static let shared = Logger()

    private var entries: [LogEntry] = []
    private let capacity = 1000
    /// 日志窗口订阅追加事件；新增一条时回调。
    var onAppend: ((LogEntry) -> Void)?
    var onClear: (() -> Void)?

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private init() {}

    var snapshot: [LogEntry] { entries }

    func log(_ level: LogLevel, _ message: String) {
        let entry = LogEntry(timestamp: formatter.string(from: Date()), level: level, message: message)
        entries.append(entry)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        onAppend?(entry)
    }

    func info(_ message: String) { log(.info, message) }
    func warn(_ message: String) { log(.warn, message) }
    func error(_ message: String) { log(.error, message) }

    func clear() {
        entries.removeAll()
        onClear?()
    }
}

// MARK: - Logs window

@MainActor
private final class LogsWindowController: NSWindowController, NSWindowDelegate {
    private let textView = NSTextView()
    private let scrollView = NSScrollView()
    /// 拼接好的富文本存储；每条日志追加一行并着色。
    private let textStorage: NSTextStorage

    init() {
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        // 文本视图宽度跟随滚动视图，高度由内容撑开；超出则垂直滚动。
        textView.autoresizingMask = [.width]
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.size = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.isRichText = true
        textView.usesAdaptiveColorMappingForDarkAppearance = true

        textStorage = textView.textStorage ?? NSTextStorage()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let clearButton = NSButton(title: "Clear", target: nil, action: #selector(clear))
        clearButton.bezelStyle = .rounded
        clearButton.controlSize = .regular
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        let buttonRow = NSStackView(views: [clearButton])
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.distribution = .fill
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ProfitBar Logs"
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self
        clearButton.target = self

        guard let contentView = window.contentView else { return }
        contentView.addSubview(scrollView)
        contentView.addSubview(buttonRow)

        NSLayoutConstraint.activate([
            // 滚动视图：上下左右贴住 contentView，底部留出按钮行空间。
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            scrollView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            scrollView.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -10),

            // 按钮行：右下角，固定高度，内容宽度由按钮决定。
            buttonRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            buttonRow.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
            buttonRow.heightAnchor.constraint(equalToConstant: 24)
        ])

        // 灌入历史日志，再订阅增量追加。
        rebuildText()
        Logger.shared.onAppend = { [weak self] entry in
            self?.append(entry)
        }
        Logger.shared.onClear = { [weak self] in
            self?.rebuildText()
        }
    }

    required init?(coder: NSCoder) { nil }

    private func rebuildText() {
        textStorage.beginEditing()
        textStorage.deleteCharacters(in: NSRange(location: 0, length: textStorage.length))
        for entry in Logger.shared.snapshot {
            textStorage.append(attributeString(for: entry))
        }
        textStorage.endEditing()
        scrollToBottom()
    }

    private func append(_ entry: LogEntry) {
        textStorage.append(attributeString(for: entry))
        scrollToBottom()
    }

    private func attributeString(for entry: LogEntry) -> NSAttributedString {
        let line = "\(entry.timestamp)  \(entry.level.label)  \(entry.message)\n"
        let attr = NSMutableAttributedString(string: line, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: entry.level.color
        ])
        return attr
    }

    private func scrollToBottom() {
        let length = textStorage.length
        textView.scrollRangeToVisible(NSRange(location: length, length: 0))
    }

    @objc private func clear() {
        Logger.shared.clear()
    }

    func windowWillClose(_ notification: Notification) {
        // 断开回调，避免对已关闭窗口的富文本操作。
        Logger.shared.onAppend = nil
        Logger.shared.onClear = nil
    }
}

@MainActor
private final class SettingsWindowController: NSWindowController {
    private let hostField = NSTextField()
    private let portField = NSTextField()
    private let tokenField = NSTextField()
    private let alltickTokenField = NSTextField()
    private let alltickSymbolField = NSTextField()
    private let alltickURLField = NSTextField()
    private let onSave: (AppSettings) -> Void

    init(settings: AppSettings, onSave: @escaping (AppSettings) -> Void) {
        self.onSave = onSave

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 460),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ProfitBar Settings"
        window.isReleasedWhenClosed = false

        super.init(window: window)
        configureContent(settings: settings)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func update(settings: AppSettings) {
        hostField.stringValue = settings.host
        portField.stringValue = settings.port
        tokenField.stringValue = settings.token
        alltickTokenField.stringValue = settings.alltickToken
        alltickSymbolField.stringValue = settings.alltickSymbol
        alltickURLField.stringValue = settings.alltickURL
    }

    private func configureContent(settings: AppSettings) {
        guard let contentView = window?.contentView else {
            return
        }

        let contentMargin: CGFloat = 24

        // MARK: WebSocket section
        let wsTitleLabel = NSTextField(labelWithString: "WebSocket")
        wsTitleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)

        let wsHintLabel = NSTextField(labelWithString: "本地服务地址，可填 IP 或完整 ws:// 地址；填完整地址时端口被忽略。")
        configureHintLabel(wsHintLabel, maxLines: 2)

        hostField.stringValue = settings.host
        hostField.placeholderString = "127.0.0.1 或 ws://127.0.0.1:8765?token=..."
        portField.stringValue = settings.port
        portField.placeholderString = "8765"
        tokenField.stringValue = settings.token
        tokenField.placeholderString = "可选"

        let wsForm = makeForm(rows: [
            ("Host", hostField),
            ("Port", portField),
            ("Token", tokenField)
        ])

        // Separator
        let separator = NSBox()
        separator.boxType = .separator

        // MARK: Gold Price section
        let goldTitleLabel = NSTextField(labelWithString: "Gold Price · AllTick")
        goldTitleLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)

        let goldHintLabel = NSTextField(labelWithString: "填入 Token 后通过 WebSocket 实时订阅金价。Symbol 默认 GOLD（贵金属），Token 申请见 alltick.co；留空则不订阅。")
        configureHintLabel(goldHintLabel, maxLines: 3)

        alltickTokenField.stringValue = settings.alltickToken
        alltickTokenField.placeholderString = "AllTick Token（必填）"
        alltickSymbolField.stringValue = settings.alltickSymbol
        alltickSymbolField.placeholderString = "GOLD"
        alltickURLField.stringValue = settings.alltickURL
        alltickURLField.placeholderString = "wss://quote.alltick.co/quote-b-ws-api"

        let goldForm = makeForm(rows: [
            ("Token", alltickTokenField),
            ("Symbol", alltickSymbolField),
            ("URL", alltickURLField)
        ])

        // MARK: Buttons
        let saveButton = NSButton(title: "Save", target: self, action: #selector(save))
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancelButton.bezelStyle = .rounded

        let buttonRow = NSStackView(views: [cancelButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8
        buttonRow.alignment = .centerY
        buttonRow.distribution = .fill
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        // Stack：分组标题、提示、表单为一组；组与组之间用分隔线 + 额外留白区隔。
        // 通过设置行 priority 让弹性留白优先压缩，保证按钮始终居于底部。
        let wsGroup = NSStackView(views: [wsTitleLabel, wsHintLabel, wsForm])
        wsGroup.orientation = .vertical
        wsGroup.alignment = .leading
        wsGroup.spacing = 8

        let goldGroup = NSStackView(views: [goldTitleLabel, goldHintLabel, goldForm])
        goldGroup.orientation = .vertical
        goldGroup.alignment = .leading
        goldGroup.spacing = 8

        // 内容区：两组表单 + 分隔线，顶端固定，高度由内容撑开。
        let contentStack = NSStackView(views: [wsGroup, separator, goldGroup])
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 18
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        separator.translatesAutoresizingMaskIntoConstraints = false
        wsForm.translatesAutoresizingMaskIntoConstraints = false
        goldForm.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(contentStack)
        contentView.addSubview(buttonRow)

        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: contentMargin),
            contentStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -contentMargin),
            contentStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: contentMargin),

            separator.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            wsForm.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            goldForm.widthAnchor.constraint(equalTo: contentStack.widthAnchor),

            buttonRow.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: contentMargin),
            buttonRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -contentMargin),
            buttonRow.topAnchor.constraint(equalTo: contentStack.bottomAnchor, constant: 18),
            buttonRow.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -contentMargin)
        ])
    }

    /// 统一的多行提示文字样式：次要色、自动换行、不截断。
    private func configureHintLabel(_ label: NSTextField, maxLines: Int) {
        label.font = NSFont.systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = maxLines
        label.cell?.truncatesLastVisibleLine = false
        label.cell?.wraps = true
    }

    /// 构建“左对齐标签 + 右侧输入框”的行式表单。标签列固定宽 64，
    /// 输入框列填满剩余宽度，行距 8。所有设置项行共用同一套比例。
    private func makeForm(rows: [(String, NSTextField)]) -> NSGridView {
        let gridViews: [[NSView]] = rows.map { (title, field) in
            let label = NSTextField(labelWithString: title)
            label.alignment = .left
            label.textColor = .labelColor
            return [label, field]
        }
        let form = NSGridView(views: gridViews)
        form.column(at: 0).width = 64
        form.column(at: 0).xPlacement = .leading
        form.column(at: 1).xPlacement = .fill
        form.rowSpacing = 8
        form.columnSpacing = 10
        return form
    }

    @objc private func save() {
        let trimmedSymbol = alltickSymbolField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let symbol = trimmedSymbol.isEmpty ? AppSettings.defaults.alltickSymbol : trimmedSymbol
        let trimmedURL = alltickURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = trimmedURL.isEmpty ? AppSettings.defaults.alltickURL : trimmedURL
        let settings = AppSettings(
            host: hostField.stringValue,
            port: portField.stringValue,
            token: tokenField.stringValue,
            alltickToken: alltickTokenField.stringValue,
            alltickSymbol: symbol,
            alltickURL: url
        )
        settings.save()
        onSave(settings)
        window?.close()
    }

    @objc private func cancel() {
        window?.close()
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let connectionItem = NSMenuItem(title: "Connecting", action: nil, keyEquivalent: "")
    private var settings = AppSettings.load()
    private var settingsWindowController: SettingsWindowController?
    private var logsWindowController: LogsWindowController?
    private var webSocketTask: URLSessionWebSocketTask?
    private lazy var urlSession = URLSession(configuration: .default)

    // 独立的 AllTick 金价 WebSocket 连接，与 profit 的 webSocketTask 互不影响。
    private var goldSocketTask: URLSessionWebSocketTask?
    private var goldHeartbeatTimer: Timer?
    private var goldReconnectAttempts = 0
    private var goldSeqID = 0
    /// 连接代际号：每次 connectGold 自增，receive/send 回调据此判断自己是否已被取代。
    /// 自动重连是异步的，手动重连/设置变更可能在其间发生，靠它杜绝并发连接风暴。
    private var goldGeneration = 0
    /// 已调度但尚未触发的自动重连；手动 disconnect / 新一轮 connect 时取消之。
    private var goldPendingReconnect: DispatchWorkItem?

    private var lastGoldPrice: Double?
    private var lastProfitText: String?
    private var lastProfitColor: NSColor = .labelColor
    private var profitConnected = false

    /// profit WS 是否启用（配置出合法 URL 即视为启用，决定状态栏 profit 位是否占位 "--"）。
    private var profitWebServiceActive: Bool {
        settings.webSocketURL != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        configureMenu()
        refreshStatusDisplay()
        Logger.shared.info("ProfitBar 启动")
        connect()
        connectGold()
    }

    /// A menu bar with an Edit menu is required for copy/cut/paste/select-all
    /// (and the Services submenu) to work in NSTextField fields. Without it the
    /// keyboard shortcuts and paste menu items find no responder and do nothing.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit ProfitBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu

        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "\u{8}"))
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }

    func applicationWillTerminate(_ notification: Notification) {
        Logger.shared.info("ProfitBar 退出")
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        cancelGoldPendingReconnect()
        disconnectGold()
    }

    private func configureMenu() {
        guard let button = statusItem.button else {
            return
        }

        button.toolTip = "ProfitBar"

        let menu = NSMenu()
        menu.addItem(connectionItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(
            NSMenuItem(
                title: "Settings...",
                action: #selector(showSettings),
                keyEquivalent: ","
            )
        )
        menu.addItem(
            NSMenuItem(
                title: "Logs...",
                action: #selector(showLogs),
                keyEquivalent: "l"
            )
        )
        menu.addItem(
            NSMenuItem(
                title: "Reconnect",
                action: #selector(reconnect),
                keyEquivalent: "r"
            )
        )
        menu.addItem(
            NSMenuItem(
                title: "Quit",
                action: #selector(quit),
                keyEquivalent: "q"
            )
        )
        statusItem.menu = menu
    }

    @objc private func showSettings() {
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(settings: settings) { [weak self] newSettings in
                self?.settings = newSettings
                Logger.shared.info("设置已保存，正在重连")
                self?.connect()
                self?.connectGold()
            }
        }

        settingsWindowController?.update(settings: settings)
        settingsWindowController?.showWindow(nil)
        settingsWindowController?.window?.center()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showLogs() {
        if logsWindowController == nil {
            logsWindowController = LogsWindowController()
        }
        logsWindowController?.showWindow(nil)
        logsWindowController?.window?.center()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func reconnect() {
        Logger.shared.info("手动重连 profit 与金价")
        connect()
        connectGold()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func connect() {
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        connectionItem.title = "Connecting"
        lastProfitText = nil
        profitConnected = false
        refreshStatusDisplay()

        guard let url = settings.webSocketURL else {
            connectionItem.title = "Invalid URL"
            Logger.shared.error("Profit 连接失败：无效 URL")
            return
        }

        Logger.shared.info("Profit 连接中: \(url.absoluteString)")
        let task = urlSession.webSocketTask(with: url)
        webSocketTask = task
        task.resume()
        receiveNextMessage(from: task)
    }

    private func receiveNextMessage(from task: URLSessionWebSocketTask) {
        task.receive { [weak self, weak task] result in
            guard let self, let task else {
                return
            }

            Task { @MainActor in
                guard self.webSocketTask === task else {
                    return
                }

                switch result {
                case .success(let message):
                    if !self.profitConnected {
                        self.profitConnected = true
                        Logger.shared.info("Profit 已连接")
                    }
                    self.connectionItem.title = "Connected"
                    self.handle(message)
                    self.receiveNextMessage(from: task)
                case .failure(let error):
                    self.connectionItem.title = "Disconnected"
                    self.lastProfitText = nil
                    self.profitConnected = false
                    self.refreshStatusDisplay()
                    Logger.shared.warn("Profit 连接断开: \(error.localizedDescription)")
                }
            }
        }
    }

    private func handle(_ message: URLSessionWebSocketTask.Message) {
        let data: Data?

        switch message {
        case .string(let text):
            data = text.data(using: .utf8)
        case .data(let payload):
            data = payload
        @unknown default:
            data = nil
        }

        guard
            let data,
            let profitMessage = try? JSONDecoder().decode(ProfitMessage.self, from: data)
        else {
            Logger.shared.warn("Profit 消息解析失败")
            return
        }

        let profit = profitMessage.profit
        let sign = profit > 0 ? "+" : ""
        lastProfitText = "\(sign)\(String(format: "%.2f", profit))"
        lastProfitColor = profit > 0 ? .systemGreen : profit < 0 ? .systemRed : .labelColor
        refreshStatusDisplay()
    }

    private func refreshStatusDisplay() {
        guard let button = statusItem.button else { return }
        let result = NSMutableAttributedString()

        // 金价位：有报价显示数值，连接中/未拿到时用 "XAU --" 占位（前提是金价订阅已启用，
        // 即 alltickWebSocketURL 非空——token 被清空时这才整段不显示）。
        let goldEnabled = settings.alltickWebSocketURL != nil
        if goldEnabled {
            let goldStr: String
            if let gold = lastGoldPrice {
                goldStr = "XAU \(String(format: "%.2f", gold))"
            } else {
                goldStr = "XAU --"
            }
            result.append(NSAttributedString(string: goldStr, attributes: [
                .foregroundColor: NSColor.labelColor,
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            ]))
            if lastProfitText != nil || profitWebServiceActive {
                result.append(NSAttributedString(string: "  ·  ", attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                ]))
            }
        }

        // profit 位：有盈亏显示带色数值，连接中/未拿到时用 "--" 占位。
        if let profit = lastProfitText {
            result.append(NSAttributedString(string: profit, attributes: [
                .foregroundColor: lastProfitColor,
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            ]))
        } else if profitWebServiceActive {
            result.append(NSAttributedString(string: "--", attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            ]))
        }

        button.attributedTitle = result
    }

    // MARK: - AllTick gold price (independent WebSocket)

    /// 建立独立的 AllTick WebSocket 连接并订阅金价。token 留空则不订阅。
    /// 每次（重新）连接自增代际号：旧 task 的 in-flight 回调据此识别自己已作废。
    private func connectGold() {
        cancelGoldPendingReconnect()
        disconnectGold()
        goldGeneration += 1
        let generation = goldGeneration

        let symbol = settings.alltickSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AppSettings.defaults.alltickSymbol
            : settings.alltickSymbol

        guard let url = settings.alltickWebSocketURL else {
            lastGoldPrice = nil
            refreshStatusDisplay()
            Logger.shared.info("金价未订阅（AllTick Token 为空）")
            return
        }

        Logger.shared.info("AllTick 连接中（symbol: \(symbol)）")
        let task = urlSession.webSocketTask(with: url)
        goldSocketTask = task
        goldReconnectAttempts = 0
        task.resume()
        sendGoldSubscribe(generation: generation)
        startGoldHeartbeat(generation: generation)
        receiveGoldMessage(generation: generation)
    }

    private func disconnectGold() {
        goldHeartbeatTimer?.invalidate()
        goldHeartbeatTimer = nil
        goldSocketTask?.cancel(with: .goingAway, reason: nil)
        goldSocketTask = nil
    }

    /// 取消尚未触发的自动重连（手动重连 / 设置变更 / 退出时调用，防止旧重连再次建连）。
    private func cancelGoldPendingReconnect() {
        goldPendingReconnect?.cancel()
        goldPendingReconnect = nil
    }

    /// 发送订阅最新成交价请求 (cmd_id 22004) 与心跳请求 (cmd_id 22000) 共用本编码路径。
    /// 仅当发送时所在代际仍为当前代际、且非我方主动取消时，失败才触发自动重连。
    private func sendGoldEnvelope(cmdID: Int, tracePrefix: String, data: Data, generation: Int) {
        guard let task = goldSocketTask, generation == goldGeneration else { return }
        goldSeqID += 1
        let envelope: [String: Any] = [
            "cmd_id": cmdID,
            "seq_id": goldSeqID,
            "trace": "\(tracePrefix)-\(goldSeqID)",
            "data": (try? JSONSerialization.jsonObject(with: data)) as Any
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: envelope),
              let text = String(data: payload, encoding: .utf8) else { return }
        task.send(.string(text)) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard generation == self.goldGeneration else { return } // 已被新连接取代，丢弃
                if let error {
                    // 取消是主动重连/断开导致的，属正常流程，不重连也不记错。
                    let nsError = error as NSError
                    if nsError.code == NSURLErrorCancelled {
                        return
                    }
                    Logger.shared.error("AllTick 发送失败: \(error.localizedDescription)")
                    self.scheduleGoldReconnect()
                }
            }
        }
    }

    private func sendGoldSubscribe(generation: Int) {
        let symbol = settings.alltickSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AppSettings.defaults.alltickSymbol
            : settings.alltickSymbol
        let body = AllTickSubscribeData(symbol_list: [AllTickSymbol(code: symbol)])
        guard let data = try? JSONEncoder().encode(body) else { return }
        sendGoldEnvelope(cmdID: 22004, tracePrefix: "gold", data: data, generation: generation)
    }

    private func startGoldHeartbeat(generation: Int) {
        goldHeartbeatTimer?.invalidate()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.sendGoldHeartbeat(generation: generation) }
        }
        // Run-loop common mode keeps the heartbeat firing while the settings window / menu has the run loop.
        RunLoop.main.add(timer, forMode: .common)
        goldHeartbeatTimer = timer
    }

    private func sendGoldHeartbeat(generation: Int) {
        guard generation == goldGeneration else { return } // 旧代际的心跳不再发送
        guard let data = "{}".data(using: .utf8) else { return }
        sendGoldEnvelope(cmdID: 22000, tracePrefix: "heart", data: data, generation: generation)
    }

    private func receiveGoldMessage(generation: Int) {
        guard let task = goldSocketTask, generation == goldGeneration else { return }
        task.receive { [weak self, weak task] result in
            Task { @MainActor in
                guard let self else { return }
                guard let task, self.goldSocketTask === task, generation == self.goldGeneration else { return }

                switch result {
                case .success(let message):
                    self.handleGold(message)
                    self.receiveGoldMessage(generation: generation)
                case .failure(let error):
                    let nsError = error as NSError
                    if nsError.code == NSURLErrorCancelled { return } // 主动关闭，不重连
                    Logger.shared.warn("AllTick 连接断开: \(error.localizedDescription)")
                    self.scheduleGoldReconnect()
                }
            }
        }
    }

    private func handleGold(_ message: URLSessionWebSocketTask.Message) {
        let data: Data?
        switch message {
        case .string(let text): data = text.data(using: .utf8)
        case .data(let payload): data = payload
        @unknown default: data = nil
        }
        guard let data else { return }

        // 优先解 envelope：拿到 cmd_id 是判别“推送 vs 应答”的依据。
        guard let env = try? JSONDecoder().decode(AllTickEnvelope<AllTickTickData>.self, from: data) else {
            Logger.shared.warn("AllTick 推送解析失败（非 JSON）")
            return
        }
        guard env.cmd_id == 22998 else { return } // 心跳应答 22001 / 订阅应答 22005 等静默忽略

        guard let priceStr = env.data?.price, let price = Double(priceStr) else {
            Logger.shared.warn("AllTick 推送解析失败（price 缺失或非数字）")
            return
        }

        let isFirstQuote = lastGoldPrice == nil
        lastGoldPrice = price
        refreshStatusDisplay()
        if isFirstQuote {
            Logger.shared.info("金价首条报价: \(String(format: "%.2f", price))")
        }
    }

    /// 指数退避重连，上限 30 秒；重连由可取消的 DispatchWorkItem 调度，
    /// 触发前若已有更新的 connect 发生（代际号变化），本次重连自动作废，杜绝并发连接风暴。
    private func scheduleGoldReconnect() {
        cancelGoldPendingReconnect() // 丢弃尚未触发的旧重连，只保留最新一次
        disconnectGold()
        lastGoldPrice = nil
        refreshStatusDisplay()

        guard settings.alltickWebSocketURL != nil else { return } // token 被清空则不再重连
        let delay = min(pow(2.0, Double(goldReconnectAttempts)), 30.0)
        goldReconnectAttempts += 1
        Logger.shared.warn("AllTick 将在 \(Int(delay))s 后第 \(goldReconnectAttempts) 次重连")

        let scheduledGeneration = goldGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.goldGeneration == scheduledGeneration else { return } // 期间发生过手动重连/设置变更，放弃
            self.connectGold()
        }
        goldPendingReconnect = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

@main
private struct ProfitBarApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared

        // Single-instance guard: if a ProfitBar is already running, bring it
        // to the front and exit this duplicate. Prevents leftover status-bar
        // items / stale no-profit processes when re-opening the app.
        let bundleID = "local.vt-watch.ProfitBar"
        let myPid = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if let existing = running.first(where: { $0.processIdentifier != myPid }) {
            existing.activate(options: [.activateAllWindows])
            // exit this duplicate immediately; only the original instance stays
            exit(0)
        }

        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
