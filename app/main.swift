import AppKit
import Carbon

let dataDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/LGTVControl", isDirectory: true)

/// Menu bar template image: a TV outline with the current HDMI port number on its screen.
func menuBarIcon(port: Int?) -> NSImage {
    let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
        NSColor.black.set()
        let screen = NSRect(x: 1, y: 4.5, width: 20, height: 12.5)
        let frame = NSBezierPath(roundedRect: screen, xRadius: 3, yRadius: 3)
        frame.lineWidth = 1.5
        frame.stroke()
        NSBezierPath(rect: NSRect(x: 10.25, y: 2, width: 1.5, height: 2.5)).fill()
        NSBezierPath(roundedRect: NSRect(x: 6.5, y: 0.75, width: 9, height: 1.5), xRadius: 0.75, yRadius: 0.75).fill()
        if let port = port {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
            let text = NSAttributedString(string: String(port), attributes: [.font: font, .foregroundColor: NSColor.black])
            text.draw(at: NSPoint(x: screen.midX - text.size().width / 2, y: screen.midY - font.capHeight / 2 + font.descender))
        }
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = port.map { "LG TV Control, HDMI \($0)" } ?? "LG TV Control"
    return image
}

/// "com.webos.app.hdmi3" -> 3; any other app (or none) -> nil.
func hdmiPort(appID: String?) -> Int? {
    guard let appID = appID, appID.hasPrefix("com.webos.app.hdmi"), let port = Int(appID.dropFirst("com.webos.app.hdmi".count)) else { return nil }
    return port
}

final class TVApp: NSObject, NSApplicationDelegate {
    var item: NSStatusItem!
    var statusItem: NSMenuItem!
    var keys: [EventHotKeyRef] = []
    var monitorTask: Process?
    var handler: EventHandlerRef?
    var pending: [(String, Bool)] = []
    var busy = false
    var screenPresent = false
    var debounce: DispatchWorkItem?
    var observers: [NSObjectProtocol] = []
    var currentPort: Int?
    var tvReachable = false
    var tvPowerState: String?

    func updateMenuBarIcon() {
        let standby: Set<String> = ["Active Standby", "Suspend", "Power Off"]
        let on = tvReachable && !standby.contains(tvPowerState ?? "")
        item.button?.image = menuBarIcon(port: on ? currentPort : nil)
    }
    /// Applies one JSON line from the monitor: {"app": ...}, {"power": ...} or {"connected": false}.
    func applyMonitorReport(_ report: [String: Any]) {
        if report.keys.contains("app") { tvReachable = true; currentPort = hdmiPort(appID: report["app"] as? String) }
        if let power = report["power"] as? String { tvReachable = true; tvPowerState = power }
        if report["connected"] as? Bool == false { tvReachable = false }
        updateMenuBarIcon()
    }

    var configuration: [String: Any] = [:]
    func connected() -> Bool {
        let names = configuration["screen_names"] as? [String] ?? ["LG TV", "LG TV SSCR2"]
        return NSScreen.screens.contains { names.contains($0.localizedName) }
    }
    func log(_ message: String) {
        let url = dataDirectory.appendingPathComponent("app.log")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attributes[.size] as? NSNumber, size.intValue > 1_000_000 {
            try? Data().write(to: url)
        }
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        if let file = try? FileHandle(forWritingTo: url) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: Data(line.utf8))
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: dataDirectory.appendingPathComponent("config.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { configuration = json }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateMenuBarIcon()
        let menu = NSMenu()
        for port in 1...4 {
            let key = String(port)
            let labels = configuration["input_labels"] as? [String: String] ?? [:]
            let title = labels[key] ?? "HDMI \(port)"
            let row = NSMenuItem(title: title, action: #selector(selectInput(_:)), keyEquivalent: key)
            row.keyEquivalentModifierMask = [.command, .control]
            row.tag = Int(key)!
            row.target = self
            menu.addItem(row)
        }
        menu.addItem(.separator())
        statusItem = NSMenuItem(title: "Ready · LAN control", action: nil, keyEquivalent: "")
        menu.addItem(statusItem)
        let refresh = NSMenuItem(title: "Check TV status", action: #selector(refreshStatus), keyEquivalent: "")
        refresh.target = self; menu.addItem(refresh)
        let pair = NSMenuItem(title: "Pair TV (accept prompt on TV)", action: #selector(pairTV), keyEquivalent: "")
        pair.target = self; menu.addItem(pair)
        let folder = NSMenuItem(title: "Open configuration and logs", action: #selector(openData), keyEquivalent: "")
        folder.target = self; menu.addItem(folder)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit LG TV Control", action: #selector(quitApp), keyEquivalent: "")
        quit.target = self; menu.addItem(quit)
        item.menu = menu
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event = event, let context = context else { return OSStatus(eventNotHandledErr) }
            var keyID = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &keyID)
            guard result == noErr else { return result }
            let app = Unmanaged<TVApp>.fromOpaque(context).takeUnretainedValue()
            app.run("hdmi\(keyID.id)", quiet: false)
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if result != noErr { log("Hotkey handler error: \(result)") }
        for (id, code) in [(1, kVK_ANSI_1), (2, kVK_ANSI_2), (3, kVK_ANSI_3), (4, kVK_ANSI_4)] {
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(code), UInt32(cmdKey | controlKey), EventHotKeyID(signature: 0x4C475456, id: UInt32(id)), GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref = ref { keys.append(ref) }
            else { statusItem.title = "Hotkey registration failed: \(id)" }
            log("Register Cmd+Ctrl+\(id): \(status)")
        }
        startMonitor()
        screenPresent = connected()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self = self, self.connected() else { return }
                self.run("sleep", quiet: true)
            })
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self = self else { return }
                self.run("wake", quiet: true)
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.debounce?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                let now = self.connected()
                if now && !self.screenPresent { self.run("attach", quiet: false) }
                self.screenPresent = now
            }
            self?.debounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        })
        if configuration["ip"] as? String != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.run("wake", quiet: true) }
        }
        log("App started; registered \(keys.count) hotkeys; LG connected: \(screenPresent)")
    }
    func hasStandbyEvidence() -> Bool {
        guard let data = try? Data(contentsOf: dataDirectory.appendingPathComponent("power-observation.json")),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = value["state"] as? String else { return false }
        return ["Active Standby", "Suspend", "Power Off"].contains(state)
    }
    func startMonitor() {
        guard let resources = Bundle.main.resourceURL else { return }
        let task = Process()
        task.executableURL = resources.appendingPathComponent("lgtv-helper/lgtv-helper")
        task.arguments = ["monitor"]
        task.currentDirectoryURL = dataDirectory
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        var buffer = Data()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                guard let report = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                DispatchQueue.main.async { self?.applyMonitorReport(report) }
            }
            if buffer.count > 65536 { buffer.removeAll() }
        }
        do { try task.run(); monitorTask = task; log("Power-state monitor started") }
        catch { log("Power-state monitor failed: \(error)") }
    }
    @objc func selectInput(_ sender: NSMenuItem) { run("hdmi\(sender.tag)", quiet: false) }
    @objc func pairTV() { run("pair", quiet: false) }
    @objc func refreshStatus() { run("status", quiet: false) }
    @objc func openData() { NSWorkspace.shared.open(dataDirectory) }
    @objc func quitApp() { NSApp.terminate(nil) }

    func run(_ action: String, quiet: Bool) {
        if busy {
            if action == "sleep" || action == "wake" { pending.removeAll { $0.0 == "sleep" || $0.0 == "wake" } }
            pending.append((action, quiet)); return
        }
        guard let resources = Bundle.main.resourceURL else { return }
        busy = true
        let process = Process()
        process.executableURL = resources.appendingPathComponent("lgtv-helper/lgtv-helper")
        process.arguments = [action]
        process.currentDirectoryURL = dataDirectory
        let output = Pipe()
        process.standardOutput = output; process.standardError = output
        if !quiet { statusItem.title = "Running: \(action)…" }
        let captured = NSMutableData()
        let captureLock = NSLock()
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            captureLock.lock()
            if captured.length < 262144 { captured.append(chunk) }
            captureLock.unlock()
        }
        process.terminationHandler = { [weak self] process in
            output.fileHandleForReading.readabilityHandler = nil
            let remaining = output.fileHandleForReading.readDataToEndOfFile()
            captureLock.lock()
            captured.append(remaining)
            let data = captured.copy() as! Data
            captureLock.unlock()
            let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.log("\(action) exit=\(process.terminationStatus)" + (action == "status" ? "" : " \(text)"))
                if process.terminationStatus == 0 {
                    if action == "status", let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let app = json["app"] as? String, let power = json["power"] as? [String: Any] {
                        self.statusItem.title = "\(app.replacingOccurrences(of: "com.webos.app.", with: "")) · \(power["state"] ?? "")"
                        self.applyMonitorReport(["app": app, "power": power["state"] as? String ?? ""])
                    } else if !quiet { self.statusItem.title = text }
                    if let range = text.range(of: #"Selected HDMI_([1-4])"#, options: .regularExpression),
                       let port = Int(text[range].suffix(1)) {
                        self.applyMonitorReport(["app": "com.webos.app.hdmi\(port)", "power": "Active"])
                    }
                } else { self.statusItem.title = "TV connection failed (see log)" }
                self.busy = false
                if !self.pending.isEmpty { let next = self.pending.removeFirst(); self.run(next.0, quiet: next.1) }
            }
        }
        do { try process.run() }
        catch { busy = false; statusItem.title = "Could not start controller"; log("Launch error: \(error)") }
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = monitorTask, monitor.isRunning { monitor.terminate() }
        keys.forEach { UnregisterEventHotKey($0) }
        if let handler = handler { RemoveEventHandler(handler) }
    }
}
let app = NSApplication.shared
let delegate = TVApp()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
