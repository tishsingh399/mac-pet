// MacPet · a desktop companion that hatches from an egg and grows while your Mac is awake.
// Native AppKit, no dependencies. Build with ./build.sh, then open MacPet.app.
//
// v2 (2026-10-08): follows your cursor, reacts to keystrokes, mochi stretch on drag,
// water reminders, low-battery warning, too-many-tabs nag, Pomodoro timer,
// macpet:// URL events from Claude Code hooks, and "Ask the dog…" which runs a
// Claude Code prompt in a folder you pick and reports back in a speech bubble.

import AppKit
import IOKit.ps
import ServiceManagement

// MARK: - Growth model

enum Stage: Int, CaseIterable {
    case egg, puppy, adult
    var sprite: String { ["egg", "puppy", "adult"][rawValue] }
    var height: CGFloat { [88, 116, 124][rawValue] }   // on-screen height of the sitting dog
    var label: String { ["Egg", "Puppy", "Grown dog"][rawValue] }
}

/// Awake time needed to reach each stage. Egg hatches after 2 hours, dog is grown after 3 days.
let stageThresholds: [Stage: TimeInterval] = [.egg: 0, .puppy: 2 * 3600, .adult: 72 * 3600]

struct Prefs {
    static let d = UserDefaults.standard
    static var awake: TimeInterval { get { d.double(forKey: "awakeSeconds") } set { d.set(newValue, forKey: "awakeSeconds") } }
    static var name: String { get { d.string(forKey: "petName") ?? "Bee" } set { d.set(newValue, forKey: "petName") } }
    static var waterOn: Bool { get { d.object(forKey: "waterOn") as? Bool ?? true } set { d.set(newValue, forKey: "waterOn") } }
    static var waterMinutes: Int { get { max(5, d.integer(forKey: "waterMinutes") == 0 ? 45 : d.integer(forKey: "waterMinutes")) } set { d.set(newValue, forKey: "waterMinutes") } }
    static var tabsOn: Bool { get { d.object(forKey: "tabsOn") as? Bool ?? true } set { d.set(newValue, forKey: "tabsOn") } }
    static var tabLimit: Int { get { d.integer(forKey: "tabLimit") == 0 ? 25 : d.integer(forKey: "tabLimit") } set { d.set(newValue, forKey: "tabLimit") } }
    static var soundOn: Bool { get { d.object(forKey: "soundOn") as? Bool ?? false } set { d.set(newValue, forKey: "soundOn") } }
    static var keysOn: Bool { get { d.object(forKey: "keysOn") as? Bool ?? true } set { d.set(newValue, forKey: "keysOn") } }
    static var followOn: Bool { get { d.object(forKey: "followOn") as? Bool ?? false } set { d.set(newValue, forKey: "followOn") } }
    static var wanderOn: Bool { get { d.object(forKey: "wanderOn") as? Bool ?? false } set { d.set(newValue, forKey: "wanderOn") } }
    static var savedX: CGFloat? { get { d.object(forKey: "savedX") as? CGFloat } set { d.set(newValue, forKey: "savedX") } }
    static var savedY: CGFloat? { get { d.object(forKey: "savedY") as? CGFloat } set { d.set(newValue, forKey: "savedY") } }
    static var lastFolder: String? { get { d.string(forKey: "lastFolder") } set { d.set(newValue, forKey: "lastFolder") } }
}

final class Pet {
    var awake: TimeInterval { get { Prefs.awake } set { Prefs.awake = newValue } }
    var name: String { get { Prefs.name } set { Prefs.name = newValue } }
    var stage: Stage {
        if !UserDefaults.standard.bool(forKey: "growthMode") { return .adult }
        if awake >= stageThresholds[.adult]! { return .adult }
        if awake >= stageThresholds[.puppy]! { return .puppy }
        return .egg
    }
    var nextStage: Stage? { Stage(rawValue: stage.rawValue + 1) }
    var timeToNextStage: TimeInterval? {
        guard let next = nextStage else { return nil }
        return max(0, stageThresholds[next]! - awake)
    }
    func skipToNextStage() { if let next = nextStage { awake = stageThresholds[next]! } }
    func reset() { awake = 0 }
}

func prettyDuration(_ t: TimeInterval) -> String {
    let h = Int(t) / 3600, m = (Int(t) % 3600) / 60
    if h >= 24 { return "\(h / 24)d \(h % 24)h" }
    if h > 0 { return "\(h)h \(m)m" }
    return "\(m)m"
}

// MARK: - System probes

func batteryStatus() -> (percent: Int, onBattery: Bool)? {
    guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(snap)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for ps in list {
        guard let desc = IOPSGetPowerSourceDescription(snap, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
        let cap = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
        let mx = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
        let state = desc[kIOPSPowerSourceStateKey as String] as? String
        return (cap * 100 / max(mx, 1), state == kIOPSBatteryPowerValue)
    }
    return nil
}

/// Counts open tabs in Chrome and Safari. Only asks browsers that are already running,
/// so it never launches one. First use triggers a macOS Automation permission prompt.
func openTabCount() -> Int {
    let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.localizedName })
    var total = 0
    for app in ["Google Chrome", "Safari"] where running.contains(app) {
        let src = """
        tell application "\(app)"
            set n to 0
            repeat with w in windows
                set n to n + (count of tabs of w)
            end repeat
            return n
        end tell
        """
        var err: NSDictionary?
        if let r = NSAppleScript(source: src)?.executeAndReturnError(&err) { total += Int(r.int32Value) }
    }
    return total
}

func logEvent(_ text: String) {
    let logURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("mac-pet/events.log")
    let line = "\(Date()) \(text)\n"
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
    else { try? line.write(to: logURL, atomically: true, encoding: .utf8) }
}

// MARK: - Sprite loading

func loadSprite(_ name: String) -> NSImage {
    let url = Bundle.main.url(forResource: name, withExtension: "png")
        ?? URL(fileURLWithPath: "Sprites/\(name).png")
    return NSImage(contentsOf: url) ?? NSImage(size: NSSize(width: 64, height: 64))
}

func flipped(_ image: NSImage) -> NSImage {
    let out = NSImage(size: image.size)
    out.lockFocus()
    let t = NSAffineTransform()
    t.translateX(by: image.size.width, yBy: 0)
    t.scaleX(by: -1, yBy: 1)
    t.concat()
    image.draw(in: NSRect(origin: .zero, size: image.size))
    out.unlockFocus()
    return out
}

// MARK: - Pet view (sprite + speech bubble + mouse handling)

final class PetView: NSView {
    let sprite = NSImageView()
    let bubble = NSTextField(labelWithString: "")
    let bubbleBox = NSView()
    let padX: CGFloat = 10, padY: CGFloat = 6
    var onTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onDragEnd: (() -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    private var downPoint: CGPoint = .zero
    private var moved = false
    private var bubbleTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        sprite.imageScaling = .scaleProportionallyUpOrDown
        sprite.wantsLayer = true
        addSubview(sprite)

        bubbleBox.isHidden = true
        bubbleBox.wantsLayer = true
        bubbleBox.layer?.backgroundColor = NSColor(calibratedRed: 0.96, green: 0.95, blue: 0.91, alpha: 1).cgColor
        bubbleBox.layer?.borderColor = NSColor(calibratedRed: 0.09, green: 0.12, blue: 0.20, alpha: 1).cgColor
        bubbleBox.layer?.borderWidth = 2
        bubbleBox.layer?.cornerRadius = 6
        addSubview(bubbleBox)
        bubble.font = NSFont(name: "Menlo-Bold", size: 12) ?? .monospacedSystemFont(ofSize: 12, weight: .bold)
        bubble.textColor = NSColor(calibratedRed: 0.09, green: 0.12, blue: 0.20, alpha: 1) // 15.6:1 on bubble bg
        bubble.alignment = .center
        bubble.maximumNumberOfLines = 3
        bubble.lineBreakMode = .byWordWrapping
        bubble.usesSingleLineMode = false
        bubble.cell?.wraps = true
        bubble.cell?.isScrollable = false
        bubble.cell?.truncatesLastVisibleLine = false
        bubble.drawsBackground = false
        bubbleBox.addSubview(bubble)
    }
    required init?(coder: NSCoder) { fatalError() }

    func say(_ text: String, for seconds: TimeInterval = 2.5) {
        bubble.stringValue = text
        // Measure the words, centre them inside a padded box. (NSTextField draws from the top, so the box is separate.)
        let maxW = bounds.width - 8
        let rect = (text as NSString).boundingRect(with: NSSize(width: maxW - padX * 2, height: 80),
                                                   options: [.usesLineFragmentOrigin],
                                                   attributes: [.font: bubble.font!])
        let tw = ceil(rect.width) + 12, th = ceil(rect.height) + 4   // NSTextField pads its text; give it slack so nothing is clipped
        bubbleBox.frame.size = NSSize(width: tw + padX * 2, height: th + padY * 2)
        bubble.frame = NSRect(x: padX, y: padY, width: tw, height: th)
        placeBubble()
        bubbleBox.isHidden = false
        bubbleTimer?.invalidate()
        bubbleTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.bubbleBox.isHidden = true
        }
    }

    func placeBubble() {
        let y = min(sprite.frame.maxY + 4, bounds.height - bubbleBox.frame.height)
        bubbleBox.frame.origin = CGPoint(x: max(0, (bounds.width - bubbleBox.frame.width) / 2), y: y)
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = NSEvent.mouseLocation
        moved = false
    }
    override func mouseDragged(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        if hypot(p.x - downPoint.x, p.y - downPoint.y) > 4 { moved = true }
        if moved { onDrag?(CGPoint(x: p.x - downPoint.x, y: p.y - downPoint.y)); downPoint = p }
    }
    override func rightMouseDown(with event: NSEvent) { onRightClick?() }
    override func mouseUp(with event: NSEvent) {
        if moved { onDragEnd?() } else if event.clickCount == 2 { onDoubleTap?() } else { onTap?() }
    }
}

// MARK: - Behaviour

enum Mood { case idle, walking, sleeping, wobbling, typing, working, waiting, celebrating }
enum Pose: String, CaseIterable {
    case sleep, idle, type, alert, wave, walk, bow, turn, jump, shake
    /// Frames from the GIFs face right and share one pixel scale; the sheet frames face left.
    var fromGif: Bool { [.walk, .bow, .turn, .jump, .shake].contains(self) }
    /// On-screen height of this pose as a fraction of the sitting dog's height. Canvas pixel scale is irrelevant.
    var heightFactor: CGFloat {
        switch self {
        case .idle, .alert, .wave, .turn, .shake: return 1.0
        case .type: return 0.95
        case .sleep: return 0.85
        case .walk: return 0.92
        case .bow: return 0.78
        case .jump: return 1.08
        }
    }
    var frameRate: TimeInterval { self == .walk ? 0.09 : (self == .turn ? 0.18 : (fromGif ? 0.22 : (self == .sleep ? 0.9 : (self == .type ? 0.22 : 0.6)))) }
}
enum Trick: String, CaseIterable {
    case jump = "Jump", spin = "Spin", bow = "Play bow", shake = "Shake paw", playDead = "Play dead", zoomies = "Zoomies", speak = "Speak"
    var duration: TimeInterval { [.jump: 0.9, .spin: 1.45, .bow: 1.8, .shake: 1.8, .playDead: 3.2, .zoomies: 2.4, .speak: 1.6][self]! }
}

final class PetController: NSObject, NSMenuDelegate {
    let pet = Pet()
    let window: NSWindow
    let view: PetView
    var statusItem: NSStatusItem!
    var stage: Stage
    var images: [Stage: (left: NSImage, right: NSImage)] = [:]
    /// Grown-dog pose frames from the sprite sheet (adult_<pose>_<n>.png). Falls back to the single sprite.
    var poseFrames: [Pose: [(left: NSImage, right: NSImage)]] = [:]
    var poseOverride: (pose: Pose, until: TimeInterval)?
    var trick: (kind: Trick, start: TimeInterval, originX: CGFloat)?
    var displayPose: Pose = .idle
    var strollHome: CGFloat?
    let speech = NSSpeechSynthesizer()

    // motion
    var mood: Mood = .idle
    var moodUntil: TimeInterval = 0
    var facingRight = false
    var walkTarget: CGFloat = 0
    var t: TimeInterval = 0
    var hopVelocity: CGFloat = 0
    var hopOffset: CGFloat = 0
    var falling = false
    var squashX: CGFloat = 1, squashY: CGFloat = 1   // mochi
    var dragging = false
    var lastGrowthTick = Date()

    // reflexes
    var keyMonitor: Any?
    var keystrokes = 0
    var typingUntil: TimeInterval = 0
    var waterTimer: Timer?
    var batteryWarnedAt = 101
    var lastTabNag = Date.distantPast
    var lastNudge: TimeInterval = 0

    // pomodoro
    var pomodoroEnd: Date?
    var pomodoroIsBreak = false
    var pomodoroTimer: Timer?

    // agent
    var agentTask: Process?
    var lastAnswerURL: URL?

    let bubbleRoom: CGFloat = 52
    let floorPad: CGFloat = 56   // room below the feet so tipped-over poses are not clipped (hidden behind the Dock)
    let sidePad: CGFloat = 70   // room either side for the speech bubble

    override init() {
        stage = pet.stage
        for s in Stage.allCases {
            let img = loadSprite(s.sprite)
            images[s] = (img, flipped(img))
        }
        for pose in Pose.allCases {
            var frames: [(left: NSImage, right: NSImage)] = []
            var i = 0
            while let url = Bundle.main.url(forResource: "adult_\(pose.rawValue)_\(i)", withExtension: "png"),
                  let img = NSImage(contentsOf: url) {
                frames.append(pose.fromGif ? (flipped(img), img) : (img, flipped(img))); i += 1
            }
            if !frames.isEmpty { poseFrames[pose] = frames }
        }
        if let idle = poseFrames[.idle]?.first { images[.adult] = idle }  // pose canvas drives the adult's size
        var loaded = ""
        for pose in Pose.allCases { loaded += "\(pose.rawValue)=\(poseFrames[pose]?.count ?? 0) " }
        let logURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("mac-pet/events.log")
        let line = "\(Date()) launched · poses \(loaded)· accessibility=\(AXIsProcessTrusted())\n"
        if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
        else { try? line.write(to: logURL, atomically: true, encoding: .utf8) }
        let frame = NSRect(x: 300, y: 0, width: 200, height: stage.height + bubbleRoom)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        window.isMovableByWindowBackground = false
        view = PetView(frame: NSRect(origin: .zero, size: frame.size))
        window.contentView = view
        super.init()

        layoutForStage()
        view.onTap = { [weak self] in self?.tapped() }
        view.onDoubleTap = { [weak self] in self?.doTrick(Trick.allCases.randomElement()!) }
        view.onDrag = { [weak self] d in self?.dragged(by: d) }
        view.onDragEnd = { [weak self] in
            guard let self else { return }
            self.dragging = false; self.falling = true; self.hopVelocity = 0
            Prefs.savedX = self.window.frame.origin.x; Prefs.savedY = self.floorY   // remember where it was left
        }
        view.onRightClick = { [weak self] in self?.openTalkPanel() }

        if let x = Prefs.savedX, let y = Prefs.savedY { window.setFrameOrigin(CGPoint(x: x, y: y)) }
        placeOnFloor()
        window.orderFrontRegardless()
        setupStatusItem()
        registerURLHandler()

        Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.tick() }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.growthTick() }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.batteryTick() }
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.tabsTick() }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(screenWoke), name: NSWorkspace.didWakeNotification, object: nil)
        scheduleWater()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.stroll(standUp: true) }   // hourly: Bee walks, you stand up
        if Prefs.keysOn {
            if AXIsProcessTrusted() { startKeyMonitor() }
            else {
                let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(opts)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    self?.view.say("let me watch you type: allow MacPet in Accessibility", for: 8)
                }
                // keep checking; the monitor starts as soon as the grant lands
                Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] tm in
                    guard let self else { tm.invalidate(); return }
                    if AXIsProcessTrusted() { self.startKeyMonitor(); self.view.say("I can see you typing now"); tm.invalidate() }
                }
            }
        }
        if !UserDefaults.standard.bool(forKey: "loginAsked") {
            UserDefaults.standard.set(true, forKey: "loginAsked")
            try? SMAppService.mainApp.register()
        }
        logEvent("login item status: \(SMAppService.mainApp.status.rawValue) (1 = enabled)")
        pickNextMood()
    }

    // MARK: screen geometry
    /// The display under the dog's centre. Displays can have different bottom edges, so the dog must sit fully on one.
    var screen: NSScreen {
        let c = CGPoint(x: window.frame.midX, y: window.frame.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(c) })
            ?? NSScreen.screens.min(by: { abs($0.frame.midX - c.x) < abs($1.frame.midX - c.x) })
            ?? NSScreen.main!
    }
    let floorLift: CGFloat = 30   // feet sit this far above the screen edge so the dog reads as standing, not sunk
    var floorY: CGFloat { screen.visibleFrame.minY - floorPad + floorLift }
    var petCenterX: CGFloat { window.frame.midX }

    func placeOnFloor() {
        var o = window.frame.origin
        o.y = floorY
        o.x = min(max(o.x, screen.visibleFrame.minX), screen.visibleFrame.maxX - window.frame.width)
        window.setFrameOrigin(o)
        logEvent("floor · window \(window.frame) · screen \(screen.frame) visible \(screen.visibleFrame) · sprite bottom y=\(window.frame.minY + floorPad)")
    }

    func spriteSize(for pose: Pose) -> NSSize {
        guard stage == .adult, let f = poseFrames[pose]?.first else {
            let img = images[stage]!.left
            return NSSize(width: stage.height * img.size.width / img.size.height, height: stage.height)
        }
        let h = stage.height * pose.heightFactor
        return NSSize(width: h * f.left.size.width / f.left.size.height, height: h)
    }
    var baseSpriteSize: NSSize { spriteSize(for: displayPose) }
    /// Largest pose on screen, so the window can hold every pose without clipping.
    var maxSpriteSize: NSSize {
        var m = spriteSize(for: .idle)
        for p in Pose.allCases where poseFrames[p] != nil { let z = spriteSize(for: p); m.width = max(m.width, z.width); m.height = max(m.height, z.height) }
        return m
    }

    func layoutForStage() {
        let s = spriteSize(for: .idle)
        let m = maxSpriteSize
        let size = NSSize(width: max(m.width * 1.4, 120) + sidePad * 2, height: floorPad + m.height * 1.3 + 110 + bubbleRoom)   // 110 = highest hop
        var f = window.frame
        f.size = size
        window.setFrame(f, display: true)
        view.frame = NSRect(origin: .zero, size: size)
        view.sprite.frame = NSRect(x: (size.width - s.width) / 2, y: floorPad, width: s.width, height: s.height)
        view.sprite.image = facingRight ? images[stage]!.right : images[stage]!.left
        placeOnFloor()
    }

    func face(right: Bool) {
        guard right != facingRight else { return }
        facingRight = right
        view.sprite.image = facingRight ? images[stage]!.right : images[stage]!.left
    }

    func pose(for mood: Mood) -> Pose {
        switch mood {
        case .sleeping: return .sleep
        case .typing, .working: return .type
        case .waiting: return .alert
        case .celebrating: return .wave
        case .walking: return poseFrames[.walk] != nil ? .walk : .idle
        default: return .idle
        }
    }

    /// Picks the sprite for this tick: pose frames for the grown dog, the single sprite otherwise.
    func currentImage() -> NSImage {
        let pair: (left: NSImage, right: NSImage)
        if stage == .adult, !poseFrames.isEmpty {
            var p = pose(for: mood)
            if let o = poseOverride { if t < o.until { p = o.pose } else { poseOverride = nil } }
            displayPose = p
            let frames = poseFrames[p] ?? poseFrames[.idle]!
            let clock = trick.map { t - $0.start } ?? t
            pair = frames[Int(clock / p.frameRate) % frames.count]
        } else {
            pair = images[stage]!
        }
        return facingRight ? pair.right : pair.left
    }

    // MARK: menu bar
    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "MacPet")
        statusItem.button?.imagePosition = .imageLeft
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func item(_ title: String, _ sel: Selector?, on: Bool? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        if let on { i.state = on ? .on : .off }
        return i
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let typing = keyMonitor != nil ? "watching your keys" : "not allowed to see keys yet"
        let info = NSMenuItem(title: "\(pet.name) · \(typing)", action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)
        menu.addItem(.separator())
        menu.addItem(item("Talk to \(pet.name)… (or right-click \(pet.name))", #selector(openTalkPanel)))
        menu.addItem(item("Open notes folder", #selector(openNotes)))
        if agentTask != nil { menu.addItem(item("Stop current task", #selector(stopAgent))) }
        if lastAnswerURL != nil { menu.addItem(item("Open last answer", #selector(openLastAnswer))) }
        menu.addItem(.separator())
        if let end = pomodoroEnd {
            let left = max(0, Int(end.timeIntervalSinceNow))
            menu.addItem(item("\(pomodoroIsBreak ? "Break" : "Focus") · \(left / 60):\(String(format: "%02d", left % 60)) left", nil))
            menu.addItem(item("Stop Pomodoro", #selector(stopPomodoro)))
        } else {
            menu.addItem(item("Start Pomodoro (25 min)", #selector(startPomodoro)))
        }
        menu.addItem(.separator())
        let reflexes = NSMenu()
        reflexes.addItem(item("Wander around", #selector(toggleWander), on: Prefs.wanderOn))
        reflexes.addItem(item("Follow my cursor", #selector(toggleFollow), on: Prefs.followOn))
        reflexes.addItem(item("Sounds", #selector(toggleSound), on: Prefs.soundOn))
        reflexes.addItem(item("React to keystrokes", #selector(toggleKeys), on: Prefs.keysOn && keyMonitor != nil))
        reflexes.addItem(item("Water reminder every \(Prefs.waterMinutes) min", #selector(toggleWater), on: Prefs.waterOn))
        reflexes.addItem(item("Nag above \(Prefs.tabLimit) browser tabs", #selector(toggleTabs), on: Prefs.tabsOn))
        let r = NSMenuItem(title: "Reflexes", action: nil, keyEquivalent: "")
        menu.addItem(r); menu.setSubmenu(reflexes, for: r)
        let tricks = NSMenu()
        for tr in Trick.allCases {
            let i = NSMenuItem(title: tr.rawValue, action: #selector(trickFromMenu(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = tr.rawValue
            tricks.addItem(i)
        }
        let tItem = NSMenuItem(title: "Tricks (or double-click)", action: nil, keyEquivalent: "")
        menu.addItem(tItem); menu.setSubmenu(tricks, for: tItem)
        menu.addItem(item("Take a walk", #selector(takeAWalk)))
        menu.addItem(item("Pet \(pet.name)", #selector(tapped)))
        menu.addItem(item("Rename…", #selector(rename)))
        menu.addItem(item("Bring to me", #selector(bringToMouse)))
        menu.addItem(.separator())
        let login = item("Open at login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(item("Open Accessibility settings", #selector(openAccessibility)))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit MacPet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc func toggleFollow() { Prefs.followOn.toggle() }
    @objc func toggleWander() { Prefs.wanderOn.toggle() }
    @objc func toggleSound() { Prefs.soundOn.toggle() }
    @objc func toggleKeys() {
        if keyMonitor != nil { stopKeyMonitor(); Prefs.keysOn = false; return }
        Prefs.keysOn = true
        if AXIsProcessTrusted() { startKeyMonitor() }
        else {
            // Shows the macOS Accessibility prompt once; the user grants MacPet in System Settings.
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            view.say("allow me in Accessibility, then toggle again", for: 6)
        }
    }
    @objc func toggleWater() { Prefs.waterOn.toggle(); scheduleWater() }
    @objc func toggleTabs() { Prefs.tabsOn.toggle() }

    @objc func rename() {
        let alert = NSAlert()
        alert.messageText = "Name your pet"
        let field = NSTextField(string: pet.name)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            pet.name = field.stringValue.trimmingCharacters(in: .whitespaces)
            view.say("I'm \(pet.name)!")
        }
    }

    @objc func bringToMouse() {
        var o = window.frame.origin
        o.x = NSEvent.mouseLocation.x - window.frame.width / 2
        window.setFrameOrigin(o)
        placeOnFloor()
        view.say("Here!")
    }

    @objc func growNow() { pet.skipToNextStage(); checkGrowth() }
    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister(); view.say("won't start at login") }
            else { try SMAppService.mainApp.register(); view.say("I'll be here at login") }
        } catch { view.say("couldn't change login setting", for: 4); logEvent("login item error: \(error)") }
    }
    @objc func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func resetPet() { pet.reset(); checkGrowth() }
    @objc func screenWoke() { lastGrowthTick = Date() }

    // MARK: growth
    func growthTick() {
        let dt = min(Date().timeIntervalSince(lastGrowthTick), 60)
        lastGrowthTick = Date()
        pet.awake += dt
        checkGrowth()
    }

    func checkGrowth() {
        let newStage = pet.stage
        guard newStage != stage else { return }
        let grew = newStage.rawValue > stage.rawValue
        stage = newStage
        layoutForStage()
        setMood(.celebrating, for: 3)
        hopVelocity = grew ? 9 : 0
        switch (grew, newStage) {
        case (true, .puppy): view.say("I hatched!", for: 4)
        case (true, .adult): view.say("All grown up", for: 4)
        default: view.say("…", for: 2)
        }
    }

    // MARK: reflexes
    func startKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] _ in self?.keystroke() }
        logEvent("key monitor started · trusted=\(AXIsProcessTrusted()) · monitor=\(keyMonitor != nil)")
    }
    func stopKeyMonitor() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
    }
    func keystroke() {
        keystrokes += 1
        if keystrokes == 1 || keystrokes % 100 == 0 { logEvent("keystrokes seen: \(keystrokes)") }
        typingUntil = t + 1.5
        if mood != .working && mood != .waiting && mood != .celebrating {
            if mood != .typing { setMood(.typing, for: 2) } else { moodUntil = t + 2 }
        }
        if hopOffset == 0 && stage != .egg { hopVelocity = 1.2 }   // tiny bounce per key
        if keystrokes % 150 == 0 { view.say(["clack clack", "you type fast", "still here", "*watches*"].randomElement()!) }
    }

    func scheduleWater() {
        waterTimer?.invalidate()
        guard Prefs.waterOn else { return }
        waterTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(Prefs.waterMinutes * 60), repeats: true) { [weak self] _ in
            self?.nudge("water break 💧", sound: "Pop")
        }
    }

    func batteryTick() {
        guard let b = batteryStatus() else { return }
        if !b.onBattery { batteryWarnedAt = 101; return }
        for level in [20, 10, 5] where b.percent <= level && batteryWarnedAt > level {
            batteryWarnedAt = level
            nudge("battery \(b.percent)% · plug me in", sound: "Basso")
            break
        }
    }

    func tabsTick() {
        guard Prefs.tabsOn, Date().timeIntervalSince(lastTabNag) > 600 else { return }
        DispatchQueue.global().async { [weak self] in
            let n = openTabCount()
            DispatchQueue.main.async {
                guard let self, n > Prefs.tabLimit else { return }
                self.lastTabNag = Date()
                self.nudge("\(n) tabs?! close some", sound: "Funk")
            }
        }
    }

    func play(_ name: String) { if Prefs.soundOn { NSSound(named: NSSound.Name(name))?.play() } }

    func nudge(_ text: String, sound: String) {
        view.say(text, for: 5)
        hopVelocity = stage == .egg ? 4 : 7
        setMood(.celebrating, for: 2)
        play(sound)
    }

    // MARK: pomodoro
    @objc func startPomodoro() { beginPomodoro(minutes: 25, isBreak: false) }
    @objc func stopPomodoro() {
        pomodoroTimer?.invalidate(); pomodoroTimer = nil; pomodoroEnd = nil
        statusItem.button?.title = ""
        view.say("timer off")
    }
    func beginPomodoro(minutes: Int, isBreak: Bool) {
        pomodoroIsBreak = isBreak
        pomodoroEnd = Date().addingTimeInterval(TimeInterval(minutes * 60))
        pomodoroTimer?.invalidate()
        pomodoroTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.pomodoroTick() }
        view.say(isBreak ? "break · \(minutes) min" : "focus · \(minutes) min", for: 3)
        pomodoroTick()
    }
    func pomodoroTick() {
        guard let end = pomodoroEnd else { return }
        let left = Int(end.timeIntervalSinceNow.rounded(.up))
        if left <= 0 {
            play("Glass")
            if pomodoroIsBreak {
                stopPomodoro(); view.say("break over · back to it", for: 5)
            } else {
                setMood(.celebrating, for: 4); hopVelocity = 8
                beginPomodoro(minutes: 5, isBreak: true)
                view.say("done! 5 min break", for: 5)
            }
            return
        }
        statusItem.button?.title = String(format: " %d:%02d", left / 60, left % 60)
    }

    // MARK: agent events (macpet://done, waiting, working, error)
    func registerURLHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURL(_:with:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }
    @objc func handleURL(_ event: NSAppleEventDescriptor, with reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: s) else { return }
        let logURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("mac-pet/events.log")
        if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write("\(Date()) \(s)\n".data(using: .utf8)!); h.closeFile() }
        else { try? "\(Date()) \(s)\n".write(to: logURL, atomically: true, encoding: .utf8) }
        let msg = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "msg" })?.value
        switch url.host {
        case "done":
            setMood(.celebrating, for: 3); hopVelocity = 8
            play("Pop")
            view.say(msg ?? ["agent done!", "finished · come look", "woof · it's ready"].randomElement()!, for: 5)
        case "waiting":
            setMood(.waiting, for: 120)
            view.say(msg ?? "agent needs you 👀", for: 6)
        case "working":
            setMood(.working, for: 600)
            view.say(msg ?? "agent working…", for: 3)
        case "error":
            setMood(.idle, for: 3)
            play("Basso")
            view.say(msg ?? "agent hit an error", for: 5)
        default: break
        }
    }

    // MARK: Talk to Bee — dictate (Wispr Flow) or paste, then "Do it" or "Save as note"
    var talkPanel: NSPanel?
    var transcriptView: NSTextView!
    var answerView: NSTextView!
    var folderLabel: NSTextField!
    var notesFolder: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents/Bee notes") }

    @objc func openTalkPanel() {
        if talkPanel == nil { buildTalkPanel() }
        NSApp.activate(ignoringOtherApps: true)
        talkPanel?.makeKeyAndOrderFront(nil)
        talkPanel?.makeFirstResponder(transcriptView)   // dictation lands here
    }

    func buildTalkPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "Talk to \(pet.name)"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.center()
        let content = NSView(frame: panel.contentView!.bounds)
        content.autoresizingMask = [.width, .height]
        panel.contentView = content

        func label(_ text: String, y: CGFloat, size: CGFloat = 11, color: NSColor = .secondaryLabelColor) -> NSTextField {
            let l = NSTextField(labelWithString: text); l.font = .systemFont(ofSize: size); l.textColor = color
            l.frame = NSRect(x: 14, y: y, width: 300, height: 16); l.autoresizingMask = [.minYMargin]; return l
        }
        func textBox(y: CGFloat, h: CGFloat, editable: Bool) -> (NSScrollView, NSTextView) {
            let sv = NSScrollView(frame: NSRect(x: 14, y: y, width: 432, height: h))
            sv.hasVerticalScroller = true; sv.borderType = .bezelBorder
            let tv = NSTextView(frame: sv.contentView.bounds)
            tv.isEditable = editable; tv.isRichText = false; tv.font = .systemFont(ofSize: 13)
            tv.autoresizingMask = [.width]; tv.textContainerInset = NSSize(width: 6, height: 6)
            tv.isVerticallyResizable = true; tv.textContainer?.widthTracksTextView = true
            sv.documentView = tv
            return (sv, tv)
        }

        content.addSubview(label("Say it or paste it. Wispr Flow types straight into this box.", y: 396))
        let (tsv, tv) = textBox(y: 236, h: 156, editable: true)
        tsv.autoresizingMask = [.width, .minYMargin]
        content.addSubview(tsv); transcriptView = tv

        folderLabel = label("Folder: \(Prefs.lastFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "none chosen")", y: 212, color: .labelColor)
        folderLabel.frame.size.width = 320
        content.addSubview(folderLabel)
        let choose = NSButton(title: "Choose folder…", target: self, action: #selector(chooseFolder))
        choose.frame = NSRect(x: 336, y: 206, width: 110, height: 28); choose.autoresizingMask = [.minXMargin, .minYMargin]
        choose.bezelStyle = .rounded; choose.controlSize = .small
        content.addSubview(choose)

        let doIt = NSButton(title: "Do it", target: self, action: #selector(doItFromPanel))
        doIt.frame = NSRect(x: 14, y: 172, width: 90, height: 30); doIt.bezelStyle = .rounded; doIt.keyEquivalent = "\r"
        doIt.autoresizingMask = [.minYMargin]
        let note = NSButton(title: "Save as note", target: self, action: #selector(saveNoteFromPanel))
        note.frame = NSRect(x: 110, y: 172, width: 120, height: 30); note.bezelStyle = .rounded
        note.autoresizingMask = [.minYMargin]
        let clear = NSButton(title: "Clear", target: self, action: #selector(clearPanel))
        clear.frame = NSRect(x: 236, y: 172, width: 70, height: 30); clear.bezelStyle = .rounded
        clear.autoresizingMask = [.minYMargin]
        content.addSubview(doIt); content.addSubview(note); content.addSubview(clear)

        content.addSubview(label("\(pet.name) says", y: 150))
        let (asv, av) = textBox(y: 14, h: 132, editable: false)
        asv.autoresizingMask = [.width, .height]
        content.addSubview(asv); answerView = av
        talkPanel = panel
    }

    @objc func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Which folder should \(pet.name) work in?"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Use this folder"
        if let last = Prefs.lastFolder { panel.directoryURL = URL(fileURLWithPath: last) }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Prefs.lastFolder = folder.path
        folderLabel.stringValue = "Folder: \((folder.path as NSString).abbreviatingWithTildeInPath)"
    }
    @objc func clearPanel() { transcriptView.string = ""; answerView.string = "" }

    /// Pet commands Bee understands without Claude. Returns the reply, or nil if it is a work task.
    func petCommand(_ raw: String) -> String? {
        let t = raw.lowercased()
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        if has("walk", "stroll", "stretch your legs") { takeAWalk(); return "off for a walk" }
        if has("play dead") { doTrick(.playDead); return "x x" }
        if has("backflip", "jump") { doTrick(.jump); return "hup!" }
        if has("spin", "turn around") { doTrick(.spin); return "wheee" }
        if has("bow") { doTrick(.bow); return "play?" }
        if has("shake", "paw", "high five") { doTrick(.shake); return "high five" }
        if has("zoom") { doTrick(.zoomies); return "ZOOM" }
        if has("speak", "bark", "say something") { doTrick(.speak); return "WOOF WOOF" }
        if has("trick") { doTrick(Trick.allCases.randomElement()!); return "ta-da" }
        if has("sleep", "nap", "bed") { setMood(.sleeping, for: 60); view.say("z z z", for: 3); return "napping" }
        if has("sit", "stay", "wake up") { setMood(.idle, for: 10); poseOverride = nil; return "sitting" }
        if has("come here", "come to me", "over here") { bringToMouse(); return "here!" }
        if has("good dog", "good boy", "good girl", "love you") { tapped(); return "♥" }
        if has("pomodoro", "focus timer", "start timer") { startPomodoro(); return "focus · 25 min" }
        if has("stop timer", "stop pomodoro", "cancel timer") { stopPomodoro(); return "timer off" }
        if has("quiet", "shh", "be quiet") { Prefs.waterOn = false; scheduleWater(); return "ok, no reminders" }
        if has("remind me to drink", "water reminder") { Prefs.waterOn = true; scheduleWater(); return "water reminders on" }
        return nil
    }

    @objc func doItFromPanel() {
        let text = transcriptView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { answerView.string = "Say or paste something first."; return }
        if text.count < 60, let reply = petCommand(text) { answerView.string = reply; return }
        guard let f = Prefs.lastFolder else { answerView.string = "Choose a folder for me to work in first."; chooseFolder(); return }
        answerView.string = "on it…"
        let prompt = "You are \(pet.name), a desktop companion. The following is a dictated transcript; it may have speech-to-text errors. Work out what they want and do it in this folder. Reply briefly, plain words, no markdown headers.\n\nTranscript:\n\(text)"
        runAgent(prompt: prompt, in: URL(fileURLWithPath: f))
    }

    @objc func saveNoteFromPanel() {
        let text = transcriptView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { answerView.string = "Say or paste something first."; return }
        try? FileManager.default.createDirectory(at: notesFolder, withIntermediateDirectories: true)
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH.mm"
        let file = notesFolder.appendingPathComponent("\(df.string(from: Date())) note.md")
        try? "# Note · \(df.string(from: Date()))\n\n## Transcript\n\n\(text)\n".write(to: file, atomically: true, encoding: .utf8)
        lastAnswerURL = file
        answerView.string = "saved raw transcript · tidying it up…"
        let prompt = "The file '\(file.lastPathComponent)' in this folder holds a dictated transcript under '## Transcript'. Fix speech-to-text errors, then APPEND a '## Notes' section to the same file: clear bullet points, decisions, and a '## To do' list of any actions mentioned. Keep the speaker's words where they are clear. Do not delete the transcript. Reply with just the bullet points you wrote."
        runAgent(prompt: prompt, in: notesFolder)
    }

    // MARK: "Ask the dog…" runs a Claude Code prompt in a chosen folder
    @objc func askTheDog() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.message = "Which folder should \(pet.name) work in?"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Use this folder"
        if let last = Prefs.lastFolder { panel.directoryURL = URL(fileURLWithPath: last) }
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Prefs.lastFolder = folder.path

        let alert = NSAlert()
        alert.messageText = "Ask \(pet.name)"
        alert.informativeText = "Runs Claude Code in \(folder.lastPathComponent). The answer comes back as a speech bubble and is saved to ~/mac-pet/answers."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 72))
        field.placeholderString = "e.g. summarise what changed in this folder this week"
        field.cell?.wraps = true
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let prompt = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        runAgent(prompt: prompt, in: folder)
    }

    func runAgent(prompt: String, in folder: URL) {
        agentTask?.terminate()
        setMood(.working, for: 3600)
        view.say("on it…", for: 3)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "claude -p --permission-mode acceptEdits --output-format text \"$MACPET_PROMPT\""]
        var env = ProcessInfo.processInfo.environment
        env["MACPET_PROMPT"] = prompt
        p.environment = env
        p.currentDirectoryURL = folder
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        p.terminationHandler = { [weak self] proc in
            let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                guard let self else { return }
                self.agentTask = nil
                let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("mac-pet/answers")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                let file = dir.appendingPathComponent("\(stamp).md")
                let body = "# \(prompt)\n\nFolder: \(folder.path)\n\n\(text)\n\(errText.isEmpty ? "" : "\n---\nstderr:\n\(errText)")"
                try? body.write(to: file, atomically: true, encoding: .utf8)
                self.lastAnswerURL = file
                if self.talkPanel?.isVisible == true {
                    self.answerView.string = proc.terminationStatus == 0 ? text.trimmingCharacters(in: .whitespacesAndNewlines) : "That didn't work.\n\(errText)"
                }
                if proc.terminationStatus == 0 {
                    self.setMood(.celebrating, for: 3); self.hopVelocity = 8
                    self.play("Pop")
                    let first = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.view.say(String(first.prefix(110)) + (first.count > 110 ? "… (menu → Open last answer)" : ""), for: 12)
                } else {
                    self.setMood(.idle, for: 2)
                    self.play("Basso")
                    self.view.say("that didn't work · see last answer", for: 6)
                }
            }
        }
        do { try p.run(); agentTask = p } catch {
            agentTask = nil; setMood(.idle, for: 2)
            view.say("couldn't start claude", for: 5)
        }
    }
    @objc func openNotes() {
        try? FileManager.default.createDirectory(at: notesFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(notesFolder)
    }
    @objc func stopAgent() { agentTask?.terminate(); agentTask = nil; setMood(.idle, for: 2); view.say("stopped") }
    @objc func openLastAnswer() { if let u = lastAnswerURL { NSWorkspace.shared.open(u) } }

    // MARK: interaction
    @objc func tapped() {
        hopVelocity = stage == .egg ? 4 : 8
        squashX = 1.25; squashY = 0.8
        let lines: [String]
        switch stage {
        case .egg: lines = ["*wobble*", "…tap tap…", "soon"]
        case .puppy: lines = ["yip!", "♥", "play?", "*wags*"]
        case .adult: lines = ["woof", "♥", "good human", "*wags*"]
        }
        view.say(lines.randomElement()!)
        poseOverride = (.wave, t + 1.4)
        if mood == .sleeping || mood == .waiting { pickNextMood() }
    }

    func dragged(by d: CGPoint) {
        dragging = true
        var o = window.frame.origin
        o.x += d.x; o.y += d.y
        window.setFrameOrigin(o)
        // mochi: stretch along the pull, keep the volume
        let stretch = min(1.6, 1 + abs(d.y) * 0.03)
        let wide = min(1.4, 1 + abs(d.x) * 0.02)
        squashY = abs(d.y) > abs(d.x) ? stretch : 1 / wide
        squashX = abs(d.y) > abs(d.x) ? 1 / stretch : wide
        if abs(d.x) > 2 { face(right: d.x > 0) }
    }

    func setMood(_ m: Mood, for seconds: TimeInterval) { mood = m; moodUntil = t + seconds }

    /// Stands up, strolls a little way, comes back and sits down. Runs once an hour on its own.
    @objc func takeAWalk() { stroll(standUp: false) }
    func stroll(standUp: Bool) {
        guard stage == .adult, !dragging, trick == nil, mood != .working else { return }
        if standUp { play("Pop") }
        let o = window.frame.origin
        strollHome = o.x
        let dir: CGFloat = o.x > screen.visibleFrame.midX ? -1 : 1
        walkTarget = min(max(o.x + dir * CGFloat.random(in: 220...420), screen.visibleFrame.minX),
                         screen.visibleFrame.maxX - window.frame.width)
        setMood(.walking, for: 60)
        logEvent("walk from x=\(o.x) to \(walkTarget) · window \(window.frame) · sprite \(view.sprite.frame) in view \(view.bounds) · screen visible \(screen.visibleFrame)")
        view.say(standUp ? ["your turn: stand up and stretch", "walkies · you too, up you get", "hourly stretch · stand up"].randomElement()!
                         : ["stretching my legs", "brb", "*trots off*"].randomElement()!, for: standUp ? 8 : 2.5)
    }

    @objc func trickFromMenu(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let tr = Trick(rawValue: raw) { doTrick(tr) }
    }

    func doTrick(_ kind: Trick) {
        guard !dragging, trick == nil else { return }
        trick = (kind, t, window.frame.origin.x)
        switch kind {
        case .jump: hopVelocity = 9; view.say("hup!")
        case .spin: view.say("wheee")
        case .bow: view.say("play?", for: 2)
        case .shake: view.say("high five", for: 2)
        case .playDead: view.say("x  x", for: 3)
        case .zoomies: view.say("ZOOM", for: 2)
        case .speak:
            view.say("WOOF WOOF", for: 2)
            if Prefs.soundOn { speech.rate = 320; speech.volume = 0.8; speech.startSpeaking("woof. woof") }
        }
    }

    /// Returns (bob, rot, pose, dx) for the active trick, and clears it when done.
    func trickFrame() -> (bob: CGFloat, rot: CGFloat, pose: Pose?, x: CGFloat?)? {
        guard let tr = trick else { return nil }
        let p = CGFloat(min(1, (t - tr.start) / tr.kind.duration))
        if p >= 1 { trick = nil; return nil }
        let size = baseSpriteSize
        switch tr.kind {
        case .jump:
            return (0, 0, poseFrames[.jump] != nil ? .jump : .idle, nil)
        case .spin:
            return (0, poseFrames[.turn] != nil ? 0 : 720 * p, poseFrames[.turn] != nil ? .turn : .idle, nil)
        case .bow:
            return (0, 0, poseFrames[.bow] != nil ? .bow : .wave, nil)
        case .shake:
            return (0, 0, poseFrames[.shake] != nil ? .shake : .wave, nil)
        case .playDead:
            // tip over in the first 15%, lie flat, get up in the last 15%
            let k: CGFloat = p < 0.15 ? p / 0.15 : (p > 0.85 ? (1 - p) / 0.15 : 1)
            let eased = sin(k * .pi / 2)
            return (-(size.height - size.width) / 2 * eased, 90 * eased, .sleep, nil)
        case .zoomies:
            // dash right, dash back past start, return home
            let path: CGFloat
            if p < 0.33 { path = sin(p / 0.33 * .pi / 2) * 180 }
            else if p < 0.66 { path = 180 - sin((p - 0.33) / 0.33 * .pi / 2) * 360 }
            else { path = -180 + sin((p - 0.66) / 0.34 * .pi / 2) * 180 }
            let x = min(max(tr.originX + path, screen.visibleFrame.minX), screen.visibleFrame.maxX - window.frame.width)
            return (abs(sin(p * 40)) * 3, 0, poseFrames[.jump] != nil ? .jump : .idle, x)
        case .speak:
            return (abs(sin(p * 25)) * 3, sin(p * 50) * 3, .alert, nil)
        }
    }

    // MARK: animation loop
    func pickNextMood() {
        if stage == .egg {
            mood = Bool.random() ? .wobbling : .idle
            moodUntil = t + (mood == .wobbling ? 1.2 : Double.random(in: 3...7))
            return
        }
        let mouseX = NSEvent.mouseLocation.x
        let o = window.frame.origin
        let farFromCursor = abs(mouseX - petCenterX) > 220
        let r = Double.random(in: 0..<1)
        if Prefs.followOn && farFromCursor && r < 0.35 {
            mood = .walking
            walkTarget = min(max(mouseX - window.frame.width / 2 + CGFloat.random(in: -60...60), screen.visibleFrame.minX),
                             screen.visibleFrame.maxX - window.frame.width)
            moodUntil = t + 30
        } else if Prefs.wanderOn && r < 0.45 {
            // short stroll nearby, not a trek across the screen
            mood = .walking
            walkTarget = min(max(o.x + CGFloat.random(in: -200...200), screen.visibleFrame.minX),
                             screen.visibleFrame.maxX - window.frame.width)
            moodUntil = t + 30
        } else if r < 0.6 {
            mood = .sleeping
            moodUntil = t + Double.random(in: 15...40)
            view.say("z z z", for: 3)
        } else {
            mood = .idle
            moodUntil = t + Double.random(in: 6...15)
        }
    }

    func tick() {
        t += 1.0 / 30.0
        var o = window.frame.origin

        // gravity for hops and drops
        if !dragging && (hopVelocity != 0 || falling || o.y > floorY) {
            if falling || o.y > floorY {
                hopVelocity -= 0.6
                o.y += hopVelocity
                if o.y <= floorY { o.y = floorY; falling = false; hopVelocity = 0; squashX = 1.35; squashY = 0.7 }
            } else {
                hopOffset += hopVelocity
                hopVelocity -= 0.6
                if hopOffset <= 0 { hopOffset = 0; hopVelocity = 0; if squashY == 1 { squashX = 1.12; squashY = 0.9 } }
            }
        }
        // mochi recovers
        squashX += (1 - squashX) * 0.18
        squashY += (1 - squashY) * 0.18

        if t > moodUntil && !dragging { pickNextMood() }

        var bob: CGFloat = 0
        var rot: CGFloat = 0
        switch mood {
        case .idle:
            bob = sin(t * 2.2) * 1.5
            if Prefs.followOn && stage != .egg { face(right: NSEvent.mouseLocation.x > petCenterX) }
        case .walking:
            let speed: CGFloat = stage == .adult ? 1.6 : 2.0
            let dx = walkTarget - o.x
            if abs(dx) < speed {
                if let home = strollHome, abs(home - o.x) > speed { walkTarget = home; strollHome = nil; view.say("ok, back", for: 1.5) }
                else { strollHome = nil; setMood(.idle, for: Double.random(in: 2...5)) }
            }
            else {
                o.x += dx > 0 ? speed : -speed
                face(right: dx > 0)
                bob = 0   // the 8-frame stride carries the motion
            }
        case .sleeping:
            bob = sin(t * 1.2) * 1
            rot = stage == .adult ? 0 : 4
        case .wobbling:
            rot = sin(t * 18) * 6
        case .typing:
            bob = 0   // sits still and watches you type
            if stage == .egg { rot = sin(t * 18) * 3 }
            if t > typingUntil { pickNextMood() }
        case .working:
            bob = abs(sin(t * 5)) * 3
            rot = sin(t * 5) * 2
            if t - lastNudge > 20 { lastNudge = t; view.say(["working…", "thinking…", "*sniffs code*"].randomElement()!, for: 2) }
        case .waiting:
            bob = sin(t * 2.2) * 1.5
            if Int(t * 30) % 90 == 0 && hopOffset == 0 { hopVelocity = 5 }   // nag hop every 3 s
        case .celebrating:
            bob = abs(sin(t * 10)) * 5
            rot = sin(t * 14) * 5
        }

        if let tf = trickFrame() {
            bob = tf.bob; rot = tf.rot
            if let pz = tf.pose { poseOverride = (pz, t + 0.1) }
            if let x = tf.x { face(right: x > o.x); o.x = x }
            if trick?.kind == .zoomies { moodUntil = t + 1 }   // don't wander mid-trick
        }

        // apply mochi squash around the bottom-centre of the sprite
        let img = currentImage()
        if view.sprite.image !== img { view.sprite.image = img }
        let base = baseSpriteSize
        let w = base.width * squashX, h = base.height * squashY
        view.sprite.frame = NSRect(x: (view.bounds.width - w) / 2, y: floorPad + bob + hopOffset, width: w, height: h)
        if !view.bubbleBox.isHidden { view.placeBubble() }
        view.sprite.frameCenterRotation = rot
        // keep the whole window on one display so it is never cut by a neighbouring screen's edge
        if !dragging {
            let vf = screen.visibleFrame
            o.x = min(max(o.x, vf.minX), vf.maxX - window.frame.width)
            if !falling && hopVelocity == 0 && abs(o.y - floorY) > 0.5 { o.y = floorY }
        }
        if o.x != window.frame.origin.x || o.y != window.frame.origin.y { window.setFrameOrigin(o) }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: PetController?
    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = PetController()
        // --grow (test): skip to the next stage on launch, same as the menu item.
        if CommandLine.arguments.contains("--grow") { controller?.growNow() }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // menu bar only, no Dock icon
let delegate = AppDelegate()
app.delegate = delegate
app.run()
