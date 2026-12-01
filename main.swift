import AppKit
import SwiftUI
import Combine
import Carbon
import CryptoKit
import ServiceManagement

// MARK: - Settings

enum K {
    static let kb = "blockKeyboard", mouse = "blockMouse", gest = "blockGestures"
    static let sleep = "unlockOnSleep", timeout = "timeoutMin", method = "masterMethod"
    static let passHash = "passHash", passLen = "passLen", legacyPass = "passphrase"
}
let minPass = 5
let forcedTimeout = 60

// MARK: - Pure logic (covered by --selftest)

func isMasterCombo(keyCode: Int64, flags: CGEventFlags) -> Bool {
    keyCode == 37 && flags.contains([.maskCommand, .maskAlternate, .maskControl]) // ⌃⌥⌘ + key at the L position
}

/// Case-insensitive, so Caps Lock can't lock you out.
func hashPass(_ s: String) -> String {
    SHA256.hash(data: Data(s.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
}

/// Rolling buffer of the last `len` typed chars; hit when its hash equals the stored one.
func feed(_ buf: String, _ typed: String, len: Int, hash: String) -> (String, Bool) {
    guard len > 0 else { return ("", false) }
    let b = String((buf + typed).suffix(len))
    return (b, b.count == len && hashPass(b) == hash)
}

/// Never allow a lock without an automatic way out.
func effectiveTimeout(_ minutes: Int, unlockOnSleep: Bool) -> Int {
    minutes == 0 && !unlockOnSleep ? forcedTimeout : minutes
}

func bits(_ raw: [UInt32]) -> CGEventMask { raw.reduce(0) { $0 | (1 << UInt64($1)) } }

func eventMask(keyboard: Bool, mouse: Bool, gestures: Bool) -> CGEventMask {
    var m = bits([10, 11, 12])                              // keys: always tapped so the master key is heard
    if keyboard { m |= bits([14]) }                         // NX_SYSDEFINED: media keys, brightness, dictation
    if mouse { m |= bits([1, 2, 3, 4, 5, 6, 7, 23, 24, 25, 26, 27]) } // buttons, move, drag, tablet
    if mouse || gestures { m |= bits([22]) }                // scroll (wheel and two-finger)
    if gestures { m |= bits([18, 19, 20, 29, 30, 31, 32, 34]) } // rotate, gesture, magnify, swipe, smart zoom, pressure
    return m
}

func selfTest() {
    precondition(isMasterCombo(keyCode: 37, flags: [.maskCommand, .maskAlternate, .maskControl]))
    precondition(isMasterCombo(keyCode: 37, flags: [.maskCommand, .maskAlternate, .maskControl, .maskShift]))
    precondition(!isMasterCombo(keyCode: 37, flags: [.maskCommand, .maskAlternate]))
    precondition(!isMasterCombo(keyCode: 38, flags: [.maskCommand, .maskAlternate, .maskControl]))
    func typeAll(_ s: String, _ pass: String) -> Bool {
        var buf = "", hit = false
        for c in s where !hit { (buf, hit) = feed(buf, String(c), len: pass.count, hash: hashPass(pass)) }
        return hit
    }
    precondition(typeAll("xxgeHEIM", "Geheim"))   // case-insensitive
    precondition(!typeAll("geheix", "geheim"))
    precondition(typeAll("aGRÜSSE", "grüsse"))     // umlauts
    precondition(!feed("", "a", len: 0, hash: "").1)
    precondition(effectiveTimeout(0, unlockOnSleep: false) == forcedTimeout)
    precondition(effectiveTimeout(0, unlockOnSleep: true) == 0)
    precondition(effectiveTimeout(5, unlockOnSleep: false) == 5)
    let mouseOnly = eventMask(keyboard: false, mouse: true, gestures: false)
    precondition(mouseOnly & bits([1, 22, 10]) == bits([1, 22, 10]) && mouseOnly & bits([14, 29]) == 0)
    precondition(eventMask(keyboard: true, mouse: false, gestures: false) & bits([14, 22, 1]) == bits([14]))
    precondition(eventMask(keyboard: false, mouse: false, gestures: true) & bits([22, 29, 1]) == bits([22, 29]))
    print("selftest ok")
}

// MARK: - Locker
// Safety by design: the block is a CGEventTap owned by this process. Crash/quit/reboot kills the
// tap and input is back instantly; lock state is never persisted. ⌃⌥⌘L always unlocks.

func haptic(_ p: NSHapticFeedbackManager.FeedbackPattern) {
    NSHapticFeedbackManager.defaultPerformer.perform(p, performanceTime: .now)
}

private func tapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<Locker>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}

enum LockError: String {
    case noAccess = "Bedienungshilfen-Zugriff fehlt – unten auf ⚠︎ klicken"
    case nothing = "Nichts zum Sperren ausgewählt"
    case secureInput = "Ein Passwortfeld ist aktiv (geschützte Eingabe) – erst schließen"
    case tap = "Sperre startet nicht – Zugriff neu erlauben: tccutil reset Accessibility local.notchlock"
}

struct LockPlan {
    var keyboard, mouse, gestures: Bool
    var minutes: Int
    static func fromSettings() -> LockPlan {
        let d = UserDefaults.standard
        return LockPlan(keyboard: d.bool(forKey: K.kb), mouse: d.bool(forKey: K.mouse), gestures: d.bool(forKey: K.gest),
                        minutes: effectiveTimeout(d.integer(forKey: K.timeout), unlockOnSleep: d.bool(forKey: K.sleep)))
    }
    static let cleaning = LockPlan(keyboard: true, mouse: true, gestures: true, minutes: 1)
}

final class Locker: ObservableObject {
    @Published var locked = false // settable: tools/render.swift fakes states for README images
    @Published var countdown: Int?
    @Published var until: Date?
    @Published private(set) var error: LockError?
    @Published var trusted = AXIsProcessTrusted()
    private(set) var lastUnlock = Date.distantPast
    private var plan: LockPlan?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var ticker: Timer?
    private var blockKeyboard = true, passLen = 0, hash = "", typed = ""

    init() {
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.escapeHatch() }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.escapeHatch()
        }
    }

    private func escapeHatch() {
        guard UserDefaults.standard.bool(forKey: K.sleep) else { return }
        cancel()
        unlock()
    }

    func refreshTrust() {
        let t = AXIsProcessTrusted()
        if t != trusted { trusted = t }
    }

    /// Validates, then counts down 3-2-1 so hands can leave keyboard and trackpad.
    func arm(_ p: LockPlan) {
        guard !locked, countdown == nil else { return }
        trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary)
        guard trusted else { return fail(.noAccess) }
        guard p.keyboard || p.mouse || p.gestures else { return fail(.nothing) }
        error = nil
        plan = p
        countdown = 3
        startTicker()
    }

    func cancel() { countdown = nil; plan = nil }

    private func engage() {
        countdown = nil
        guard let p = plan else { return }
        plan = nil
        // Secure Input hides keys from every tap, so the master key would not be heard.
        guard !IsSecureEventInputEnabled() else { return fail(.secureInput) }
        let d = UserDefaults.standard
        hash = d.string(forKey: K.passHash) ?? ""
        passLen = d.string(forKey: K.method) == "pass" && !hash.isEmpty ? d.integer(forKey: K.passLen) : 0
        blockKeyboard = p.keyboard || passLen > 0 // a typed passphrase must never leak into the focused app
        typed = ""
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: eventMask(keyboard: blockKeyboard, mouse: p.mouse, gestures: p.gestures),
                                        callback: tapCallback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return fail(.tap) }
        tap = t
        source = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        until = p.minutes > 0 ? Date().addingTimeInterval(TimeInterval(p.minutes * 60)) : nil
        locked = true
        haptic(.levelChange)
    }

    func unlock() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
        typed = ""; hash = ""
        until = nil
        guard locked else { return }
        locked = false
        lastUnlock = Date()
        haptic(.levelChange)
    }

    private func startTicker() {
        guard ticker == nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func tick() {
        if let c = countdown { if c > 1 { countdown = c - 1 } else { engage() } }
        // Wall-clock deadline: also fires right after waking, unlike a Timer that pauses during sleep.
        if locked, let until, Date() >= until { unlock() }
        if !locked && countdown == nil { ticker?.invalidate(); ticker = nil }
    }

    private func fail(_ e: LockError) {
        error = e
        haptic(.generic)
        NSSound.beep()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in if self?.error == e { self?.error = nil } }
    }

    fileprivate func handle(_ type: CGEventType, _ e: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(e)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) } // deliberate: keep the lock alive
            return pass
        }
        if type == .keyDown {
            var hit = isMasterCombo(keyCode: e.getIntegerValueField(.keyboardEventKeycode), flags: e.flags) // always works
            if !hit && passLen > 0 {
                var len = 0, chars = [UniChar](repeating: 0, count: 8)
                e.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &len, unicodeString: &chars)
                (typed, hit) = feed(typed, String(utf16CodeUnits: chars, count: len), len: passLen, hash: hash)
            }
            if hit { DispatchQueue.main.async { self.unlock() }; return nil } // don't tear down the tap inside its own callback
        }
        let isKey = [10, 11, 12, 14].contains(type.rawValue)
        return isKey && !blockKeyboard ? pass : nil
    }
}

// MARK: - Notch UI

let accent = Color.orange // the only color: means "locked"
let secondary = Color.white.opacity(0.55)
let panelW: CGFloat = 360
let reduceMotion = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
var springy: Animation { reduceMotion() ? .easeInOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.8) }
var openAnim: Animation { reduceMotion() ? .easeInOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.78) }
var closeAnim: Animation { reduceMotion() ? .easeInOut(duration: 0.15) : .spring(response: 0.28, dampingFraction: 1) }

final class UIModel: ObservableObject { // @State/@Observable need Xcode's macro plugin
    @Published var expanded = false
    @Published var blink = false
    @Published var look: CGFloat = 0
    @Published var draft = ""
    @Published var notchW: CGFloat = 180
    @Published var barH: CGFloat = 32
    @Published var hasNotch = true
}

/// Black notch silhouette: concave "ears" at the top blend into the menu bar, rounded bottom.
struct NotchShape: Shape {
    var top: CGFloat, bottom: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height, b = min(bottom, h / 2)
        p.move(to: .zero)
        p.addQuadCurve(to: CGPoint(x: top, y: top), control: CGPoint(x: top, y: 0))
        p.addLine(to: CGPoint(x: top, y: h - b))
        p.addQuadCurve(to: CGPoint(x: top + b, y: h), control: CGPoint(x: top, y: h))
        p.addLine(to: CGPoint(x: w - top - b, y: h))
        p.addQuadCurve(to: CGPoint(x: w - top, y: h - b), control: CGPoint(x: w - top, y: h))
        p.addLine(to: CGPoint(x: w - top, y: top))
        p.addQuadCurve(to: CGPoint(x: w, y: 0), control: CGPoint(x: w - top, y: 0))
        p.closeSubpath()
        return p
    }
}

struct NotchView: View {
    @ObservedObject var locker: Locker
    @ObservedObject var ui: UIModel
    let onSize: (CGSize) -> Void
    @AppStorage(K.kb) private var kb = true
    @AppStorage(K.mouse) private var mouse = true
    @AppStorage(K.gest) private var gest = true
    @AppStorage(K.sleep) private var sleep = true
    @AppStorage(K.timeout) private var timeout = 30
    @AppStorage(K.method) private var method = "combo"
    @AppStorage(K.passHash) private var passHash = ""
    @AppStorage(K.passLen) private var passLen = 0

    private var open: Bool { ui.expanded }
    private var ear: CGFloat { open ? 12 : 6 }
    private var busy: Bool { locker.locked || locker.countdown != nil }
    private var usesPass: Bool { method == "pass" && !passHash.isEmpty }
    private var shape: NotchShape { NotchShape(top: ear, bottom: open ? 26 : 10) }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !open && locker.locked {
                Text(usesPass ? "Passwort tippen · ⌃⌥⌘L" : "⌃⌥⌘L zum Entsperren")
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(secondary)
                    .padding(.bottom, 7)
                    .transition(.opacity)
            }
            if open {
                // Fixed width: the growing shape reveals it instead of re-laying it out every frame.
                settings
                    .frame(width: panelW - 28)
                    .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 14)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -6)).animation(springy.delay(0.07)),
                                            removal: .opacity.animation(.easeOut(duration: 0.1))))
            }
        }
        .frame(width: open ? panelW : ui.notchW + (busy ? 140 : 80), alignment: .top)
        .padding(.horizontal, ear)
        .background(shape.fill(.black))
        .clipShape(shape)
        .shadow(color: .black.opacity(open ? 0.35 : 0), radius: 16, y: 6)
        .background(GeometryReader { g in
            Color.clear.onAppear { onSize(g.size) }.onChange(of: g.size) { _, s in onSize(s) }
        })
        .opacity(ui.hasNotch || open || busy ? 1 : 0) // no fake black blob on notch-less screens
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(springy, value: busy)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: locker.locked ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(busy ? accent : .white)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: locker.locked)
                .accessibilityLabel(locker.locked ? "Gesperrt" : "Entsperrt")
            if !open, locker.locked, let until = locker.until {
                Text(until, style: .timer).font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(accent)
            }
            Spacer()
            if let c = locker.countdown {
                Text("\(c)").font(.system(size: 13, weight: .bold)).monospacedDigit().foregroundStyle(accent)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(springy, value: c)
            } else {
                Text(locker.locked || ui.blink ? "–ᴗ–" : "•ᴗ•")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .foregroundStyle(locker.locked ? accent : .white)
                    .offset(x: locker.locked ? 0 : ui.look)
                    .animation(.easeOut(duration: 0.2), value: ui.look)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, open ? 10 : 12)
        .frame(height: ui.barH)
    }

    // MARK: rows

    private func row<T: View>(_ icon: String, _ title: String, @ViewBuilder _ trailing: () -> T) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(secondary).frame(width: 20)
            Text(title).font(.system(size: 13))
            Spacer(minLength: 8)
            trailing()
        }
        .frame(height: 32)
        .contentShape(Rectangle())
    }

    private func toggleRow(_ icon: String, _ title: String, _ on: Binding<Bool>) -> some View {
        row(icon, title) { Toggle(title, isOn: on).labelsHidden().toggleStyle(.switch).controlSize(.mini) }
    }

    /// Tap cycles through values – menus would pop a window and collapse the notch.
    private func cycleRow(_ icon: String, _ title: String, _ value: String, _ next: @escaping () -> Void) -> some View {
        Button { haptic(.generic); withAnimation(.snappy(duration: 0.2)) { next() } } label: {
            row(icon, title) {
                Text(value).font(.system(size: 13)).foregroundStyle(secondary).contentTransition(.numericText())
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.35))
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(value)
    }

    private func group<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(spacing: 0) { c() }
            .padding(.horizontal, 12)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var divider: some View { Rectangle().fill(.white.opacity(0.08)).frame(height: 0.5).padding(.leading, 30) }

    private func note(_ s: String, _ color: Color = secondary) -> some View {
        Text(s).font(.system(size: 10)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Ends SecureField editing so Secure Input is off before the tap starts.
    private func resignFields() { NSApp.windows.forEach { $0.makeFirstResponder(nil) } }

    private var login: Binding<Bool> {
        Binding(get: { SMAppService.mainApp.status == .enabled }, set: { on in
            do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch { NSSound.beep() }
            ui.objectWillChange.send()
        })
    }

    private func savePass() {
        guard ui.draft.count >= minPass else { return }
        passHash = hashPass(ui.draft)
        passLen = ui.draft.count
        ui.draft = ""
        resignFields()
    }

    // MARK: sections

    private var actions: some View {
        let nothing = !busy && !(kb || mouse || gest)
        return HStack(spacing: 8) {
            Button {
                resignFields()
                if locker.locked { locker.unlock() } else if locker.countdown != nil { locker.cancel() } else { locker.arm(.fromSettings()) }
            } label: {
                Text(locker.locked ? "Entsperren" : locker.countdown.map { "Abbrechen · \($0)" } ?? "Sperren")
                    .font(.system(size: 13, weight: .semibold))
                    .contentTransition(.numericText(countsDown: true))
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(.white, in: Capsule())
                    .foregroundStyle(.black)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(nothing)
            .opacity(nothing ? 0.35 : 1)
            if !busy {
                Button { resignFields(); locker.arm(.cleaning) } label: {
                    Image(systemName: "sparkles").font(.system(size: 13, weight: .semibold))
                        .frame(width: 34, height: 34).background(.white.opacity(0.12), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Putz-Modus: alles für 1 Minute sperren")
                .accessibilityLabel("Putz-Modus: alles für 1 Minute sperren")
            }
        }
    }

    private var settings: some View {
        VStack(spacing: 10) {
            actions
            if let e = locker.error {
                note(e.rawValue, accent)
            } else if locker.locked, let until = locker.until {
                Text("Entsperrt automatisch in \(Text(until, style: .timer))").font(.system(size: 10)).foregroundStyle(secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: 10) {
                group {
                    toggleRow("keyboard", "Tastatur", $kb); divider
                    toggleRow("computermouse", "Maus & Scrollen", $mouse); divider
                    toggleRow("hand.draw", "Gesten", $gest)
                }
                group {
                    cycleRow("timer", "Notfall-Timeout", timeout == 0 ? "Aus" : "\(timeout) min") {
                        let all = [0, 5, 15, 30, 60]
                        timeout = all[((all.firstIndex(of: timeout) ?? 0) + 1) % all.count]
                    }
                    divider
                    cycleRow("key", "Master-Key", method == "pass" ? "Passwort" : "⌃⌥⌘L") { method = method == "pass" ? "combo" : "pass" }
                    if method == "pass" {
                        divider
                        if passHash.isEmpty {
                            HStack(spacing: 8) {
                                SecureField("Passwort, mind. \(minPass) Zeichen", text: $ui.draft)
                                    .textFieldStyle(.plain).font(.system(size: 13)).onSubmit(savePass)
                                Button("Sichern", action: savePass).buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(ui.draft.count >= minPass ? .white : .white.opacity(0.3))
                                    .disabled(ui.draft.count < minPass)
                            }
                            .padding(.leading, 30).frame(height: 32)
                        } else {
                            row("checkmark", "Passwort gesetzt") {
                                Button("Ändern") { passHash = ""; passLen = 0 }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(secondary)
                            }
                        }
                    }
                }
                if timeout == 0 && !sleep { note("Ohne Timeout und Ruhezustand-Entsperren gilt trotzdem \(forcedTimeout) min.") }
                if method == "pass" { note("Blind tippen, Groß/klein egal. ⌃⌥⌘L geht immer. Kein echtes Passwort verwenden.") }
            }
            .disabled(busy)
            .opacity(busy ? 0.4 : 1)

            group {
                toggleRow("moon", "Ruhezustand entsperrt", $sleep); divider
                toggleRow("power", "Bei Anmeldung starten", login)
            }

            HStack(spacing: 12) {
                note("Kindersicherung, kein Diebstahlschutz")
                if !locker.trusted {
                    Button {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    } label: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(accent) }
                        .help("Bedienungshilfen-Zugriff erlauben")
                        .accessibilityLabel("Bedienungshilfen-Zugriff erlauben")
                }
                Button("Beenden") { NSApp.terminate(nil) }.font(.system(size: 10)).foregroundStyle(secondary)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 4)
        }
    }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true } // so the password field accepts typing
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let locker = Locker()
    let ui = UIModel()
    var panel: NotchPanel!
    var screen: NSScreen?
    var shapeSize = CGSize.zero
    var pending: DispatchWorkItem? // delayed expand / collapse
    var statusItem: NSStatusItem?
    var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ n: Notification) {
        let d = UserDefaults.standard
        d.register(defaults: [K.kb: true, K.mouse: true, K.gest: true, K.sleep: true, K.timeout: 30,
                              K.method: "combo", K.passHash: "", K.passLen: 0])
        if let old = d.string(forKey: K.legacyPass) { // v0.1 stored the passphrase in plaintext
            if old.count >= minPass { d.set(hashPass(old), forKey: K.passHash); d.set(old.count, forKey: K.passLen) }
            d.removeObject(forKey: K.legacyPass)
        }

        panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true // only the text field takes keyboard focus, chips don't
        panel.level = .statusBar + 1
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.contentView = NSHostingView(rootView: NotchView(locker: locker, ui: ui) { [weak self] s in self?.shapeSize = s })
        layout()

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.layout()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.collapse()
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in self?.mouseMoved() }
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] e in self?.mouseMoved(); return e }
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in self?.collapse() } // click outside
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.hotkey(e) }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 { self?.collapse(); return nil } // Esc
            return self?.hotkey(e) == true ? nil : e
        }
        locker.$locked.sink { [weak self] locked in if locked { self?.collapse() } }.store(in: &bag)
        blinkLoop()
    }

    func layout() {
        guard let s = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        screen = s
        ui.hasNotch = s.safeAreaInsets.top > 0
        if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea { ui.notchW = s.frame.width - l.width - r.width } else { ui.notchW = 180 }
        ui.barH = ui.hasNotch ? s.safeAreaInsets.top : NSStatusBar.system.thickness
        // Fixed-size window; only the SwiftUI shape animates (no window resizing → no jank).
        let size = NSSize(width: 480, height: 540)
        panel.setFrame(NSRect(x: s.frame.midX - size.width / 2, y: s.frame.maxY - size.height, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        if ui.hasNotch {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
        } else if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "NotchLock")
            let menu = NSMenu()
            menu.addItem(withTitle: "Sperren (⌃⌥⌘L)", action: #selector(lockFromMenu), keyEquivalent: "").target = self
            menu.addItem(withTitle: "Einstellungen: Maus oben in die Bildschirmmitte", action: nil, keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            statusItem = item
        }
    }

    @objc func lockFromMenu() { locker.arm(.fromSettings()) }

    /// ⌃⌥⌘L while unlocked: start (or cancel) the lock countdown.
    @discardableResult func hotkey(_ e: NSEvent) -> Bool {
        guard !e.isARepeat, let cg = e.cgEvent, isMasterCombo(keyCode: Int64(e.keyCode), flags: cg.flags),
              !locker.locked, Date().timeIntervalSince(locker.lastUnlock) > 1 else { return false } // ignore the unlock press itself
        if locker.countdown != nil { locker.cancel() } else { locker.arm(.fromSettings()) }
        return true
    }

    /// Expanded: use the known target width, so the zone doesn't lag behind the opening animation.
    private func hitRect(open: Bool) -> NSRect {
        guard let f = screen?.frame else { return .zero }
        let w = open ? panelW + 24 + 8 : shapeSize.width + 12
        let h = (open ? max(shapeSize.height, 200) : shapeSize.height) + 4
        return NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h)
    }

    private func mouseMoved() {
        guard let f = screen?.frame else { return }
        let p = NSEvent.mouseLocation, open = ui.expanded
        let inside = hitRect(open: open).contains(p)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside } // transparent parts stay click-through
        let look = (max(-1, min(1, (p.x - f.midX) / 300)) * 2).rounded() // eyes follow the cursor a little
        if look != ui.look { ui.look = look }

        if inside == open { pending?.cancel(); pending = nil; return }
        if inside { setExpanded(true); return } // open instantly
        if panel.isKeyWindow || pending != nil { return } // typing in the password field: stay open until Esc / click outside
        // Close with grace period, and only if the cursor is still out when it fires (no events while it rests).
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pending = nil
            if !hitRect(open: true).contains(NSEvent.mouseLocation) && !panel.isKeyWindow { setExpanded(false) }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func setExpanded(_ on: Bool) {
        pending?.cancel(); pending = nil
        withAnimation(on ? openAnim : closeAnim) { ui.expanded = on }
        if on { locker.refreshTrust(); panel.ignoresMouseEvents = false }
        else if panel.isKeyWindow { NSWorkspace.shared.frontmostApplication?.activate() } // give focus back
    }

    func collapse() {
        pending?.cancel(); pending = nil
        guard ui.expanded else { return }
        setExpanded(false)
        panel.ignoresMouseEvents = true
    }

    private func blinkLoop() {
        DispatchQueue.main.asyncAfter(deadline: .now() + .random(in: 3...6)) { [weak self] in
            guard let self else { return }
            ui.blink = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { self.ui.blink = false; self.blinkLoop() }
        }
    }
}

if CommandLine.arguments.contains("--selftest") { selfTest(); exit(0) }
#if RENDER // only in `swiftc -D RENDER main.swift tools/render.swift`, never in the app
if CommandLine.arguments.contains("--render") { renderAssets(); exit(0) }
#endif
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
