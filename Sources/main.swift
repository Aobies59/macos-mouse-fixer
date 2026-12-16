import AppKit
import ApplicationServices
import ServiceManagement

// MARK: - Settings

enum Settings {
    private static let defaults = UserDefaults.standard
    static let reverseScrollKey = "reverseMouseScroll"
    static let sideButtonsKey = "sideButtonsNavigate"
    static let firstLaunchDoneKey = "firstLaunchDone"

    static var reverseScroll: Bool {
        get { defaults.object(forKey: reverseScrollKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: reverseScrollKey) }
    }

    static var sideButtons: Bool {
        get { defaults.object(forKey: sideButtonsKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: sideButtonsKey) }
    }

    static let smoothScrollKey = "smoothScroll"
    static var smoothScroll: Bool {
        get { defaults.object(forKey: smoothScrollKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: smoothScrollKey) }
    }
}

// MARK: - Smooth scrolling

/// Turns each notch of a wheel mouse into a short glide: the scroll distance
/// is added to a target, and pixel-based scroll events are posted every frame
/// that cover a fixed fraction of the remaining distance (ease-out).
final class SmoothScroller {
    /// Marks events we post ourselves, so the event tap lets them through.
    static let marker: Int64 = 0x4D46_5343   // "MFSC"

    // Tuning.
    private let pixelsPerLine = 80.0         // distance of one notch (fixed, no acceleration)
    private let frameInterval = 1.0 / 120.0   // animation rate
    private let fractionPerFrame = 0.15       // share of the remaining distance per frame (~200 ms glide)

    private var remainingY = 0.0, remainingX = 0.0
    private var carryY = 0.0, carryX = 0.0    // sub-pixel leftovers
    private var flags: CGEventFlags = []
    private var timer: DispatchSourceTimer?

    /// `lines` are signed scroll amounts in lines (already reversed if needed).
    func add(linesY: Double, linesX: Double, flags: CGEventFlags) {
        self.flags = flags
        let dy = linesY * pixelsPerLine, dx = linesX * pixelsPerLine
        // Changing direction cancels the rest of the old glide.
        remainingY = (dy != 0 && dy.sign != remainingY.sign) ? dy : remainingY + dy
        remainingX = (dx != 0 && dx.sign != remainingX.sign) ? dx : remainingX + dx
        startTimer()
    }

    func stop() {
        timer?.cancel(); timer = nil
        remainingY = 0; remainingX = 0; carryY = 0; carryX = 0
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: frameInterval, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        var stepY = remainingY * fractionPerFrame
        var stepX = remainingX * fractionPerFrame
        // Finish when less than a pixel is left.
        if abs(remainingY) < 1 { stepY = remainingY }
        if abs(remainingX) < 1 { stepX = remainingX }
        remainingY -= stepY; remainingX -= stepX

        // Only whole pixels can be posted; keep the fraction for later.
        carryY += stepY; carryX += stepX
        let pixelsY = carryY.rounded(.towardZero), pixelsX = carryX.rounded(.towardZero)
        carryY -= pixelsY; carryX -= pixelsX

        if pixelsY != 0 || pixelsX != 0,
           let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                               wheel1: Int32(pixelsY), wheel2: Int32(pixelsX), wheel3: 0) {
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            event.post(tap: .cgSessionEventTap)
        }

        if remainingY == 0 && remainingX == 0 { stop() }
    }
}

// MARK: - Navigation swipe

/// Posts a fake two-finger "navigation swipe" gesture. Apps that support
/// trackpad swipe-to-go-back (Safari, Chrome, Finder, Xcode, ...) react to it
/// the same way, independent of keyboard layout or app-specific shortcuts.
enum NavigationSwipe {
    // Undocumented CGEvent fields used by gesture events.
    private static let eventTypeField = CGEventField(rawValue: 55)!
    private static let gestureHIDTypeField = CGEventField(rawValue: 110)!
    private static let gestureSwipeValueField = CGEventField(rawValue: 115)!
    private static let gesturePhaseField = CGEventField(rawValue: 132)!

    private static let gestureEventType: Int64 = 29   // NSEventType.gesture
    private static let hidSwipeType: Int64 = 16       // IOHID swipe event
    private static let phaseBegan: Int64 = 1
    private static let phaseEnded: Int64 = 4
    private static let swipeLeft: Int64 = 4
    private static let swipeRight: Int64 = 8

    static func back() { post(direction: swipeLeft) }
    static func forward() { post(direction: swipeRight) }

    private static func post(direction: Int64) {
        guard let event = CGEvent(source: nil) else { return }
        event.type = CGEventType(rawValue: UInt32(gestureEventType))!
        event.setIntegerValueField(eventTypeField, value: gestureEventType)
        event.setIntegerValueField(gestureHIDTypeField, value: hidSwipeType)
        event.setIntegerValueField(gestureSwipeValueField, value: direction)
        event.setIntegerValueField(gesturePhaseField, value: phaseBegan)
        event.post(tap: .cghidEventTap)
        event.setIntegerValueField(gesturePhaseField, value: phaseEnded)
        event.post(tap: .cghidEventTap)
    }
}

// MARK: - Event tap

final class MouseFixer {
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let smoother = SmoothScroller()

    // Mouse buttons are numbered from 0: 3 = "back" side button, 4 = "forward".
    private static let backButton: Int64 = 3
    private static let forwardButton: Int64 = 4

    var isRunning: Bool { tap != nil }

    func start() -> Bool {
        if tap != nil { return true }
        let mask: CGEventMask =
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue)

        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let fixer = Unmanaged<MouseFixer>.fromOpaque(refcon!).takeUnretainedValue()
            return fixer.handle(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        self.tap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)

        case .scrollWheel:
            if event.getIntegerValueField(.eventSourceUserData) == SmoothScroller.marker {
                return Unmanaged.passUnretained(event)   // our own smooth-scroll event
            }
            guard Self.isFromMouseWheel(event) else {
                smoother.stop()   // trackpad took over: drop any running glide
                return Unmanaged.passUnretained(event)
            }
            let sign = Settings.reverseScroll ? -1.0 : 1.0
            // Notched wheels send line-based events: replace them with a glide.
            if Settings.smoothScroll && event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 {
                smoother.add(linesY: sign * Self.lines(event, axis: 1),
                             linesX: sign * Self.lines(event, axis: 2),
                             flags: event.flags)
                return nil
            }
            if Settings.reverseScroll { Self.reverse(event) }
            return Unmanaged.passUnretained(event)

        case .otherMouseDown, .otherMouseUp:
            guard Settings.sideButtons else { return Unmanaged.passUnretained(event) }
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            guard button == Self.backButton || button == Self.forwardButton else {
                return Unmanaged.passUnretained(event)
            }
            if type == .otherMouseDown {
                // Post after the tap callback returns, so the swipe is not
                // processed while we are still inside the tap.
                DispatchQueue.main.async {
                    button == Self.backButton ? NavigationSwipe.back() : NavigationSwipe.forward()
                }
            }
            // Swallow both down and up, so apps that already handle these
            // buttons don't navigate twice.
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// A trackpad (and Magic Mouse) sends continuous scroll events with a
    /// gesture phase or momentum phase. A wheel mouse sends either
    /// non-continuous line-based events, or (smooth-scrolling mice)
    /// continuous events with no phase at all.
    private static func isFromMouseWheel(_ event: CGEvent) -> Bool {
        if event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 { return true }
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        return phase == 0 && momentum == 0
    }

    /// One notch in the event's direction: +1, -1 or 0. The amount is ignored on
    /// purpose, because it includes the OS's scroll acceleration, and the owner
    /// wants every notch to scroll the same distance however fast they spin.
    private static func lines(_ event: CGEvent, axis: Int) -> Double {
        var amount = event.getDoubleValueField(axis == 1 ? .scrollWheelEventFixedPtDeltaAxis1 : .scrollWheelEventFixedPtDeltaAxis2)
        if amount == 0 {
            amount = Double(event.getIntegerValueField(axis == 1 ? .scrollWheelEventDeltaAxis1 : .scrollWheelEventDeltaAxis2))
        }
        return amount == 0 ? 0 : (amount > 0 ? 1 : -1)
    }

    private static func reverse(_ event: CGEvent) {
        let d1 = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let d2 = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let f1 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let f2 = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        let p1 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
        let p2 = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)

        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -d1)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: -d2)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -f1)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -f2)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -p1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -p2)
    }
}

// MARK: - App / menu bar

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let fixer = MouseFixer()
    private var permissionTimer: Timer?

    private let reverseItem = NSMenuItem(title: "Reverse Mouse Scrolling", action: #selector(toggleReverse), keyEquivalent: "")
    private let smoothItem = NSMenuItem(title: "Smooth Mouse Scrolling", action: #selector(toggleSmooth), keyEquivalent: "")
    private let sideButtonsItem = NSMenuItem(title: "Side Buttons Go Back / Forward", action: #selector(toggleSideButtons), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let permissionItem = NSMenuItem(title: "Grant Accessibility Permission…", action: #selector(openAccessibilitySettings), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: "Mouse Fixer")

        let menu = NSMenu()
        menu.delegate = self
        for item in [reverseItem, smoothItem, sideButtonsItem] { item.target = self; menu.addItem(item) }
        menu.addItem(.separator())
        loginItem.target = self
        menu.addItem(loginItem)
        permissionItem.target = self
        menu.addItem(permissionItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Mouse Fixer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // Launch at login is on by default the first time the app runs.
        if !UserDefaults.standard.bool(forKey: Settings.firstLaunchDoneKey) {
            UserDefaults.standard.set(true, forKey: Settings.firstLaunchDoneKey)
            try? SMAppService.mainApp.register()
        }

        startFixer(prompt: true)
        refreshMenu()
    }

    private func startFixer(prompt: Bool) {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        if AXIsProcessTrustedWithOptions(options), fixer.start() {
            permissionTimer?.invalidate()
            permissionTimer = nil
            refreshMenu()
            return
        }
        // Wait until the user grants Accessibility permission.
        if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                self?.startFixer(prompt: false)
            }
        }
    }

    func menuWillOpen(_ menu: NSMenu) { refreshMenu() }

    private func refreshMenu() {
        reverseItem.state = Settings.reverseScroll ? .on : .off
        smoothItem.state = Settings.smoothScroll ? .on : .off
        sideButtonsItem.state = Settings.sideButtons ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        permissionItem.isHidden = fixer.isRunning
        statusItem.button?.appearsDisabled = !fixer.isRunning
    }

    @objc private func toggleReverse() {
        Settings.reverseScroll.toggle()
        refreshMenu()
    }

    @objc private func toggleSmooth() {
        Settings.smoothScroll.toggle()
        refreshMenu()
    }

    @objc private func toggleSideButtons() {
        Settings.sideButtons.toggle()
        refreshMenu()
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
        refreshMenu()
    }

    @objc private func openAccessibilitySettings() {
        startFixer(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
