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
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 440),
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

        let titleLabel = NSTextField(labelWithString: "WebSocket")
        titleLabel.font = NSFont.systemFont(ofSize: 17, weight: .semibold)

        let hintLabel = NSTextField(labelWithString: "URL 可填写 127.0.0.1 或完整 ws:// 地址；填写完整地址时端口会被忽略。")
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.lineBreakMode = .byWordWrapping
        hintLabel.maximumNumberOfLines = 2

        hostField.stringValue = settings.host
        hostField.placeholderString = "127.0.0.1 或 ws://127.0.0.1:8765?token=..."

        portField.stringValue = settings.port
        portField.placeholderString = "8765"

        tokenField.stringValue = settings.token
        tokenField.placeholderString = "可选"

        let saveButton = NSButton(
            title: "Save",
            target: self,
            action: #selector(save)
        )
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"

        let cancelButton = NSButton(
            title: "Cancel",
            target: self,
            action: #selector(cancel)
        )
        cancelButton.bezelStyle = .rounded

        let buttonRow = NSStackView(views: [cancelButton, saveButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8
        buttonRow.alignment = .centerY
        buttonRow.distribution = .gravityAreas

        let wsForm = NSGridView(views: [
            [NSTextField(labelWithString: "URL"), hostField],
            [NSTextField(labelWithString: "Port"), portField],
            [NSTextField(labelWithString: "Token"), tokenField]
        ])
        wsForm.column(at: 0).xPlacement = .trailing
        wsForm.column(at: 1).width = 300
        wsForm.rowSpacing = 10
        wsForm.columnSpacing = 12

        // Separator
        let separator = NSBox()
        separator.boxType = .separator

        // Gold Price section
        let goldTitleLabel = NSTextField(labelWithString: "Gold Price (AllTick)")
        goldTitleLabel.font = NSFont.systemFont(ofSize: 17, weight: .semibold)

        let goldHintLabel = NSTextField(labelWithString: "填入 AllTick Token 后通过 WebSocket 实时订阅金价。Symbol 默认 GOLD（贵金属），Token 申请见 alltick.co。Token 留空则不订阅金价。")
        goldHintLabel.textColor = .secondaryLabelColor
        goldHintLabel.lineBreakMode = .byWordWrapping
        goldHintLabel.maximumNumberOfLines = 3

        alltickTokenField.stringValue = settings.alltickToken
        alltickTokenField.placeholderString = "AllTick Token（必填）"

        alltickSymbolField.stringValue = settings.alltickSymbol
        alltickSymbolField.placeholderString = "GOLD"

        alltickURLField.stringValue = settings.alltickURL
        alltickURLField.placeholderString = "wss://quote.alltick.co/quote-b-ws-api"

        let goldForm = NSGridView(views: [
            [NSTextField(labelWithString: "Token"), alltickTokenField],
            [NSTextField(labelWithString: "Symbol"), alltickSymbolField],
            [NSTextField(labelWithString: "URL"), alltickURLField]
        ])
        goldForm.column(at: 0).xPlacement = .trailing
        goldForm.column(at: 1).width = 300
        goldForm.rowSpacing = 10
        goldForm.columnSpacing = 12

        let stack = NSStackView(views: [titleLabel, hintLabel, wsForm, separator, goldTitleLabel, goldHintLabel, goldForm, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 20),
            buttonRow.trailingAnchor.constraint(equalTo: stack.trailingAnchor)
        ])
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
    private var webSocketTask: URLSessionWebSocketTask?
    private lazy var urlSession = URLSession(configuration: .default)

    // 独立的 AllTick 金价 WebSocket 连接，与 profit 的 webSocketTask 互不影响。
    private var goldSocketTask: URLSessionWebSocketTask?
    private var goldHeartbeatTimer: Timer?
    private var goldReconnectAttempts = 0
    private var goldSeqID = 0

    private var lastGoldPrice: Double?
    private var lastProfitText: String?
    private var lastProfitColor: NSColor = .labelColor

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        configureMenu()
        refreshStatusDisplay()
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
        webSocketTask?.cancel(with: .goingAway, reason: nil)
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
                self?.connect()
                self?.connectGold()
            }
        }

        settingsWindowController?.update(settings: settings)
        settingsWindowController?.showWindow(nil)
        settingsWindowController?.window?.center()
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func reconnect() {
        connect()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func connect() {
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        connectionItem.title = "Connecting"
        lastProfitText = nil
        refreshStatusDisplay()

        guard let url = settings.webSocketURL else {
            connectionItem.title = "Invalid URL"
            return
        }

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
                    self.connectionItem.title = "Connected"
                    self.handle(message)
                    self.receiveNextMessage(from: task)
                case .failure:
                    self.connectionItem.title = "Disconnected"
                    self.lastProfitText = nil
                    self.refreshStatusDisplay()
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

        if let gold = lastGoldPrice {
            let goldStr = String(format: "%.2f", gold)
            result.append(NSAttributedString(string: "XAU \(goldStr)", attributes: [
                .foregroundColor: NSColor.labelColor,
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            ]))
            if lastProfitText != nil {
                result.append(NSAttributedString(string: "  ·  ", attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                ]))
            }
        }

        if let profit = lastProfitText {
            result.append(NSAttributedString(string: profit, attributes: [
                .foregroundColor: lastProfitColor,
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            ]))
        } else if lastGoldPrice == nil {
            result.append(NSAttributedString(string: "--", attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            ]))
        }

        button.attributedTitle = result
    }

    // MARK: - AllTick gold price (independent WebSocket)

    /// 建立独立的 AllTick WebSocket 连接并订阅金价。token 留空则不订阅。
    private func connectGold() {
        disconnectGold()

        guard let url = settings.alltickWebSocketURL else {
            lastGoldPrice = nil
            refreshStatusDisplay()
            return
        }

        let task = urlSession.webSocketTask(with: url)
        goldSocketTask = task
        goldReconnectAttempts = 0
        task.resume()
        sendGoldSubscribe()
        startGoldHeartbeat()
        receiveGoldMessage()
    }

    private func disconnectGold() {
        goldHeartbeatTimer?.invalidate()
        goldHeartbeatTimer = nil
        goldSocketTask?.cancel(with: .goingAway, reason: nil)
        goldSocketTask = nil
    }

    /// 发送订阅最新成交价请求 (cmd_id 22004) 与心跳请求 (cmd_id 22000) 共用本编码路径。
    private func sendGoldEnvelope(cmdID: Int, tracePrefix: String, data: Data) {
        guard let task = goldSocketTask else { return }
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
            if error != nil {
                Task { @MainActor [weak self] in self?.scheduleGoldReconnect() }
            }
        }
    }

    private func sendGoldSubscribe() {
        let symbol = settings.alltickSymbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? AppSettings.defaults.alltickSymbol
            : settings.alltickSymbol
        let body = AllTickSubscribeData(symbol_list: [AllTickSymbol(code: symbol)])
        guard let data = try? JSONEncoder().encode(body) else { return }
        sendGoldEnvelope(cmdID: 22004, tracePrefix: "gold", data: data)
    }

    private func startGoldHeartbeat() {
        goldHeartbeatTimer?.invalidate()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.sendGoldHeartbeat() }
        }
        // Run-loop common mode keeps the heartbeat firing while the settings window / menu has the run loop.
        RunLoop.main.add(timer, forMode: .common)
        goldHeartbeatTimer = timer
    }

    private func sendGoldHeartbeat() {
        guard let data = "{}".data(using: .utf8) else { return }
        sendGoldEnvelope(cmdID: 22000, tracePrefix: "heart", data: data)
    }

    private func receiveGoldMessage() {
        guard let task = goldSocketTask else { return }
        task.receive { [weak self, weak task] result in
            Task { @MainActor in
                guard let self else { return }
                guard let task, self.goldSocketTask === task else { return }

                switch result {
                case .success(let message):
                    self.handleGold(message)
                    self.receiveGoldMessage()
                case .failure:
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

        // 22998 实时 tick 推送：data.price 为字符串报价。其余应答 (22001/22005) 忽略。
        guard let env = try? JSONDecoder().decode(AllTickEnvelope<AllTickTickData>.self, from: data),
              env.cmd_id == 22998,
              let priceStr = env.data?.price,
              let price = Double(priceStr) else { return }
        lastGoldPrice = price
        refreshStatusDisplay()
    }

    /// 指数退避重连，上限 30 秒；重连成功后自动重订阅并发心跳。
    private func scheduleGoldReconnect() {
        disconnectGold()
        lastGoldPrice = nil
        refreshStatusDisplay()

        guard settings.alltickWebSocketURL != nil else { return } // token 被清空则不再重连
        let delay = min(pow(2.0, Double(goldReconnectAttempts)), 30.0)
        goldReconnectAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.connectGold()
        }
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
