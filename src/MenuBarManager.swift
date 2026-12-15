import AppKit
import Carbon.HIToolbox
import Combine

// A global shortcut, stored as Carbon key code + modifiers for RegisterEventHotKey
// (which needs no Accessibility permission, unlike event taps).
struct MenuBarHotKey: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32   // Carbon: cmdKey, optionKey, controlKey, shiftKey
    var key: String         // printable key name, e.g. "B" or "Space"

    var display: String { Self.symbols(modifiers) + key }

    // At least ⌘, ⌥ or ⌃: a bare letter would swallow normal typing.
    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) {
        let modifiers = Self.carbonModifiers(flags)
        guard modifiers & UInt32(cmdKey | optionKey | controlKey) != 0,
              let key = Self.keyName(keyCode: keyCode, characters: characters) else { return nil }
        self.keyCode = UInt32(keyCode); self.modifiers = modifiers; self.key = key
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
    static func symbols(_ modifiers: UInt32) -> String {
        (modifiers & UInt32(controlKey) != 0 ? "⌃" : "") + (modifiers & UInt32(optionKey) != 0 ? "⌥" : "")
            + (modifiers & UInt32(shiftKey) != 0 ? "⇧" : "") + (modifiers & UInt32(cmdKey) != 0 ? "⌘" : "")
    }
    static func keyName(keyCode: UInt16, characters: String?) -> String? {
        let named: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋",
                                    kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
                                    kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
                                    kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12"]
        if let name = named[Int(keyCode)] { return name }
        guard let characters = characters?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              characters.count == 1 else { return nil }
        return characters
    }
}

enum MenuBarBackend: Equatable {
    case divider     // macOS 13–26: wide NSStatusItem pushes items left of | off-screen
    case allowlist   // macOS 27+: MenuBarClientCore hides chosen apps natively via MenuBarAgent
}

struct MenuBarProcessInfo: Equatable {
    var bundleID: String
    var bundlePath: String?
    var name: String? = nil
    var isAccessory: Bool = false
}

struct MenuBarCandidateApp: Identifiable, Equatable {
    let bundleID: String
    let name: String
    let url: URL?
    let isRunning: Bool
    let isMenuBarUtility: Bool
    var id: String { bundleID }
}

enum MenuBarLayout {
    static let omnistatsBundleID = "io.github.suool.omnistats"

    // macOS caps NSStatusItem.length at 10,000 pt; twice the widest screen pushes
    // everything left of a divider off every display.
    static func collapsedLength(screenWidths: [CGFloat]) -> CGFloat {
        min(10_000, max(500, (screenWidths.max() ?? 1000) * 2))
    }
    // Hiding is only safe while the dividers sit left of ‹ (and the always-hidden
    // one left of the other): otherwise ‹ itself would be pushed off-screen and
    // nothing could bring the icons back.
    static func isOrdered(toggle: CGFloat?, divider: CGFloat?, alwaysHidden: CGFloat?, usesAlwaysHidden: Bool) -> Bool {
        guard let toggle, let divider, divider < toggle else { return false }
        guard usesAlwaysHidden else { return true }
        guard let alwaysHidden else { return false }
        return alwaysHidden < divider
    }
    static func backend(majorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> MenuBarBackend {
        majorVersion < 27 ? .divider : .allowlist
    }
    // macOS 13–26 uses wide dividers; macOS 27+ uses MenuBarClientCore's native allowlist.
    static func isSupported(majorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                            allowlistAvailable: Bool = MenuBarAssessmentBridge.isAvailable) -> Bool {
        majorVersion < 27 ? true : allowlistAvailable
    }
    // MenuBarAgent on macOS 27 honors allowlist entries only for apps in /Applications.
    // Guarding this prevents a build launched from dist/ or Downloads from hiding ‹ itself.
    static func isInSystemApplications(bundlePath: String = Bundle.main.bundlePath) -> Bool {
        let path = (bundlePath as NSString).standardizingPath
        return !path.contains("/AppTranslocation/") && path.hasPrefix("/Applications/")
    }
    static func isProtectedBundleID(_ id: String, ownBundleID: String? = Bundle.main.bundleIdentifier) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("com.apple.") || lower == omnistatsBundleID { return true }
        if let own = ownBundleID?.lowercased(), !own.isEmpty, lower == own { return true }
        return false
    }
    // Defer auto-hiding while the pointer is on a menu bar (e.g. a hidden app's menu is open).
    static func pointerInMenuBar(_ point: CGPoint, screens: [CGRect], barHeight: CGFloat = 40) -> Bool {
        screens.contains { $0.minX <= point.x && point.x <= $0.maxX && point.y >= $0.maxY - barHeight && point.y <= $0.maxY }
    }

    // Computes the bundle identifiers allowed to keep visible menu-bar items on macOS 27+.
    // Excludes chosen apps together with their embedded LoginItem/helper sub-bundles, while
    // never hiding Apple system agents, OmniStats itself, or distinct sibling apps.
    static func allowedBundleIDs(processes: [MenuBarProcessInfo],
                                 installedTopLevelApps: [String: String],
                                 excludedApps: Set<String>,
                                 ownBundleID: String? = Bundle.main.bundleIdentifier) -> Set<String> {
        let excludedLower = Set(excludedApps.compactMap { id -> String? in
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !isProtectedBundleID(trimmed, ownBundleID: ownBundleID) else { return nil }
            return trimmed.lowercased()
        })
        var topLevelPaths: [String: String] = [:]
        for (id, rawPath) in installedTopLevelApps {
            topLevelPaths[id.lowercased()] = (rawPath as NSString).standardizingPath
        }
        let topLevelLower = Set(topLevelPaths.keys)
        let excludedPaths = excludedLower.compactMap { topLevelPaths[$0] }

        func isExcluded(bundleID: String, bundlePath: String?) -> Bool {
            if isProtectedBundleID(bundleID, ownBundleID: ownBundleID) { return false }
            let lower = bundleID.lowercased()
            if excludedLower.contains(lower) { return true }
            if let rawPath = bundlePath, !rawPath.isEmpty {
                let path = (rawPath as NSString).standardizingPath
                if excludedPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return true }
            }
            if !topLevelLower.contains(lower),
               excludedLower.contains(where: { lower.hasPrefix($0 + ".") }) {
                return true
            }
            return false
        }

        var allowed: Set<String> = [omnistatsBundleID]
        if let own = ownBundleID, !own.isEmpty { allowed.insert(own) }
        for (id, path) in installedTopLevelApps where !isExcluded(bundleID: id, bundlePath: path) {
            allowed.insert(id)
        }
        for proc in processes {
            let id = proc.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !isExcluded(bundleID: id, bundlePath: proc.bundlePath) else { continue }
            allowed.insert(id)
        }
        return allowed
    }
}

// MARK: - macOS 27+ MenuBarClientCore runtime bridge
// Loaded dynamically so the binary keeps its macOS 13 deployment target, builds on
// older CI SDKs without private headers, and fails soft if a future OS changes it.
enum MenuBarAssessmentBridge {
    private static let allocSel = NSSelectorFromString("alloc")
    private static let initConfigSel = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
    private static let activateSel = NSSelectorFromString("activateWithConfiguration:completionHandler:")
    private static let invalidateSel = NSSelectorFromString("invalidate")
    // All 9 system items recognized by MenuBarAgent (battery, bluetooth, clock,
    // displays, keyboard, volume, wifi, screenMirroring, Control Center).
    private static let allSystemItems: NSArray = (0...8).map(NSNumber.init(value:)) as NSArray

    private struct Symbols {
        let configClass: AnyClass
        let assertionClass: NSObject.Type
        let allocIMP: IMP
        let initConfigIMP: IMP
        let activateIMP: IMP
        let invalidateIMP: IMP
    }

    private static let resolved: Symbols? = {
        guard dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_LAZY) != nil,
              let cfgCls = NSClassFromString("MBAssessmentModeConfiguration"),
              let assCls = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
              let allocM = class_getClassMethod(cfgCls, allocSel),
              let initM = class_getInstanceMethod(cfgCls, initConfigSel),
              let actM = class_getInstanceMethod(assCls, activateSel),
              let invM = class_getInstanceMethod(assCls, invalidateSel) else { return nil }
        return Symbols(configClass: cfgCls, assertionClass: assCls,
                       allocIMP: method_getImplementation(allocM),
                       initConfigIMP: method_getImplementation(initM),
                       activateIMP: method_getImplementation(actM),
                       invalidateIMP: method_getImplementation(invM))
    }()

    static var isAvailable: Bool { resolved != nil }

    static func makeConfiguration(allowedBundleIDs: [String]) -> AnyObject? {
        guard let s = resolved else { return nil }
        typealias AllocFn = @convention(c) (AnyClass, Selector) -> UnsafeMutableRawPointer?
        typealias InitFn = @convention(c) (UnsafeMutableRawPointer, Selector, NSArray, NSArray) -> UnsafeMutableRawPointer?
        guard let raw = unsafeBitCast(s.allocIMP, to: AllocFn.self)(s.configClass, allocSel),
              let obj = unsafeBitCast(s.initConfigIMP, to: InitFn.self)(raw, initConfigSel, allSystemItems, allowedBundleIDs as NSArray)
        else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(obj).takeRetainedValue()
    }

    static func makeAssertion() -> AnyObject? { resolved?.assertionClass.init() }

    static func activate(_ assertion: AnyObject, configuration: AnyObject, completion: @escaping (NSError?) -> Void) {
        guard let s = resolved else { completion(NSError(domain: "OmniStats.MenuBar", code: -1)); return }
        typealias ActivateFn = @convention(c) (AnyObject, Selector, AnyObject, @convention(block) (NSError?) -> Void) -> Void
        let block: @convention(block) (NSError?) -> Void = { error in completion(error) }
        unsafeBitCast(s.activateIMP, to: ActivateFn.self)(assertion, activateSel, configuration, block)
    }

    static func invalidate(_ assertion: AnyObject) {
        guard let s = resolved else { return }
        typealias InvalidateFn = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(s.invalidateIMP, to: InvalidateFn.self)(assertion, invalidateSel)
    }
}

protocol MenuBarAllowlistDriver: AnyObject {
    var isAvailable: Bool { get }
    func apply(allowedBundleIDs: Set<String>?, completion: @escaping (Bool) -> Void)
    func reset()
}

final class MenuBarAssessmentDriver: MenuBarAllowlistDriver {
    private var activeAssertion: AnyObject?
    private var activeAllowed: Set<String>?
    private var generation: UInt64 = 0

    var isAvailable: Bool { MenuBarAssessmentBridge.isAvailable }

    func apply(allowedBundleIDs: Set<String>?, completion: @escaping (Bool) -> Void) {
        guard let allowed = allowedBundleIDs else {
            reset()
            completion(true)
            return
        }
        if allowed == activeAllowed, activeAssertion != nil {
            completion(true)
            return
        }
        if let old = activeAssertion {
            activeAssertion = nil
            activeAllowed = nil
            MenuBarAssessmentBridge.invalidate(old)
        }
        generation &+= 1
        let expected = generation
        guard let config = MenuBarAssessmentBridge.makeConfiguration(allowedBundleIDs: allowed.sorted()),
              let assertion = MenuBarAssessmentBridge.makeAssertion() else {
            completion(false)
            return
        }
        activeAssertion = assertion
        activeAllowed = allowed
        MenuBarAssessmentBridge.activate(assertion, configuration: config) { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.generation == expected else { return }
                if error != nil { self.activeAllowed = nil }
                completion(error == nil)
            }
        }
    }

    func reset() {
        generation &+= 1
        if let old = activeAssertion {
            activeAssertion = nil
            activeAllowed = nil
            MenuBarAssessmentBridge.invalidate(old)
        }
    }

    deinit { reset() }
}

private final class GlobalHotKey {
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init?(_ hotKey: MenuBarHotKey, action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue().action()
            return noErr
        }, 1, &spec, context, &handler)
        let identifier = EventHotKeyID(signature: OSType(0x4F4D_5342), id: 1)   // "OMSB"
        let registered = RegisterEventHotKey(hotKey.keyCode, hotKey.modifiers, identifier,
                                             GetApplicationEventTarget(), 0, &reference)
        guard installed == noErr, registered == noErr else { return nil }
    }
    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}

// Hides other apps' menu-bar icons behind OmniStats' ‹ control with no permissions:
// - macOS 13–26: Hidden-Bar style wide divider pushes items left of | off-screen.
// - macOS 27+: MenuBarClientCore allowlist hides selected apps natively via MenuBarAgent.
final class MenuBarManager: ObservableObject {
    @Published private(set) var expanded = false
    @Published private(set) var expandedAll = false
    @Published private(set) var misordered = false
    @Published private(set) var hotKeyFailed = false
    @Published private(set) var needsApplicationsFolder = false
    @Published private(set) var activationFailed = false
    @Published private(set) var candidateApps: [MenuBarCandidateApp] = []

    static let toggleName = "omnistats.menubar.toggle"
    static let dividerName = "omnistats.menubar.divider"
    static let alwaysHiddenName = "omnistats.menubar.alwaysHidden"
    private static let dividerWidth: CGFloat = 12

    struct InstalledAppSummary: Equatable {
        let bundleID: String
        let name: String
        let url: URL
    }

    let backend: MenuBarBackend
    private let store: ConfigStore
    private let defaults: UserDefaults
    private let driver: MenuBarAllowlistDriver
    private let isInstalled: () -> Bool
    private let environmentProvider: (() -> (processes: [MenuBarProcessInfo], installed: [InstalledAppSummary]))?
    private let createsStatusItems: Bool
    private let anchor: () -> CGFloat?

    private var applied: MenuBarSettings?
    private var toggle: NSStatusItem?
    private var divider: NSStatusItem?
    private var alwaysHidden: NSStatusItem?
    private var hotKey: GlobalHotKey?
    private var rehideTimer: Timer?
    private var bag = Set<AnyCancellable>()
    private var screenObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var cachedInstalledApps: [InstalledAppSummary] = []
    private var hasScannedDisk = false

    // `anchor`: OmniStats' own icon, as a distance from its screen's right edge.
    init(store: ConfigStore,
         defaults: UserDefaults = .standard,
         backend: MenuBarBackend = MenuBarLayout.backend(),
         driver: MenuBarAllowlistDriver = MenuBarAssessmentDriver(),
         isInstalled: @escaping () -> Bool = { MenuBarLayout.isInSystemApplications() },
         environment: (() -> (processes: [MenuBarProcessInfo], installed: [InstalledAppSummary]))? = nil,
         createsStatusItems: Bool = true,
         anchor: @escaping () -> CGFloat? = { nil }) {
        self.store = store
        self.defaults = defaults
        self.backend = backend
        self.driver = driver
        self.isInstalled = isInstalled
        self.environmentProvider = environment
        self.createsStatusItems = createsStatusItems
        self.anchor = anchor

        store.$config
            .map {
                MenuBarSettings(hiding: $0.menuBarHiding, alwaysHidden: $0.menuBarAlwaysHidden,
                                hotKey: $0.menuBarHotKey, hiddenApps: $0.menuBarHiddenApps,
                                alwaysHiddenApps: $0.menuBarAlwaysHiddenApps)
            }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] settings in self?.apply(settings) }
            .store(in: &bag)

        if backend == .divider {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                    guard let self, !self.expanded else { return }
                    self.collapse()
                }
        } else if environment == nil {
            let wsCenter = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                let token = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.handleWorkspaceChange()
                }
                workspaceObservers.append(token)
            }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        let wsCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { wsCenter.removeObserver($0) }
        rehideTimer?.invalidate()
        driver.reset()
    }

    func shutdown() {
        removeAll()
        hotKey = nil
    }

    var isSupported: Bool {
        backend == .divider ? MenuBarLayout.isSupported(majorVersion: 26) : driver.isAvailable
    }

    private struct MenuBarSettings: Equatable {
        var hiding: Bool
        var alwaysHidden: Bool
        var hotKey: MenuBarHotKey?
        var hiddenApps: [String]
        var alwaysHiddenApps: [String]
    }

    private func apply(_ settings: MenuBarSettings) {
        defer { applied = settings }
        guard settings.hiding, isSupported else {
            removeAll(); hotKey = nil; hotKeyFailed = false
            return
        }
        if settings.hotKey != applied?.hotKey || hotKey == nil {
            hotKey = nil
            hotKey = settings.hotKey.flatMap { GlobalHotKey($0) { [weak self] in self?.toggleExpanded(all: false) } }
            hotKeyFailed = settings.hotKey != nil && hotKey == nil
        }

        switch backend {
        case .divider:
            // A shortcut change alone leaves the icons where they are.
            guard settings.hiding != applied?.hiding || settings.alwaysHidden != applied?.alwaysHidden || toggle == nil else { return }
            if toggle == nil { createToggleAndDivider() }
            if settings.alwaysHidden, alwaysHidden == nil {
                alwaysHidden = makeItem(Self.alwaysHiddenName, leftOf: Self.dividerName, image: Self.dividerImage(dashed: true))
            } else if !settings.alwaysHidden, let item = alwaysHidden {
                remove(item); alwaysHidden = nil
            }
            // Start hidden once the status bar has laid the items out.
            expand(all: false, autoHide: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.collapse() }

        case .allowlist:
            let hadToggle = toggle != nil || !createsStatusItems
            if createsStatusItems, toggle == nil { createOnlyToggle() }
            if !hasScannedDisk { reloadApps(rescanDisk: true) }
            let rulesChanged = settings.hiding != applied?.hiding
                || settings.hiddenApps != applied?.hiddenApps
                || settings.alwaysHiddenApps != applied?.alwaysHiddenApps
            guard rulesChanged || !hadToggle else { return }
            if !Set(settings.hiddenApps).union(settings.alwaysHiddenApps).isEmpty {
                reloadApps(rescanDisk: false)
            }
            collapse()
        }
    }

    private func createOnlyToggle() {
        toggle = makeItem(Self.toggleName, leftOf: nil, image: nil)
        configureToggleButton()
    }

    private func createToggleAndDivider() {
        createOnlyToggle()
        divider = makeItem(Self.dividerName, leftOf: Self.toggleName, image: Self.dividerImage(dashed: false))
    }

    private func configureToggleButton() {
        toggle?.button?.target = self
        toggle?.button?.action = #selector(toggleClicked)
        toggle?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        toggle?.button?.toolTip = L.t("mb.toggleHelp")
        updateToggle()
    }

    // Preferred positions count from the right edge of the screen. A new item goes
    // just left of its neighbour (‹ just left of OmniStats' own icon), so it stays
    // visible on a crowded bar; afterwards the user's ⌘-drag position wins.
    private func makeItem(_ name: String, leftOf neighbour: String?, image: NSImage?) -> NSStatusItem {
        let key = "NSStatusItem Preferred Position \(name)"
        if defaults.object(forKey: key) == nil {
            let base = neighbour.flatMap { defaults.object(forKey: "NSStatusItem Preferred Position \($0)") as? Double }
                ?? anchor().map(Double.init)
                ?? defaults.object(forKey: "NSStatusItem Preferred Position Item-0") as? Double ?? 0
            defaults.set(base + 1, forKey: key)
        }
        let item = NSStatusBar.system.statusItem(withLength: image == nil ? NSStatusItem.variableLength : Self.dividerWidth)
        item.autosaveName = name
        if let image { item.button?.image = image; item.button?.appearsDisabled = true }
        return item
    }

    // Removing an item deletes its stored position; keep the user's arrangement.
    private func remove(_ item: NSStatusItem) {
        let key = "NSStatusItem Preferred Position \(item.autosaveName ?? "")"
        let position = defaults.object(forKey: key)
        NSStatusBar.system.removeStatusItem(item)
        if let position { defaults.set(position, forKey: key) }
    }
    private func removeAll() {
        rehideTimer?.invalidate(); rehideTimer = nil
        driver.reset()
        [alwaysHidden, divider, toggle].compactMap { $0 }.forEach(remove)
        alwaysHidden = nil; divider = nil; toggle = nil
        expanded = false; expandedAll = false; misordered = false
        needsApplicationsFolder = false; activationFailed = false
    }

    @objc private func toggleClicked() {
        let all = NSEvent.modifierFlags.contains(.option) || NSApp.currentEvent?.type == .rightMouseUp
        toggleExpanded(all: all)
    }
    func toggleExpanded(all: Bool) {
        if expanded && (!all || expandedAll) { collapse() } else { expand(all: all, autoHide: true) }
    }

    func expand(all: Bool, autoHide: Bool) {
        switch backend {
        case .divider:
            guard let divider else { return }
            divider.length = Self.dividerWidth
            alwaysHidden?.length = all ? Self.dividerWidth : collapsedLength
        case .allowlist:
            guard toggle != nil || !createsStatusItems else { return }
        }
        expanded = true
        expandedAll = all
        updateToggle()
        if backend == .allowlist { syncAllowlist() }
        rehideTimer?.invalidate(); rehideTimer = nil
        let seconds = store.config.menuBarAutoHide
        if autoHide && seconds > 0 { scheduleRehide(after: TimeInterval(seconds)) }
    }

    func collapse() {
        rehideTimer?.invalidate(); rehideTimer = nil
        switch backend {
        case .divider:
            guard let divider else { return }
            expandedAll = false
            // Positions are only meaningful with every divider at its narrow width;
            // after widening one, read them once the status bar has re-laid out.
            let wide = [divider, alwaysHidden].compactMap { $0 }.contains { $0.length != Self.dividerWidth }
            divider.length = Self.dividerWidth
            alwaysHidden?.length = Self.dividerWidth
            if wide {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.collapseIfOrdered() }
            } else {
                collapseIfOrdered()
            }
        case .allowlist:
            guard toggle != nil || !createsStatusItems else { return }
            expanded = false
            expandedAll = false
            updateToggle()
            syncAllowlist()
        }
    }

    private func collapseIfOrdered() {
        guard let divider else { return }
        let ordered = MenuBarLayout.isOrdered(toggle: toggle?.button?.window?.frame.minX,
                                              divider: divider.button?.window?.frame.minX,
                                              alwaysHidden: alwaysHidden?.button?.window?.frame.minX,
                                              usesAlwaysHidden: alwaysHidden != nil)
        if misordered == ordered { misordered = !ordered }
        guard ordered else { expanded = true; expandedAll = false; updateToggle(); return }
        divider.length = collapsedLength
        alwaysHidden?.length = collapsedLength
        expanded = false
        expandedAll = false
        updateToggle()
    }

    private func scheduleRehide(after seconds: TimeInterval) {
        let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self else { return }
            let screens = NSScreen.screens.map(\.frame)
            if MenuBarLayout.pointerInMenuBar(NSEvent.mouseLocation, screens: screens) {
                self.scheduleRehide(after: 3)
            } else {
                self.collapse()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        rehideTimer = timer
    }

    private var collapsedLength: CGFloat {
        MenuBarLayout.collapsedLength(screenWidths: NSScreen.screens.map(\.frame.width))
    }
    private func updateToggle() {
        let name = expanded ? "chevron.right" : "chevron.left"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: L.t(expanded ? "mb.hide" : "mb.show"))
        image?.isTemplate = true
        toggle?.button?.image = image
    }
    private static func dividerImage(dashed: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 6, height: 16), flipped: false) { rect in
            let path = NSBezierPath()
            path.move(to: NSPoint(x: rect.midX, y: 2)); path.line(to: NSPoint(x: rect.midX, y: rect.maxY - 2))
            path.lineWidth = 1.5
            if dashed { path.setLineDash([2, 2], count: 2, phase: 0) }
            NSColor.black.setStroke(); path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - macOS 27+ app discovery & allowlist sync

    private func handleWorkspaceChange() {
        guard backend == .allowlist else { return }
        if hasScannedDisk { reloadApps(rescanDisk: false) }
        if store.config.menuBarHiding { syncAllowlist() }
    }

    func reloadApps(rescanDisk: Bool = true) {
        guard backend == .allowlist else { return }
        let snapshot = currentEnvironment(rescanDisk: rescanDisk)
        hasScannedDisk = true
        candidateApps = Self.buildCandidateApps(
            processes: snapshot.processes,
            installed: snapshot.installed,
            configuredIDs: Set(store.config.menuBarHiddenApps).union(store.config.menuBarAlwaysHiddenApps),
            ownBundleID: Bundle.main.bundleIdentifier)
    }

    private func currentEnvironment(rescanDisk: Bool = false) -> (processes: [MenuBarProcessInfo], installed: [InstalledAppSummary]) {
        if let environmentProvider { return environmentProvider() }
        if rescanDisk || !hasScannedDisk {
            cachedInstalledApps = Self.scanInstalledApps(ownBundleID: Bundle.main.bundleIdentifier)
            hasScannedDisk = true
        }
        let processes: [MenuBarProcessInfo] = NSWorkspace.shared.runningApplications.compactMap { app in
            guard let id = app.bundleIdentifier, !id.isEmpty else { return nil }
            return MenuBarProcessInfo(bundleID: id, bundlePath: app.bundleURL?.path,
                                      name: app.localizedName, isAccessory: app.activationPolicy == .accessory)
        }
        return (processes, cachedInstalledApps)
    }

    private func syncAllowlist() {
        guard backend == .allowlist, store.config.menuBarHiding else {
            if needsApplicationsFolder { needsApplicationsFolder = false }
            if activationFailed { activationFailed = false }
            driver.reset()
            return
        }
        guard isInstalled() else {
            if !needsApplicationsFolder { needsApplicationsFolder = true }
            if activationFailed { activationFailed = false }
            driver.reset()
            return
        }
        if needsApplicationsFolder { needsApplicationsFolder = false }

        let excluded: Set<String>
        if expanded && expandedAll {
            excluded = []
        } else if expanded {
            excluded = Set(store.config.menuBarAlwaysHiddenApps)
        } else {
            excluded = Set(store.config.menuBarHiddenApps).union(store.config.menuBarAlwaysHiddenApps)
        }
        guard !excluded.isEmpty else {
            if activationFailed { activationFailed = false }
            driver.reset()
            return
        }

        let snapshot = currentEnvironment(rescanDisk: false)
        var topLevel: [String: String] = [:]
        for app in snapshot.installed {
            topLevel[app.bundleID] = (app.url.path as NSString).standardizingPath
        }
        let allowed = MenuBarLayout.allowedBundleIDs(
            processes: snapshot.processes,
            installedTopLevelApps: topLevel,
            excludedApps: excluded)
        driver.apply(allowedBundleIDs: allowed) { [weak self] ok in
            guard let self else { return }
            if self.activationFailed == ok { self.activationFailed = !ok }
        }
    }

    static func buildCandidateApps(processes: [MenuBarProcessInfo],
                                   installed: [InstalledAppSummary],
                                   configuredIDs: Set<String>,
                                   ownBundleID: String? = Bundle.main.bundleIdentifier) -> [MenuBarCandidateApp] {
        var topLevelByLower: [String: InstalledAppSummary] = [:]
        var topLevelPaths: [(lowerID: String, path: String)] = []
        for app in installed where !MenuBarLayout.isProtectedBundleID(app.bundleID, ownBundleID: ownBundleID) {
            let lower = app.bundleID.lowercased()
            topLevelByLower[lower] = app
            topLevelPaths.append((lower, (app.url.path as NSString).standardizingPath))
        }

        var runningLower = Set<String>()
        var accessoryLower = Set<String>()
        var standaloneRunning: [String: MenuBarProcessInfo] = [:]

        for proc in processes where !MenuBarLayout.isProtectedBundleID(proc.bundleID, ownBundleID: ownBundleID) {
            let lower = proc.bundleID.lowercased()
            let stdPath = proc.bundlePath.map { ($0 as NSString).standardizingPath }
            if topLevelByLower[lower] != nil {
                runningLower.insert(lower)
                if proc.isAccessory { accessoryLower.insert(lower) }
                continue
            }
            // Attribute embedded LoginItem/XPC helpers inside App.app/Contents/... to their parent app.
            if let stdPath, let owner = topLevelPaths.first(where: { stdPath.hasPrefix($0.path + "/") }) {
                runningLower.insert(owner.lowerID)
                if proc.isAccessory { accessoryLower.insert(owner.lowerID) }
                continue
            }
            if let stdPath, stdPath.contains(".app/Contents/") {
                continue   // nested helper of an unlisted bundle; avoid cluttering the picker
            }
            runningLower.insert(lower)
            if proc.isAccessory { accessoryLower.insert(lower) }
            if standaloneRunning[lower] == nil { standaloneRunning[lower] = proc }
        }

        var result: [MenuBarCandidateApp] = []
        var emittedLower = Set<String>()

        for app in installed where !MenuBarLayout.isProtectedBundleID(app.bundleID, ownBundleID: ownBundleID) {
            let lower = app.bundleID.lowercased()
            guard emittedLower.insert(lower).inserted else { continue }
            result.append(MenuBarCandidateApp(
                bundleID: app.bundleID,
                name: app.name,
                url: app.url,
                isRunning: runningLower.contains(lower),
                isMenuBarUtility: accessoryLower.contains(lower)))
        }

        for (lower, proc) in standaloneRunning where emittedLower.insert(lower).inserted {
            let url = proc.bundlePath.map(URL.init(fileURLWithPath:))
            let fallbackName = url?.deletingPathExtension().lastPathComponent ?? proc.bundleID
            result.append(MenuBarCandidateApp(
                bundleID: proc.bundleID,
                name: proc.name ?? fallbackName,
                url: url,
                isRunning: true,
                isMenuBarUtility: proc.isAccessory))
        }

        for id in configuredIDs where !MenuBarLayout.isProtectedBundleID(id, ownBundleID: ownBundleID) {
            let lower = id.lowercased()
            guard emittedLower.insert(lower).inserted else { continue }
            result.append(MenuBarCandidateApp(
                bundleID: id, name: id, url: nil, isRunning: false, isMenuBarUtility: false))
        }

        return result.sorted { a, b in
            let rankA = a.isMenuBarUtility && a.isRunning ? 0 : (a.isRunning ? 1 : 2)
            let rankB = b.isMenuBarUtility && b.isRunning ? 0 : (b.isRunning ? 1 : 2)
            if rankA != rankB { return rankA < rankB }
            let cmp = a.name.localizedCaseInsensitiveCompare(b.name)
            return cmp == .orderedSame ? a.bundleID < b.bundleID : cmp == .orderedAscending
        }
    }

    private static func scanInstalledApps(ownBundleID: String?) -> [InstalledAppSummary] {
        let fm = FileManager.default
        let roots = [URL(fileURLWithPath: "/Applications"),
                     fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        var found: [InstalledAppSummary] = []
        var seen = Set<String>()
        func consider(_ url: URL) {
            guard url.pathExtension == "app", let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
                  !MenuBarLayout.isProtectedBundleID(id, ownBundleID: ownBundleID),
                  seen.insert(id.lowercased()).inserted else { return }
            let info = bundle.infoDictionary ?? [:]
            let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
            found.append(InstalledAppSummary(bundleID: id, name: name, url: url))
        }
        for root in roots {
            for item in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
                if item.pathExtension == "app" { consider(item); continue }
                guard (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                for child in (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)) ?? [] {
                    consider(child)
                }
            }
        }
        return found
    }
}
