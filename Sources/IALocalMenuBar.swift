import AppKit
import Foundation

enum TrafficMode: String {
    case green
    case yellow
    case red
}

struct OllamaPSResponse: Decodable {
    let models: [OllamaLoadedModel]
}

struct OllamaLoadedModel: Decodable {
    let name: String
    let size: Int64?
    let size_vram: Int64?
    let context_length: Int?
    let expires_at: String?
}

struct AppState: Equatable {
    var mode: TrafficMode = .red
    var isSwitching: Bool = false
    var activeModel: String = "gemma3:4b"
    var isModelLoaded: Bool = false
    var vramBytes: Int64 = 0
    var contextLength: Int = 8192
    var usedTokens: Int = 0
    var expiresAtSeconds: Int? = nil
    var installedModels: [String] = ["gemma3:4b"]
    var launchAtLogin: Bool = false
    var lanEnabled: Bool = false
    var lanIP: String = "127.0.0.1"
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    private var isMenuOpen = false

    private var greenItem: NSMenuItem!
    private var yellowItem: NSMenuItem!
    private var redItem: NSMenuItem!

    private var modelInfoItem: NSMenuItem!
    private var contextInfoItem: NSMenuItem!
    private var memoryInfoItem: NSMenuItem!
    private var timerInfoItem: NSMenuItem!

    private var modelMenuItem: NSMenuItem!
    private let modelSubmenu = NSMenu()
    private var unloadItem: NSMenuItem!
    private var lanToggleItem: NSMenuItem!
    private var lanCopyItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var quitItem: NSMenuItem!

    private var state = AppState()
    private var lastAppliedState: AppState? = nil
    private var pollTimer: Timer?
    private let workQueue = DispatchQueue(label: "local.ia-local.menubar.worker", qos: .utility)

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 1.5
        cfg.timeoutIntervalForResource = 2.0
        return URLSession(configuration: cfg)
    }()

    private lazy var cliPath: String = {
        if let bundled = Bundle.main.path(forResource: "ia-local", ofType: nil),
           FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        return NSString(string: "~/.local/bin/ia-local").expandingTildeInPath
    }()

    private let modeFile = "/tmp/ollama-ia-local.mode"
    private let logFile = "/tmp/ollama-ia-local.log"
    private let configModelFile = NSString(string: "~/.config/ia-local/model").expandingTildeInPath
    private let configLanFile = NSString(string: "~/.config/ia-local/lan").expandingTildeInPath
    private let launchAgentLabel = "local.ia-local.menubar"
    private let launchAgentPath = NSString(string: "~/Library/LaunchAgents/local.ia-local.menubar.plist").expandingTildeInPath

    private var lastLogMTime: Date? = nil
    private var cachedLogTokens: Int = 0
    private var lastLoadedModelName: String? = nil
    private var logFloorOffset: UInt64 = 0

    private let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private let numberFormatter: NumberFormatter = {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.groupingSeparator = ","
        return nf
    }()

    private lazy var dotGreen = makeDotImage(color: NSColor(calibratedRed: 0.16, green: 0.80, blue: 0.25, alpha: 1.0))
    private lazy var dotYellow = makeDotImage(color: NSColor(calibratedRed: 1.00, green: 0.78, blue: 0.00, alpha: 1.0))
    private lazy var dotRed = makeDotImage(color: NSColor(calibratedRed: 1.00, green: 0.23, blue: 0.19, alpha: 1.0))
    private lazy var dotBusy = makeDotImage(color: NSColor.systemGray)

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bundleId = Bundle.main.bundleIdentifier ?? "local.ia-local.menubar"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        if running.count > 1 {
            NSApplication.shared.terminate(nil)
            return
        }

        setupStatusItem()
        refreshState(forceLogRead: true)
        schedulePolling()

        // Keep LSUIElement=false in Info.plist so macOS MenuBarAgent finishes registering
        // the status-item scene as visible, then switch to .accessory to hide the Dock icon.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            NSApplication.shared.setActivationPolicy(.accessory)
        }
    }

    private func makeDotImage(color: NSColor) -> NSImage {
        let size = NSSize(width: 11, height: 11)
        let img = NSImage(size: size, flipped: false) { rect in
            let inset = rect.insetBy(dx: 1.0, dy: 1.0)
            let path = NSBezierPath(ovalIn: inset)
            color.setFill()
            path.fill()
            NSColor.black.withAlphaComponent(0.22).setStroke()
            path.lineWidth = 0.65
            path.stroke()
            return true
        }
        img.isTemplate = false
        return img
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem?.button {
            button.imagePosition = .imageLeading
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.image = dotRed
            button.title = " OFF"
            button.toolTip = "IA Local"
        }

        menu.delegate = self
        menu.autoenablesItems = false

        greenItem = NSMenuItem(
            title: "Verde — Siempre activa (investigación)",
            action: #selector(selectGreen),
            keyEquivalent: ""
        )
        greenItem.target = self
        greenItem.image = dotGreen
        menu.addItem(greenItem)

        yellowItem = NSMenuItem(
            title: "Amarillo — Espera (descarga en 5 min)",
            action: #selector(selectYellow),
            keyEquivalent: ""
        )
        yellowItem.target = self
        yellowItem.image = dotYellow
        menu.addItem(yellowItem)

        redItem = NSMenuItem(
            title: "Rojo — Apagada (0% RAM / CPU)",
            action: #selector(selectRed),
            keyEquivalent: ""
        )
        redItem.target = self
        redItem.image = dotRed
        redItem.state = .on
        menu.addItem(redItem)

        menu.addItem(NSMenuItem.separator())

        modelInfoItem = NSMenuItem(title: "Modelo: gemma3:4b", action: nil, keyEquivalent: "")
        modelInfoItem.isEnabled = false
        menu.addItem(modelInfoItem)

        contextInfoItem = NSMenuItem(title: "Contexto: 0 / 8,192 (0%)", action: nil, keyEquivalent: "")
        contextInfoItem.isEnabled = false
        menu.addItem(contextInfoItem)

        memoryInfoItem = NSMenuItem(title: "GPU / RAM: 0 MB (apagada)", action: nil, keyEquivalent: "")
        memoryInfoItem.isEnabled = false
        menu.addItem(memoryInfoItem)

        timerInfoItem = NSMenuItem(title: "Estado: Apagada totalmente", action: nil, keyEquivalent: "")
        timerInfoItem.isEnabled = false
        menu.addItem(timerInfoItem)

        menu.addItem(NSMenuItem.separator())

        modelMenuItem = NSMenuItem(title: "Cambiar modelo", action: nil, keyEquivalent: "")
        modelMenuItem.submenu = modelSubmenu
        let defaultModelItem = NSMenuItem(title: "gemma3:4b", action: #selector(selectModel(_:)), keyEquivalent: "")
        defaultModelItem.target = self
        defaultModelItem.representedObject = "gemma3:4b"
        defaultModelItem.state = .on
        modelSubmenu.addItem(defaultModelItem)
        menu.addItem(modelMenuItem)

        unloadItem = NSMenuItem(title: "Liberar RAM ahora", action: #selector(unloadRAM), keyEquivalent: "")
        unloadItem.target = self
        unloadItem.isEnabled = false
        menu.addItem(unloadItem)

        lanToggleItem = NSMenuItem(title: "Exponer en red local (LAN)", action: #selector(toggleLAN), keyEquivalent: "")
        lanToggleItem.target = self
        menu.addItem(lanToggleItem)

        lanCopyItem = NSMenuItem(title: "Copiar URL LAN (desactivada)", action: #selector(copyLANURL), keyEquivalent: "")
        lanCopyItem.target = self
        lanCopyItem.isEnabled = false
        menu.addItem(lanCopyItem)

        loginItem = NSMenuItem(title: "Abrir icono al iniciar Mac", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)

        menu.addItem(NSMenuItem.separator())

        quitItem = NSMenuItem(title: "Salir y apagar IA", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        applyUI(force: false)
    }

    private func schedulePolling() {
        pollTimer?.invalidate()
        let interval: TimeInterval = (state.mode == .red && !state.isSwitching) ? 6.0 : 2.5
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.refreshState(forceLogRead: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func isOllamaProcessRunning() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        proc.arguments = ["-x", "ollama"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func getLocalLANIP() -> String {
        var address = "127.0.0.1"
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return address }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let iface = ptr.pointee
            let addrFamily = iface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: iface.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(
                        iface.ifa_addr,
                        socklen_t(iface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    ) == 0 {
                        let ip = String(cString: hostname)
                        if !ip.isEmpty && ip != "127.0.0.1" {
                            address = ip
                            if name == "en0" { break }
                        }
                    }
                }
            }
        }
        return address
    }

    private func readDefaultModel() -> String {
        if let content = try? String(contentsOfFile: configModelFile, encoding: .utf8) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "gemma3:4b"
    }

    private func discoverInstalledModels() -> [String] {
        let base = NSString(string: "~/.ollama/models/manifests/registry.ollama.ai/library").expandingTildeInPath
        let fm = FileManager.default
        guard let families = try? fm.contentsOfDirectory(atPath: base) else {
            return [readDefaultModel()]
        }
        var found: [String] = []
        for family in families.sorted() {
            let familyPath = (base as NSString).appendingPathComponent(family)
            if let tags = try? fm.contentsOfDirectory(atPath: familyPath) {
                for tag in tags.sorted() where !tag.hasPrefix(".") {
                    found.append("\(family):\(tag)")
                }
            }
        }
        return found.isEmpty ? [readDefaultModel()] : found
    }

    private func readConfiguredMode() -> TrafficMode {
        if let content = try? String(contentsOfFile: modeFile, encoding: .utf8) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if let m = TrafficMode(rawValue: trimmed) { return m }
        }
        return .yellow
    }

    private func parseLatestTokensFromLog(force: Bool) -> Int {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: logFile),
              let mtime = attrs[.modificationDate] as? Date else {
            return 0
        }
        if !force, let prev = lastLogMTime, prev == mtime {
            return cachedLogTokens
        }
        lastLogMTime = mtime

        guard let fh = FileHandle(forReadingAtPath: logFile) else { return cachedLogTokens }
        defer { try? fh.close() }

        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        if fileSize < logFloorOffset {
            logFloorOffset = 0
        }
        let maxRead: UInt64 = 65536
        let startOffset = max(logFloorOffset, fileSize > maxRead ? fileSize - maxRead : 0)
        if startOffset >= fileSize {
            cachedLogTokens = 0
            return 0
        }
        try? fh.seek(toOffset: startOffset)
        let data = fh.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return cachedLogTokens }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        for rawLine in lines.reversed() {
            let line = String(rawLine)
            if line.contains("stop processing: n_tokens =") {
                if let val = extractInt(after: "n_tokens =", in: line) {
                    cachedLogTokens = val
                    return val
                }
            } else if line.contains("task.n_tokens =") {
                if let val = extractInt(after: "task.n_tokens =", in: line) {
                    cachedLogTokens = val
                    return val
                }
            } else if line.contains("prefix_cache.go") && line.contains("total=") {
                if let val = extractInt(after: "total=", in: line) {
                    cachedLogTokens = val
                    return val
                }
            } else if line.contains("server_run_i: model loaded")
                || line.contains("mlx runner is ready")
                || line.contains("Listening on ") {
                cachedLogTokens = 0
                return 0
            }
        }
        return cachedLogTokens
    }

    private func extractInt(after marker: String, in line: String) -> Int? {
        guard let range = line.range(of: marker) else { return nil }
        let suffix = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        var digits = ""
        for ch in suffix {
            if ch.isNumber { digits.append(ch) } else { break }
        }
        return Int(digits)
    }

    private func parseOllamaDate(_ raw: String?) -> Date? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        if let d = isoWithFrac.date(from: raw) { return d }
        if let d = isoBasic.date(from: raw) { return d }
        if let dot = raw.firstIndex(of: "."),
           let tz = raw[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
            let fracStart = raw.index(after: dot)
            let frac = String(raw[fracStart..<tz].prefix(3))
            let normalized = String(raw[..<dot]) + "." + frac + String(raw[tz...])
            return isoWithFrac.date(from: normalized)
        }
        return nil
    }

    private func refreshState(forceLogRead: Bool) {
        workQueue.async { [weak self] in
            guard let self = self else { return }

            let installed = self.discoverInstalledModels()
            let defaultModel = self.readDefaultModel()
            let loginEnabled = FileManager.default.fileExists(atPath: self.launchAgentPath)
            let lanEnabled = FileManager.default.fileExists(atPath: self.configLanFile)
            let lanIP = lanEnabled ? self.getLocalLANIP() : "127.0.0.1"
            let running = self.isOllamaProcessRunning()

            var psResponse: OllamaPSResponse? = nil
            var serverAlive = false

            if running {
                let url = URL(string: "http://127.0.0.1:11434/api/ps")!
                let sem = DispatchSemaphore(value: 0)
                let task = self.session.dataTask(with: url) { data, response, error in
                    if error == nil,
                       let http = response as? HTTPURLResponse,
                       http.statusCode == 200,
                       let data = data {
                        serverAlive = true
                        psResponse = try? JSONDecoder().decode(OllamaPSResponse.self, from: data)
                    }
                    sem.signal()
                }
                task.resume()
                _ = sem.wait(timeout: .now() + 1.8)
            }

            var next = AppState()
            next.installedModels = installed
            next.launchAtLogin = loginEnabled
            next.lanEnabled = lanEnabled
            next.lanIP = lanIP

            if !serverAlive {
                next.mode = .red
                next.isModelLoaded = false
                next.activeModel = defaultModel
                next.vramBytes = 0
                next.contextLength = 8192
                next.usedTokens = 0
                next.expiresAtSeconds = nil
                self.cachedLogTokens = 0
            } else {
                next.mode = self.readConfiguredMode()
                if let loaded = psResponse?.models.first {
                    if self.lastLoadedModelName != loaded.name {
                        self.lastLoadedModelName = loaded.name
                        self.cachedLogTokens = 0
                        self.lastLogMTime = nil
                        if let attrs = try? FileManager.default.attributesOfItem(atPath: self.logFile),
                           let sz = (attrs[.size] as? NSNumber)?.uint64Value {
                            self.logFloorOffset = sz
                        } else {
                            self.logFloorOffset = 0
                        }
                    }
                    next.isModelLoaded = true
                    next.activeModel = loaded.name
                    next.vramBytes = loaded.size_vram ?? loaded.size ?? 0
                    next.contextLength = max(1, loaded.context_length ?? 8192)
                    if let exp = self.parseOllamaDate(loaded.expires_at) {
                        next.expiresAtSeconds = Int(exp.timeIntervalSinceNow)
                    }
                    next.usedTokens = self.parseLatestTokensFromLog(force: forceLogRead)
                } else {
                    self.lastLoadedModelName = nil
                    self.logFloorOffset = 0
                    next.isModelLoaded = false
                    next.activeModel = defaultModel
                    next.vramBytes = 0
                    next.contextLength = 8192
                    next.usedTokens = 0
                    next.expiresAtSeconds = nil
                    self.cachedLogTokens = 0
                }
            }

            DispatchQueue.main.async {
                let prevMode = self.state.mode
                next.isSwitching = self.state.isSwitching
                self.state = next
                self.applyUI(force: false)
                if prevMode != next.mode {
                    self.schedulePolling()
                }
            }
        }
    }

    private func applyUI(force: Bool) {
        if isMenuOpen { return }
        if !force, lastAppliedState == state { return }
        lastAppliedState = state

        let pct: Int = {
            guard state.isModelLoaded, state.contextLength > 0 else { return 0 }
            let raw = Int(round((Double(state.usedTokens) / Double(state.contextLength)) * 100.0))
            return min(100, max(0, raw))
        }()

        if let button = statusItem?.button {
            if state.isSwitching {
                button.image = dotBusy
                button.title = " ..."
            } else {
                switch state.mode {
                case .red:
                    button.image = dotRed
                    button.title = " OFF"
                    button.toolTip = "IA Local apagada (0% RAM / 0% CPU)"
                case .yellow:
                    button.image = dotYellow
                    button.title = " \(state.activeModel) · \(pct)%"
                    button.toolTip = state.lanEnabled
                        ? "IA Local en modo espera (5m) · LAN activa (\(state.lanIP):11434)"
                        : "IA Local en modo espera (descarga tras 5 min sin uso)"
                case .green:
                    button.image = dotGreen
                    button.title = " \(state.activeModel) · \(pct)%"
                    button.toolTip = state.lanEnabled
                        ? "IA Local siempre activa · LAN activa (\(state.lanIP):11434)"
                        : "IA Local siempre activa (modo investigación)"
                }
            }
        }

        greenItem.state = (!state.isSwitching && state.mode == .green) ? .on : .off
        yellowItem.state = (!state.isSwitching && state.mode == .yellow) ? .on : .off
        redItem.state = (!state.isSwitching && state.mode == .red) ? .on : .off

        greenItem.isEnabled = !state.isSwitching
        yellowItem.isEnabled = !state.isSwitching
        redItem.isEnabled = !state.isSwitching

        modelInfoItem.title = "Modelo: \(state.activeModel)"

        let usedStr = numberFormatter.string(from: NSNumber(value: state.usedTokens)) ?? "\(state.usedTokens)"
        let maxStr = numberFormatter.string(from: NSNumber(value: state.contextLength)) ?? "\(state.contextLength)"
        contextInfoItem.title = "Contexto: \(usedStr) / \(maxStr) (\(pct)%)"

        if state.isModelLoaded && state.vramBytes > 0 {
            let gb = Double(state.vramBytes) / 1_073_741_824.0
            memoryInfoItem.title = String(format: "GPU / RAM: %.1f GB", gb)
        } else if state.mode == .yellow {
            memoryInfoItem.title = "GPU / RAM: 0 MB (descargado)"
        } else if state.mode == .green && state.isSwitching {
            memoryInfoItem.title = "GPU / RAM: cargando..."
        } else {
            memoryInfoItem.title = "GPU / RAM: 0 MB (apagada)"
        }

        switch state.mode {
        case .red:
            timerInfoItem.title = "Estado: Apagada totalmente"
        case .green:
            timerInfoItem.title = "Temporizador: Permanente (sin límite)"
        case .yellow:
            if state.isModelLoaded, let rem = state.expiresAtSeconds {
                if rem > 3600 {
                    timerInfoItem.title = "Temporizador: Permanente"
                } else if rem > 0 {
                    timerInfoItem.title = String(format: "Descarga RAM en: %dm %02ds", rem / 60, rem % 60)
                } else {
                    timerInfoItem.title = "Descargando de RAM..."
                }
            } else {
                timerInfoItem.title = "Estado: En espera (lista para Brave)"
            }
        }

        modelSubmenu.removeAllItems()
        for modelName in state.installedModels {
            let item = NSMenuItem(title: modelName, action: #selector(selectModel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = modelName
            item.state = (modelName == state.activeModel) ? .on : .off
            modelSubmenu.addItem(item)
        }

        unloadItem.isEnabled = state.isModelLoaded && !state.isSwitching
        lanToggleItem.state = state.lanEnabled ? .on : .off
        lanToggleItem.isEnabled = !state.isSwitching
        lanCopyItem.isEnabled = state.lanEnabled
        lanCopyItem.title = state.lanEnabled
            ? "Copiar URL LAN (http://\(state.lanIP):11434)"
            : "Copiar URL LAN (desactivada)"
        loginItem.state = state.launchAtLogin ? .on : .off
    }

    private func runCLI(_ args: [String], onFinish: (() -> Void)? = nil) {
        state.isSwitching = true
        applyUI(force: true)

        workQueue.async { [weak self] in
            guard let self = self else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: self.cliPath)
            proc.arguments = args
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try? proc.run()
            proc.waitUntilExit()

            DispatchQueue.main.async {
                self.state.isSwitching = false
                self.refreshState(forceLogRead: true)
                self.schedulePolling()
                onFinish?()
            }
        }
    }

    @objc private func selectGreen() { runCLI(["green"]) }
    @objc private func selectYellow() { runCLI(["yellow"]) }
    @objc private func selectRed() { runCLI(["red"]) }
    @objc private func unloadRAM() { runCLI(["unload"]) }
    @objc private func toggleLAN() { runCLI([state.lanEnabled ? "lan-off" : "lan-on"]) }

    @objc private func copyLANURL() {
        let url = "http://\(state.lanIP):11434"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let modelName = sender.representedObject as? String else { return }
        let current = state.mode
        runCLI(["set-model", modelName]) { [weak self] in
            guard let self = self else { return }
            if current == .green {
                self.runCLI(["green"])
            } else if current == .yellow && self.state.isModelLoaded {
                self.runCLI(["unload"])
            }
        }
    }

    @objc private func toggleLaunchAtLogin() {
        let fm = FileManager.default
        if fm.fileExists(atPath: launchAgentPath) {
            try? fm.removeItem(atPath: launchAgentPath)
            state.launchAtLogin = false
        } else {
            guard let execPath = Bundle.main.executablePath else { return }
            let dir = (launchAgentPath as NSString).deletingLastPathComponent
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key>
                <string>\(launchAgentLabel)</string>
                <key>ProgramArguments</key>
                <array>
                    <string>\(execPath)</string>
                </array>
                <key>RunAtLoad</key>
                <true/>
                <key>KeepAlive</key>
                <false/>
            </dict>
            </plist>
            """
            try? plist.write(toFile: launchAgentPath, atomically: true, encoding: .utf8)
            state.launchAtLogin = true
        }
        applyUI(force: true)
    }

    @objc private func quitApp() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cliPath)
        proc.arguments = ["red"]
        try? proc.run()
        proc.waitUntilExit()
        NSApplication.shared.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
