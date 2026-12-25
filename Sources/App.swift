import AppKit
import ServiceManagement
import SwiftUI

/// Esegue un blocco sul thread principale (il prima possibile).
func onMain(_ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
}

func onMain(after seconds: Double, _ work: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        MainActor.assumeIsolated { work() }
    }
}

@main
enum Main {
    @MainActor static var delegate: AppDelegate?

    @MainActor static func main() {
        let app = NSApplication.shared
        let d = AppDelegate()
        delegate = d
        app.delegate = d
        app.setActivationPolicy(.accessory)   // niente icona nel Dock
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = NotchModel()
    private let levels = LevelStore()
    private lazy var audio = SpotifyAudioTap(store: levels)
    private lazy var spotify = SpotifyMonitor(model: model)
    private let power = PowerMonitor()
    private let effects = EffectOverlay()
    private let calendar = CalendarMonitor()
    private lazy var lyrics = LyricsController(model: model) { [weak self] in self?.spotify.refresh() }
    private lazy var clipboard = ClipboardMonitor(model: model)
    private lazy var downloads = DownloadMonitor(model: model)
    private lazy var library = SpotifyLibrary(model: model)
    private let sensors = SensorMonitor()
    private let lockNotch = LockScreenNotch()
    private let preferencesWindow = PreferencesWindow()
    private var lastBattery: PowerState?
    private var notch: NotchWindowController?
    private var statusItem: NSStatusItem?

    private var screenLocked = false
    private var lastIntro = Date.distantPast
    private var powerToken = 0
    private var wakeCheck: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.geometry = NotchGeometry.current()
        notch = NotchWindowController(model: model, levels: levels)
        buildMenu()

        model.onCommand = { [weak self] command in self?.spotify.send(command) }
        model.onHoverStart = { [weak self] in self?.spotify.refresh() }
        model.onPlayingChange = { [weak self] playing in self?.audio.setActive(playing) }

        model.onSeek = { [weak self] seconds in self?.spotify.seek(to: seconds) }
        model.onCountdownEnd = { [weak self] in self?.countdownEnded() }
        lyrics.start()
        model.onLike = { [weak self] in self?.library.toggle() }
        model.onTrackChange = { [weak self] in if isOn(.like) { self?.library.trackChanged() } }
        model.onCopyAgain = { [weak self] clip in self?.clipboard.copyAgain(clip) }
        model.onAskClipboard = { [weak self] in self?.clipboard.askAccess() }
        library.onMessage = { [weak self] notice in self?.present(notice) }
        clipboard.start()
        downloads.onFinish = { [weak self] notice in self?.present(notice) }
        downloads.start()
        sensors.onChange = { [weak self] state in
            self?.model.sensors = isOn(.sensors) ? state : SensorState()
        }
        if isOn(.sensors) { sensors.start() }

        power.onChange = { [weak self] state, plugChanged in
            guard let self else { return }
            let before = self.lastBattery
            self.lastBattery = state
            self.model.batteryPercent = state.percent
            self.model.isPlugged = state.plugged
            if plugChanged {
                if state.plugged { self.plugged() } else { self.unplugged() }
            } else if let before {
                self.checkBattery(before: before, now: state)
            }
        }
        power.start()
        spotify.start()
        calendar.onAlert = { [weak self] notice in
            if isOn(.calendar) { self?.present(notice) }
        }
        if isOn(.calendar) { calendar.start() }
        Preferences.shared.onChange = { [weak self] feature in self?.preferenceChanged(feature) }
        observeSystem()
        onMain(after: 0.4) { [weak self] in self?.intro() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        audio.shutdown()
    }

    // MARK: Sequenze

    /// Il buio dello schermo viene aspirato nel notch.
    private func intro() {
        guard isOn(.darkness), Date().timeIntervalSince(lastIntro) > 3 else { return }
        lastIntro = Date()
        effects.play(.suck, geometry: model.geometry) { [weak self] in
            self?.model.swallow()
        }
    }

    /// Sopra il blocco si può disegnare solo se macOS lo permette e se l'opzione è accesa.
    private var drawsOnLock: Bool { LockScreenSpace.shared.isAvailable && isOn(.chargeOnLock) }

    /// Onda dall'angolo del MagSafe al notch, poi il notch si apre ai lati.
    private func plugged() {
        powerToken += 1
        let token = powerToken
        guard !waitForWake(token, then: { [weak self] in self?.plugged() }) else { return }
        let locked = screenLocked
        guard !locked || drawsOnLock else { return }
        model.banner = nil
        let open: @MainActor () -> Void = { [weak self] in
            guard let self, self.powerToken == token else { return }
            self.showBanner(.plugged, seconds: 3.4, token: token, locked: locked)
        }
        guard isOn(.chargeWave) else { open(); return }
        effects.play(.plug, geometry: model.geometry, color: Self.chargeColor(model.batteryPercent),
                     onLockScreen: locked, onHit: open)
    }

    /// Al contrario: il notch si apre, si richiude e l'onda torna all'angolo.
    private func unplugged() {
        powerToken += 1
        let token = powerToken
        guard !waitForWake(token, then: { [weak self] in self?.unplugged() }) else { return }
        let locked = screenLocked
        guard !locked || drawsOnLock else { return }
        showBanner(.unplugged, seconds: 1.9, token: token, locked: locked)
        guard isOn(.chargeWave) else { return }
        onMain(after: isOn(.chargeBanner) ? 2.06 : 0) { [weak self] in
            guard let self, self.powerToken == token else { return }
            // Nel frattempo potresti aver bloccato o sbloccato il Mac.
            guard !self.screenLocked || self.drawsOnLock else { return }
            self.effects.play(.unplug, geometry: self.model.geometry,
                              color: Self.chargeColor(self.model.batteryPercent),
                              onLockScreen: self.screenLocked) {}
        }
    }

    private func showBanner(_ banner: NotchModel.Banner, seconds: Double, token: Int, locked: Bool) {
        guard isOn(.chargeBanner) else { return }
        if locked {
            lockNotch.show(banner, percent: model.batteryPercent, geometry: model.geometry, seconds: seconds)
            return
        }
        model.banner = banner
        onMain(after: seconds) { [weak self] in
            guard let self, self.powerToken == token else { return }
            self.model.banner = nil
        }
    }

    /// Applica subito una scelta fatta in Personalizza.
    private func preferenceChanged(_ feature: Preferences.Feature) {
        let on = isOn(feature)
        model.objectWillChange.send()
        switch feature {
        case .spotify:
            if on { spotify.refresh() } else { spotify.clear() }
        case .lyrics:
            if !on { model.lyricsOn = false }
        case .like:
            if on { library.trackChanged() }
        case .musicRest:
            model.scheduleRest()
        case .timer:
            if !on {
                model.cancelEntry()
                model.stopCountdown()
            }
        case .clipboard:
            if !on { model.clips = [] }
        case .calendar:
            if on { calendar.start() }
        case .downloads:
            if !on { model.download = nil }
        case .sensors:
            if on {
                sensors.start()
            } else {
                sensors.stop()
                model.sensors = SensorState()
            }
        default:
            break
        }
    }

    /// Rosso quando è scarica, giallo a metà, verde quando è piena.
    static func chargeColor(_ percent: Int) -> NSColor {
        let level = min(max((CGFloat(percent) - 10) / 85, 0), 1)
        return NSColor(calibratedHue: 0.37 * level, saturation: 0.82, brightness: 1, alpha: 1)
    }

    /// Un solo impulso quando si passa la soglia: 20% giallo, 10% rosso, 100% verde.
    private func checkBattery(before: PowerState, now: PowerState) {
        guard isOn(.batteryPulse) else { return }
        if now.plugged {
            if before.percent < 100 && now.percent >= 100 { pulse(Self.green) }
        } else if before.percent > 10 && now.percent <= 10 {
            pulse(Self.red)
        } else if before.percent > 20 && now.percent <= 20 {
            pulse(Self.yellow)
        }
    }

    private static let yellow = NSColor(srgbRed: 1, green: 0.8, blue: 0.1, alpha: 1)
    private static let red = NSColor(srgbRed: 1, green: 0.16, blue: 0.14, alpha: 1)
    private static let green = NSColor(srgbRed: 0.2, green: 1, blue: 0.45, alpha: 1)

    private func pulse(_ color: NSColor) {
        whenVisible { [weak self] in
            self?.model.pulse(Color(nsColor: color))
        }
    }

    private func present(_ notice: Notice) {
        whenVisible { [weak self] in self?.model.show(notice) }
    }

    private func countdownEnded() {
        NSSound(named: "Glass")?.play()
        present(Notice(symbol: "timer", title: "Tempo scaduto", subtitle: "Il timer è finito",
                       detail: nil, color: .yellow))
    }

    /// Aspetta che lo schermo sia acceso e sbloccato, così non ti perdi nulla.
    private func whenVisible(_ action: @escaping @MainActor () -> Void) {
        guard screenLocked || effects.isWaking else { action(); return }
        onMain(after: 1) { [weak self] in self?.whenVisible(action) }
    }

    /// Se il cavo accende lo schermo, prima finisce l'aspirazione e poi parte l'onda.
    private func waitForWake(_ token: Int, then action: @escaping @MainActor () -> Void) -> Bool {
        guard effects.isWaking else { return false }
        onMain(after: 0.4) { [weak self] in
            if self?.powerToken == token { action() }
        }
        return true
    }

    // MARK: Eventi di sistema

    private func observeSystem() {
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(didLock),
                                name: Notification.Name("com.apple.screenIsLocked"), object: nil,
                                suspensionBehavior: .deliverImmediately)
        distributed.addObserver(self, selector: #selector(didUnlock),
                                name: Notification.Name("com.apple.screenIsUnlocked"), object: nil,
                                suspensionBehavior: .deliverImmediately)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake),
            name: NSWorkspace.screensDidWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didSleep),
            name: NSWorkspace.screensDidSleepNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func didLock() { screenLocked = true }

    @objc private func didUnlock() {
        screenLocked = false
        // Già fatta alla riaccensione, sopra la schermata di blocco.
        guard !LockScreenSpace.shared.isAvailable else { return }
        onMain(after: 0.25) { [weak self] in self?.intro() }
    }

    @objc private func didSleep() {
        guard isOn(.darkness), LockScreenSpace.shared.isAvailable else { return }
        effects.armWake(geometry: model.geometry)
        guard effects.isArmed else { return }
        // Se l'avviso di riaccensione si perde, se ne accorge questo controllo.
        wakeCheck?.invalidate()
        let armedAt = Date()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard Date().timeIntervalSince(armedAt) > 2, CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return }
            onMain { [weak self] in self?.wakeUp() }
        }
        RunLoop.main.add(timer, forMode: .common)
        wakeCheck = timer
    }

    private func wakeUp() {
        wakeCheck?.invalidate()
        wakeCheck = nil
        guard effects.isArmed else { return }
        lastIntro = Date()
        model.geometry = NotchGeometry.current()
        notch?.reposition()
        effects.playWake(geometry: model.geometry) { [weak self] in self?.model.swallow() }
    }

    @objc private func didWake() {
        calendar.wokeUp()
        guard !LockScreenSpace.shared.isAvailable else { wakeUp(); return }
        onMain(after: 0.5) { [weak self] in
            guard let self, !self.screenLocked else { return }
            self.intro()
        }
    }

    @objc private func screensChanged() {
        model.geometry = NotchGeometry.current()
        notch?.reposition()
    }

    // MARK: Menu

    private func buildMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "NotchVivo")
        let menu = NSMenu()
        // Senza un menu Modifica, ⌘C e ⌘V non funzionano nelle finestre di testo.
        let edit = NSMenu(title: "Modifica")
        edit.addItem(withTitle: "Taglia", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copia", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Incolla", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Seleziona tutto", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        let bar = NSMenu()
        bar.addItem(editItem)
        NSApplication.shared.mainMenu = bar

        let tests = NSMenu()
        add(tests, "Aspira il buio", #selector(testIntro))
        add(tests, "Spegni e riaccendi lo schermo", #selector(testSleep))
        tests.addItem(.separator())
        add(tests, "Collega caricatore", #selector(testPlug))
        add(tests, "Scollega caricatore", #selector(testUnplug))
        add(tests, "Carica a Mac bloccato (blocca entro 5 secondi)", #selector(testLock))
        add(tests, "Colori dell'onda (10%, 50%, 100%)", #selector(testColors))
        tests.addItem(.separator())
        add(tests, "Batteria al 20%", #selector(testYellow))
        add(tests, "Batteria al 10%", #selector(testRed))
        add(tests, "Batteria completa", #selector(testGreen))
        tests.addItem(.separator())
        add(tests, "Cambio brano", #selector(testPeek))
        add(tests, "Avviso del calendario", #selector(testCalendar))
        add(tests, "Timer di 15 secondi", #selector(testTimer))
        add(tests, "Download", #selector(testDownload))
        add(tests, "Webcam e microfono", #selector(testSensors))
        add(menu, "Personalizza…", #selector(openPreferences))
        menu.addItem(.separator())
        let testsItem = NSMenuItem(title: "Prove", action: nil, keyEquivalent: "")
        testsItem.submenu = tests
        menu.addItem(testsItem)
        add(menu, "Collega Spotify per i Mi piace…", #selector(setupLibrary))
        add(menu, "Svuota le ultime copie", #selector(clearClips))
        menu.addItem(.separator())
        let login = add(menu, "Avvia all'accensione del Mac", #selector(toggleLogin(_:)))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        add(menu, "Esci da NotchVivo", #selector(quit))
        item.menu = menu
        statusItem = item
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func testIntro() { lastIntro = .distantPast; intro() }
    /// Spegne solo lo schermo: premi un tasto per riaccenderlo.
    @objc private func testSleep() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        try? process.run()
    }
    @objc private func testPlug() { plugged() }
    @objc private func testUnplug() { unplugged() }
    /// Dà il tempo di bloccare il Mac con ⌃⌘Q.
    @objc private func testLock() { onMain(after: 6) { [weak self] in self?.plugged() } }
    @objc private func testYellow() { pulse(Self.yellow) }
    @objc private func testRed() { pulse(Self.red) }
    @objc private func testGreen() { pulse(Self.green) }
    @objc private func testPeek() { if model.track != nil { model.peek() } else { NSSound.beep() } }
    @objc private func testTimer() { model.startCountdown(seconds: 15) }

    @objc private func openPreferences() { preferencesWindow.show() }
    @objc private func setupLibrary() { library.openSetup() }
    @objc private func clearClips() { model.clips = [] }

    @objc private func testDownload() {
        for step in 0...20 {
            onMain(after: Double(step) * 0.2) { [weak self] in self?.model.download = Double(step) / 20 }
        }
        onMain(after: 4.4) { [weak self] in
            self?.model.download = nil
            self?.present(DownloadMonitor.notice(file: "File di prova.pdf"))
        }
    }

    @objc private func testSensors() {
        model.sensors = SensorState(camera: true, micApp: "App di prova")
        onMain(after: 6) { [weak self] in self?.model.sensors = SensorState() }
    }

    @objc private func testColors() {
        for (i, percent) in [10, 50, 100].enumerated() {
            onMain(after: Double(i) * 1.7) { [weak self] in
                guard let self else { return }
                self.effects.play(.plug, geometry: self.model.geometry, color: Self.chargeColor(percent)) {}
            }
        }
    }

    @objc private func testCalendar() {
        let start = Date().addingTimeInterval(30 * 60)
        present(CalendarMonitor.notice(title: "Evento di prova", start: start,
                                       end: start.addingTimeInterval(3600), allDay: false,
                                       place: "Aula 3", color: .systemBlue))
    }

    @objc private func quit() { NSApplication.shared.terminate(nil) }

    @objc private func toggleLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSSound.beep()
            SMAppService.openSystemSettingsLoginItems()
        }
        sender.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}
