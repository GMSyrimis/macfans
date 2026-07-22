import AppKit
import IOKit
import ServiceManagement

// ============================================================
// SMC Interface (embedded for direct reads without spawning)
// ============================================================

private let SMC_CMD_READ_BYTES: UInt8 = 5
private let SMC_CMD_READ_KEYINFO: UInt8 = 9
private let KERNEL_INDEX_SMC: UInt32 = 2

struct SMCKeyData {
    var key: UInt32 = 0
    var versMajor: UInt8 = 0; var versMinor: UInt8 = 0
    var versBuild: UInt8 = 0; var versReserved: UInt8 = 0
    var versRelease: UInt16 = 0; var _pad0: UInt16 = 0
    var pLimitVersion: UInt16 = 0; var pLimitLength: UInt16 = 0
    var cpuPLimit: UInt32 = 0; var gpuPLimit: UInt32 = 0; var memPLimit: UInt32 = 0
    var dataSize: UInt32 = 0; var dataType: UInt32 = 0; var dataAttributes: UInt8 = 0
    var _pad1: UInt8 = 0; var _pad2: UInt8 = 0; var _pad3: UInt8 = 0
    var result: UInt8 = 0; var status: UInt8 = 0; var data8: UInt8 = 0; var _pad4: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8)
              = (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
}

private func readByte(from d: SMCKeyData, at i: Int) -> UInt8 {
    withUnsafePointer(to: d.bytes) { UnsafeRawPointer($0).load(fromByteOffset: i, as: UInt8.self) }
}

private func fourCC(_ s: String) -> UInt32 {
    var v: UInt32 = 0; for c in s.utf8.prefix(4) { v = (v << 8) | UInt32(c) }; return v
}

final class SMC {
    private let conn: io_connect_t
    init() throws {
        assert(MemoryLayout<SMCKeyData>.stride == 80)
        var service = IOServiceGetMatchingService(0, IOServiceMatching("AppleSMCKeysEndpoint"))
        if service == 0 { service = IOServiceGetMatchingService(0, IOServiceMatching("AppleSMC")) }
        guard service != 0 else { throw NSError(domain: "SMC", code: 1, userInfo: [NSLocalizedDescriptionKey: "SMC not found"]) }
        var c: io_connect_t = 0
        let r = IOServiceOpen(service, mach_task_self_, 0, &c)
        IOObjectRelease(service)
        guard r == kIOReturnSuccess else { throw NSError(domain: "SMC", code: 2, userInfo: [NSLocalizedDescriptionKey: "SMC open failed"]) }
        conn = c
    }
    deinit { IOServiceClose(conn) }

    func read(_ key: String) throws -> SMCKeyData {
        var inp = SMCKeyData(), out = SMCKeyData()
        inp.key = fourCC(key); inp.data8 = SMC_CMD_READ_KEYINFO
        try call(&inp, &out)
        let savedType = out.dataType, savedSize = out.dataSize
        inp.dataSize = out.dataSize; inp.dataType = out.dataType
        inp.dataAttributes = out.dataAttributes; inp.data8 = SMC_CMD_READ_BYTES
        try call(&inp, &out)
        out.dataType = savedType; out.dataSize = savedSize
        return out
    }

    private func call(_ inp: inout SMCKeyData, _ out: inout SMCKeyData) throws {
        var sz = MemoryLayout<SMCKeyData>.stride
        let r = IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, &inp, sz, &out, &sz)
        guard r == kIOReturnSuccess else {
            throw NSError(domain: "SMC", code: Int(r))
        }
    }
}

private func decodeValue(_ d: SMCKeyData) -> Double? {
    switch d.dataType {
    case fourCC("flt "):
        return withUnsafePointer(to: d.bytes) { Double(UnsafeRawPointer($0).load(as: Float32.self)) }
    case fourCC("fpe2"):
        let raw = (UInt16(readByte(from: d, at: 0)) << 8) | UInt16(readByte(from: d, at: 1))
        return Double(raw) / 4.0
    case fourCC("sp78"):
        let raw = Int16(bitPattern: (UInt16(readByte(from: d, at: 0)) << 8) | UInt16(readByte(from: d, at: 1)))
        return Double(raw) / 256.0
    default:
        return nil
    }
}

private func smcFloat(_ smc: SMC, _ key: String) -> Double? {
    guard let d = try? smc.read(key) else { return nil }
    return decodeValue(d)
}

private func smcTemp(_ smc: SMC, _ key: String) -> Double? {
    guard let v = smcFloat(smc, key), v > 15, v < 130 else { return nil }
    return v
}

struct FanReading {
    let index: Int, actual: Double, minimum: Double, maximum: Double, target: Double, forced: Bool
}

private func readFan(_ smc: SMC, _ i: Int) -> FanReading? {
    guard let actual = smcFloat(smc, "F\(i)Ac"),
          let mn = smcFloat(smc, "F\(i)Mn"),
          let mx = smcFloat(smc, "F\(i)Mx"),
          let tg = smcFloat(smc, "F\(i)Tg") else { return nil }
    let mode = (try? smc.read("F\(i)Md")).map { readByte(from: $0, at: 0) } ?? 0
    return FanReading(index: i, actual: actual, minimum: mn, maximum: mx, target: tg, forced: mode == 1)
}

private func readFanCount(_ smc: SMC) -> Int {
    (try? smc.read("FNum")).map { Int(readByte(from: $0, at: 0)) } ?? 0
}

// ============================================================
// Menu Bar App
// ============================================================

// NSSwitch tints only when its window has key appearance; menu windows never do,
// so it stays gray in a status-item menu. Draw the switch ourselves instead.
class MenuSwitch: NSView {
    var isOn: Bool { didSet { update() } }
    private let track = CALayer()
    private let knob = CALayer()

    init(on: Bool) {
        isOn = on
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 15))
        wantsLayer = true
        track.frame = bounds
        track.cornerRadius = bounds.height / 2
        knob.frame = NSRect(x: 1.5, y: 1.5, width: 12, height: 12)
        knob.cornerRadius = 6
        knob.shadowOpacity = 0.25
        knob.shadowRadius = 1
        knob.shadowOffset = CGSize(width: 0, height: -0.5)
        layer!.addSublayer(track)
        layer!.addSublayer(knob)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        update()
        CATransaction.commit()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 26, height: 15) }

    private func update() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.backgroundColor = (isOn ? NSColor.controlAccentColor
                                          : NSColor.systemGray.withAlphaComponent(0.4)).cgColor
            knob.backgroundColor = NSColor.white.cgColor
        }
        knob.frame.origin.x = isOn ? bounds.width - 13.5 : 1.5
    }

    override func viewDidChangeEffectiveAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        update()
        CATransaction.commit()
    }
}

class LoginToggleView: NSView {
    let label = NSTextField(labelWithString: "Start at Login")
    let toggle = MenuSwitch(on: SMAppService.mainApp.status == .enabled)
    private var trackingArea: NSTrackingArea?
    private var highlighted = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .menuFont(ofSize: 0)
        label.translatesAutoresizingMaskIntoConstraints = false
        toggle.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        addSubview(toggle)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -8),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        if let t = trackingArea { removeTrackingArea(t) }
        trackingArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(trackingArea!)
    }

    override func draw(_ dirtyRect: NSRect) {
        if highlighted {
            NSColor.selectedContentBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 8, yRadius: 8).fill()
            label.textColor = .selectedMenuItemTextColor
        } else {
            label.textColor = .labelColor
        }
    }

    override func mouseEntered(with event: NSEvent) { highlighted = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { highlighted = false; needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        let newState = !toggle.isOn
        do {
            if newState { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            toggle.isOn = newState
        } catch {}
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var smc: SMC?
    private var refreshTimer: Timer?

    private var tempItems: [(key: String, label: String, item: NSMenuItem)] = []
    private var fanItems: [NSMenuItem] = []
    private var modeItems: [NSMenuItem] = []
    private var customItem: NSMenuItem!
    private var currentTag = 0 // 0 = auto, >0 = rpm, -1 = max, -2 = custom
    private var modeDetected = false
    private var fanMax: Double = 6800

    private var displayRPM: Double = 0
    private var lastGoodTemp: [String: Double] = [:]
    private var fanLayer: CALayer?
    private var fanContainer: NSView?

    private let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private let monoSmall = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    func applicationDidFinishLaunching(_ notification: Notification) {
        smc = try? SMC()

        if let smc = smc, let f = readFan(smc, 0) {
            fanMax = f.maximum
        }

        setupStatusItem()
        buildMenu()

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    // MARK: - Status Item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }

        let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        guard let fanImage = NSImage(systemSymbolName: "fan.fill", accessibilityDescription: "MacFans")?
            .withSymbolConfiguration(cfg) else { return }
        fanImage.isTemplate = true

        button.font = monoSmall

        let spacer = NSImage(size: fanImage.size)
        button.image = spacer
        button.imagePosition = .imageRight
        button.imageHugsTitle = true

        let container = NSView()
        container.wantsLayer = true
        fanContainer = container
        button.addSubview(container)
        button.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                               object: button, queue: .main) { [weak self] _ in
            self?.positionFanContainer()
        }

        let tinted = NSImage(size: fanImage.size, flipped: false) { rect in
            fanImage.draw(in: rect)
            NSColor.white.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        let fanLayer = CALayer()
        self.fanLayer = fanLayer
        fanLayer.contents = tinted.cgImage(forProposedRect: nil, context: nil, hints: nil)
        fanLayer.bounds = CGRect(origin: .zero, size: fanImage.size)
        fanLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        fanLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        fanLayer.position = CGPoint(x: fanImage.size.width / 2, y: fanImage.size.height / 2)
        container.layer?.addSublayer(fanLayer)

        updateFanSpin(rpm: 0)
        positionFanContainer()
    }

    // Overlay the fan layer exactly where the cell draws its (blank) image,
    // so the title+fan group stays centered by the cell's own layout.
    private func positionFanContainer() {
        guard let button = statusItem.button, let cell = button.cell else { return }
        fanContainer?.frame = cell.imageRect(forBounds: button.bounds)
    }

    private func updateFanSpin(rpm: Double) {
        guard let fanLayer = fanLayer else { return }
        if rpm < 100 {
            fanLayer.removeAnimation(forKey: "spin")
            return
        }
        let duration = 3600.0 / rpm
        if let current = fanLayer.animation(forKey: "spin") as? CABasicAnimation,
           abs(current.duration - duration) < 0.05 { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * Double.pi
        spin.duration = duration
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        fanLayer.add(spin, forKey: "spin")
    }

    // MARK: - Menu

    private func buildMenu() {
        let menu = NSMenu()

        // Detect which temperature keys work
        let sensorSets: [[(String, String)]] = [
            [("Tp1C", "CPU"), ("Tg0f", "GPU"), ("Th0P", "SoC")],
            [("TC0P", "CPU"), ("TG0D", "GPU")],
        ]
        var sensors: [(String, String)] = []
        if let smc = smc {
            for set in sensorSets {
                let working = set.filter { smcTemp(smc, $0.0) != nil }
                if !working.isEmpty { sensors = working; break }
            }
        }

        for (key, label) in sensors {
            let item = NSMenuItem()
            item.attributedTitle = styledInfo("\(pad(label, 6)) --\u{00B0}C")
            item.isEnabled = false
            menu.addItem(item)
            tempItems.append((key, label, item))
        }

        if !sensors.isEmpty { menu.addItem(.separator()) }

        if let smc = smc {
            for i in 0..<readFanCount(smc) {
                let item = NSMenuItem()
                item.attributedTitle = styledInfo("Fan \(i)  ---- RPM")
                item.isEnabled = false
                menu.addItem(item)
                fanItems.append(item)
            }
        }
        menu.addItem(.separator())

        // Mode selector
        addMode(menu, "Automatic", #selector(setAuto), tag: 0)
        addMode(menu, "3000 RPM", #selector(setPreset(_:)), tag: 3000)
        addMode(menu, "4000 RPM", #selector(setPreset(_:)), tag: 4000)
        addMode(menu, "5000 RPM", #selector(setPreset(_:)), tag: 5000)
        addMode(menu, "Maximum",  #selector(setMax), tag: -1)

        customItem = NSMenuItem(title: "Custom\u{2026}", action: #selector(setCustom), keyEquivalent: "")
        customItem.target = self; customItem.tag = -2
        menu.addItem(customItem)
        modeItems.append(customItem)

        menu.addItem(.separator())
        let loginItem = NSMenuItem()
        let loginView = LoginToggleView(frame: NSRect(x: 0, y: 0, width: 250, height: 25))
        loginView.autoresizingMask = [.width]
        loginItem.view = loginView
        menu.addItem(loginItem)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit MacFans", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    private func addMode(_ menu: NSMenu, _ title: String, _ action: Selector, tag: Int, state: NSControl.StateValue = .off) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self; item.tag = tag; item.state = state
        menu.addItem(item)
        modeItems.append(item)
    }

    // MARK: - Refresh

    private func refresh() {
        guard let smc = smc else { return }

        for entry in tempItems {
            if let t = smcTemp(smc, entry.key) {
                lastGoodTemp[entry.key] = t
            }
            if let t = lastGoodTemp[entry.key] {
                entry.item.attributedTitle = styledInfo(
                    "\(pad(entry.label, 6)) \(String(format: "%2.0f", t))\u{00B0}C")
            }
        }

        // Menu bar temperature (first sensor, usually CPU)
        if let first = tempItems.first, let t = lastGoodTemp[first.key] {
            statusItem.button?.title = "\(String(format: "%.0f", t))\u{00B0}"
        }

        var totalRPM = 0.0
        var fanN = 0
        for (i, item) in fanItems.enumerated() {
            if let f = readFan(smc, i) {
                let mode = f.forced ? "forced" : "auto"
                item.attributedTitle = styledInfo(
                    "Fan \(i)  \(String(format: "%4.0f", f.actual)) RPM  \(mode)")
                totalRPM += f.actual
                fanN += 1
            }
        }
        displayRPM = fanN > 0 ? totalRPM / Double(fanN) : 0
        updateFanSpin(rpm: displayRPM)

        // Detect current mode from SMC state
        if let f = readFan(smc, 0) {
            let detectedTag: Int
            if !f.forced {
                detectedTag = 0
            } else {
                let target = Int(f.target.rounded())
                let presets = [3000, 4000, 5000]
                if abs(f.target - f.maximum) < 50 {
                    detectedTag = -1
                } else if presets.contains(target) {
                    detectedTag = target
                } else {
                    detectedTag = -2
                    customItem.title = "Custom (\(target) RPM)"
                }
            }
            if !modeDetected || detectedTag != currentTag {
                selectMode(detectedTag)
                modeDetected = true
            }
        }
    }

    // MARK: - Actions

    @objc private func setAuto() {
        runFanCommand(["auto"])
        selectMode(0)
        customItem.title = "Custom\u{2026}"
    }

    @objc private func setPreset(_ sender: NSMenuItem) {
        runFanCommand(["set", "\(sender.tag)"])
        selectMode(sender.tag)
        customItem.title = "Custom\u{2026}"
    }

    @objc private func setMax() {
        runFanCommand(["max"])
        selectMode(-1)
        customItem.title = "Custom\u{2026}"
    }

    @objc private func setCustom() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = "Set Fan Speed"
        alert.informativeText = "Enter RPM (range: \(String(format: "%.0f", fanItems.isEmpty ? 1200 : 1200))\u{2013}\(String(format: "%.0f", fanMax)))"

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.placeholderString = "e.g. 4000"
        alert.accessoryView = field
        alert.addButton(withTitle: "Set")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn,
              let rpm = Int(field.stringValue), rpm > 0 else { return }

        runFanCommand(["set", "\(rpm)"])
        selectMode(-2)
        customItem.title = "Custom (\(rpm) RPM)"
    }

    @objc private func quitApp() {
        if currentTag != 0 {
            runFanCommand(["auto"], silent: true)
        }
        NSApp.terminate(nil)
    }

    // MARK: - Helpers

    private func selectMode(_ tag: Int) {
        currentTag = tag
        for item in modeItems {
            item.state = (item.tag == tag) ? .on : .off
        }
    }

    private func runFanCommand(_ args: [String], silent: Bool = false) {
        let cli = cliPath()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        task.arguments = [cli] + args
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
            task.waitUntilExit()
            if !silent && task.terminationStatus != 0 {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                        ?? "Unknown error"
                DispatchQueue.main.async {
                    NSApp.activate(ignoringOtherApps: true)
                    let a = NSAlert()
                    a.messageText = "Fan Control Error"
                    a.informativeText = msg
                    a.alertStyle = .warning
                    a.runModal()
                }
            }
        } catch {
            if !silent {
                DispatchQueue.main.async {
                    NSApp.activate(ignoringOtherApps: true)
                    let a = NSAlert()
                    a.messageText = "Fan Control Error"
                    a.informativeText = error.localizedDescription
                    a.alertStyle = .warning
                    a.runModal()
                }
            }
        }
    }

    private func cliPath() -> String {
        let bundled = Bundle.main.bundlePath + "/Contents/MacOS/macfans-cli"
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        let sameDir = (Bundle.main.executablePath! as NSString).deletingLastPathComponent + "/macfans"
        if FileManager.default.isExecutableFile(atPath: sameDir) { return sameDir }
        return "/usr/local/bin/macfans"
    }

    private func styledInfo(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: mono])
    }

    private func pad(_ s: String, _ width: Int) -> String {
        s.padding(toLength: width, withPad: " ", startingAt: 0)
    }
}

// ============================================================
// Entry point
// ============================================================

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
