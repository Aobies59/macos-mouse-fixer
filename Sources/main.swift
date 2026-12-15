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
            if Settings.reverseScroll && Self.isFromMouseWheel(event) {
                Self.reverse(event)
            }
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
    private let sideButtonsItem = NSMenuItem(title: "Side Buttons Go Back / Forward", action: #selector(toggleSideButtons), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let permissionItem = NSMenuItem(title: "Grant Accessibility Permission…", action: #selector(openAccessibilitySettings), keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "computermouse", accessibilityDescription: "Mouse Fixer")

        let menu = NSMenu()
        menu.delegate = self
        for item in [reverseItem, sideButtonsItem] { item.target = self; menu.addItem(item) }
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
        sideButtonsItem.state = Settings.sideButtons ? .on : .off
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        permissionItem.isHidden = fixer.isRunning
        statusItem.button?.appearsDisabled = !fixer.isRunning
    }

    @objc private func toggleReverse() {
        Settings.reverseScroll.toggle()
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
