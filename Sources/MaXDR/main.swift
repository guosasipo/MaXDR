import AppKit
import IOKit
import MaXDRCore
import ServiceManagement

for name in ["DisplayServices", "CoreBrightness"] {
    dlopen("/System/Library/PrivateFrameworks/\(name).framework/\(name)", RTLD_LAZY)
}

let fb: io_registry_entry_t = {
    var it = io_iterator_t()
    IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebuffer"), &it)
    defer { IOObjectRelease(it) }
    while case let entry = IOIteratorNext(it), entry != 0 {
        var parent: io_registry_entry_t = 0
        var name = [CChar](repeating: 0, count: 128)
        if IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS {
            IORegistryEntryGetName(parent, &name)
            IOObjectRelease(parent)
        }
        if String(cString: name) == "disp0" { return entry }
        IOObjectRelease(entry)
    }
    return 0
}()

func reg(_ key: String) -> Double? {
    (IORegistryEntryCreateCFProperty(fb, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)
        .map { $0.doubleValue / 65536 }
}

var display: CGDirectDisplayID = 0

let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
typealias GetFloat = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
let getBrightness = dlsym(rtldDefault, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetFloat.self) }

let copySel = NSSelectorFromString("copyPropertyForKey:"), setSel = NSSelectorFromString("setProperty:forKey:")
let coreBrightness = ((NSClassFromString("BrightnessSystemClient") as? NSObject.Type)?.init())
    .flatMap { $0.responds(to: copySel) && $0.responds(to: setSel) ? $0 : nil }

func copyProperty(_ key: String) -> Any? { coreBrightness?.perform(copySel, with: key)?.takeRetainedValue() }
func auroraFactor() -> Double? { (copyProperty("AuroraFactor") as? NSNumber)?.doubleValue }

var sent = auroraFactor() ?? 1

func setAuroraFactor(_ value: Double, fade: Double = 0.5) {
    typealias SetProperty = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> Bool
    guard let coreBrightness else { return }
    _ = unsafeBitCast(coreBrightness.method(for: setSel), to: SetProperty.self)(
        coreBrightness, setSel, ["AuroraFactor": value, "AuroraFadePeriod": fade] as NSDictionary, "AuroraFactorWithFade" as NSString)
    sent = value
}

let panelMax = reg("limit_max_physical_brightness") ?? 0
let eligible = fb != 0 && panelMax >= 1000 && auroraFactor() != nil
    && (copyProperty("AuroraSupported") as? NSNumber)?.boolValue == true

let ceilingMax = max(600, panelMax)
let storedCeiling = UserDefaults.standard.object(forKey: "ceiling") as? Double ?? ceilingMax
var ceiling = min(ceilingMax, max(600, storedCeiling))

var timer: Timer?
var seen = (0.0, 0.0, 0.0, 0.0, 0.0)
var lastChange = 0.0

func findDisplay() {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var count: UInt32 = 0
    CGGetOnlineDisplayList(16, &ids, &count)
    display = ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 } ?? 0
    typealias Register = @convention(c) (CGDirectDisplayID, UnsafeRawPointer?, CFNotificationCallback) -> Int32
    guard display != 0,
          let register = dlsym(rtldDefault, "DisplayServicesRegisterForBrightnessChangeNotifications") else { return }
    _ = unsafeBitCast(register, to: Register.self)(display, UnsafeRawPointer(bitPattern: UInt(display))) { _, _, _, _, _ in
        DispatchQueue.main.async { if timer != nil { lastChange = ProcessInfo.processInfo.systemUptime; tick() } }
    }
}

func tick() {
    defer {
        timer?.invalidate()
        let interval = ProcessInfo.processInfo.systemUptime - lastChange < 1 ? 0.008 : 0.25
        let next = Timer(timeInterval: interval, repeats: false) { _ in tick() }
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }
    if display == 0 { findDisplay() }
    var slider: Float = 0
    guard getBrightness?(display, &slider) == 0,
          let edr = copyProperty("EDRState") as? [String: Any],
          let level = reg("IOMFBBrightnessLevel"),
          let now = auroraFactor(), now > 0 else { return }
    let headroom = (edr["Headroom"] as? NSNumber)?.doubleValue ?? 1
    let brightnessCap = (edr["BrightnessCap"] as? NSNumber)?.doubleValue ?? .infinity
    let read = (Double(slider), level, now, headroom, brightnessCap)
    if read != seen { seen = read; lastChange = ProcessInfo.processInfo.systemUptime }
    if let want = factorToSend(slider: Double(slider), level: level, factor: now, headroom: headroom,
                               panelMax: panelMax, ceiling: ceiling, brightnessCap: brightnessCap, sent: sent) {
        setAuroraFactor(want, fade: 0.25)
    }
}

var enabled = UserDefaults.standard.object(forKey: "enabled") as? Bool ?? true
var sessionActive = true

func start() {
    guard eligible, enabled, sessionActive, timer == nil else { return }
    lastChange = ProcessInfo.processInfo.systemUptime
    tick()
}

func restore() {
    guard let running = timer else { return }
    running.invalidate()
    timer = nil
    setAuroraFactor(1)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @objc func toggle() {
        enabled.toggle()
        UserDefaults.standard.set(enabled, forKey: "enabled")
        enabled ? start() : restore()
        refresh()
    }

    @objc func slide() {
        ceiling = ceilingSlider.doubleValue
        UserDefaults.standard.set(ceiling, forKey: "ceiling")
        if timer != nil { tick() }
        refresh()
    }

    @objc func toggleLogin() {
        try? loginItem.state == .on ? SMAppService.mainApp.unregister() : SMAppService.mainApp.register()
    }

    @objc func click() {
        guard let button = statusItem.button else { return }
        if NSApp.currentEvent?.type == .rightMouseDown {
            popover.close()
            loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
            statusItem.menu = menu
            button.performClick(nil)
            statusItem.menu = nil
            return
        }
        guard !popover.isShown else { return popover.close() }
        buildControls()
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func applicationWillTerminate(_: Notification) {
        restore()
        _ = auroraFactor()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)

let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

statusItem.button?.target = delegate
statusItem.button?.action = #selector(AppDelegate.click)
statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])

let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(AppDelegate.toggleLogin), keyEquivalent: "")
loginItem.target = delegate
let menu = NSMenu()
menu.addItem(loginItem)
menu.addItem(withTitle: "Quit MaXDR", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")

let popover = NSPopover()
popover.behavior = .transient
popover.contentViewController = NSViewController()

var toggleSwitch = NSSwitch(), ceilingSlider = NSSlider(), caption = NSTextField(labelWithString: "")

func buildControls() {
    let title = NSTextField(labelWithString: "MaXDR")
    title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
    toggleSwitch = NSSwitch()
    toggleSwitch.target = delegate
    toggleSwitch.action = #selector(AppDelegate.toggle)
    toggleSwitch.isEnabled = eligible
    toggleSwitch.setAccessibilityTitleUIElement(title)
    let header = NSStackView(views: [title])
    header.addView(toggleSwitch, in: .trailing)
    ceilingSlider = NSSlider(value: ceiling, minValue: 600, maxValue: ceilingMax,
                             target: delegate, action: #selector(AppDelegate.slide))
    ceilingSlider.isEnabled = eligible
    caption = NSTextField(labelWithString: "")
    caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    caption.textColor = .secondaryLabelColor
    ceilingSlider.setAccessibilityTitleUIElement(caption)
    let controls = NSStackView(views: [header, ceilingSlider, caption])
    controls.orientation = .vertical
    controls.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
    controls.widthAnchor.constraint(equalToConstant: 260).isActive = true
    for view in controls.arrangedSubviews {
        view.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -32).isActive = true
    }
    popover.contentViewController?.view = controls
    popover.contentSize = controls.fittingSize
    refresh()
}

func refresh() {
    let on = eligible && enabled
    toggleSwitch.state = on ? .on : .off
    caption.stringValue = "\(Int((ceiling / 10).rounded()) * 10) nits"
    statusItem.button?.image = NSImage(systemSymbolName: on ? "sun.max.fill" : "sun.max", accessibilityDescription: "MaXDR")
}

let lifecycle: [(Notification.Name, () -> Void)] = [
    (NSWorkspace.willSleepNotification, restore),
    (NSWorkspace.didWakeNotification, start),
    (NSWorkspace.sessionDidResignActiveNotification, { sessionActive = false; restore() }),
    (NSWorkspace.sessionDidBecomeActiveNotification, { sessionActive = true; start() }),
]
for (name, action) in lifecycle {
    NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in action() }
}

let signals = [SIGTERM, SIGINT, SIGHUP].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { NSApp.terminate(nil) }
    source.resume()
    return source
}

if !(eligible && enabled), sent != 1 { setAuroraFactor(1) }

refresh()
start()
app.run()
