import AppKit
import SwiftUI

/// Dove si trova il notch e quanto è grande, in punti.
struct NotchGeometry: Equatable {
    var screenFrame: CGRect
    var width: CGFloat
    var height: CGFloat

    static func current() -> NotchGeometry {
        let screens = NSScreen.screens
        if let s = screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            var width: CGFloat = 190
            if let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea {
                width = s.frame.width - l.width - r.width
            }
            return NotchGeometry(screenFrame: s.frame, width: width, height: s.safeAreaInsets.top)
        }
        // Coperchio chiuso con monitor esterno: notch "finto" sullo schermo principale.
        let frame = (NSScreen.main ?? screens.first)?.frame ?? CGRect(x: 0, y: 0, width: 1470, height: 956)
        return NotchGeometry(screenFrame: frame, width: 190, height: 32)
    }
}

struct Track: Equatable {
    var id: String
    var title: String
    var artist: String
    var duration: Double   // secondi
}

enum SpotifyCommand: String {
    case playPause = "playpause"
    case next = "next track"
    case previous = "previous track"
}

/// Un avviso che apre il notch: evento del calendario o timer finito.
struct Notice: Equatable {
    var symbol: String
    var title: String
    var subtitle: String
    var detail: String?
    var color: Color
    /// Cosa succede cliccandoci sopra.
    enum Action: Equatable { case none, calendar, downloads, update }
    var action = Action.none
}

/// Conto alla rovescia: funziona anche se nel frattempo il Mac dorme.
struct Countdown: Equatable {
    var duration: Double
    var end: Date
    var pausedLeft: Double?

    var isPaused: Bool { pausedLeft != nil }

    func left(at date: Date) -> Double {
        pausedLeft ?? max(0, end.timeIntervalSince(date))
    }

    func fraction(at date: Date) -> Double {
        min(max(left(at: date) / duration, 0), 1)
    }

    /// Ogni quanto ridisegnare: spesso per i timer corti, di rado per quelli lunghi.
    var tick: Double { min(max(duration / 1500, 1.0 / 30.0), 0.5) }
}

/// Tempo scritto a mano: prima i minuti, poi i secondi.
struct TimeEntry: Equatable {
    enum Field: Equatable { case minutes, seconds }
    var field = Field.minutes
    var minutes = ""
    var seconds = ""

    var total: Int { (Int(minutes) ?? 0) * 60 + (Int(seconds) ?? 0) }
}

enum EntryKey { case digit(Int), delete, enter, cancel }

@MainActor
final class NotchModel: ObservableObject {
    enum Mode: Equatable { case idle, music, peek, lyrics, power, notice, expanded }
    enum Banner: Equatable { case plugged, unplugged }
    /// Le schermate del notch aperto.
    enum Page: String { case spotify, timer, clipboard, shelf }

    /// Tutto ciò che cambia la forma del notch: quando varia, si anima.
    struct Layout: Equatable {
        var mode: Mode
        var size: CGSize
        var gulp: Bool
    }

    @Published var geometry = NotchGeometry(screenFrame: .zero, width: 190, height: 32)
    @Published var hovering = false
    @Published var banner: Banner? {
        didSet { if let banner { shownBanner = banner } }
    }
    /// Ultimo messaggio mostrato: resta visibile mentre il notch si richiude.
    private(set) var shownBanner = Banner.plugged
    @Published var gulp = false

    /// Schermata scelta: resta quella anche dopo aver chiuso il notch o riavviato l'app.
    @Published var page = Page(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .spotify {
        didSet { UserDefaults.standard.set(page.rawValue, forKey: "page") }
    }

    /// Solo le schermate accese in Personalizza.
    var pages: [Page] {
        var list: [Page] = []
        if isOn(.spotify) { list.append(.spotify) }
        if isOn(.timer) { list.append(.timer) }
        if isOn(.clipboard) { list.append(.clipboard) }
        if isOn(.shelf) { list.append(.shelf) }
        return list
    }
    /// Mentre porti un file si apre quella dei file, senza cambiare la tua scelta.
    @Published var temporaryPage: Page?
    var currentPage: Page {
        if let temporaryPage, pages.contains(temporaryPage) { return temporaryPage }
        return pages.contains(page) ? page : (pages.first ?? .spotify)
    }

    // File appoggiati nel notch
    @Published var shelf: [ShelfItem] = []
    @Published var dropTargeted = false
    var onShelfRemove: (ShelfItem) -> Void = { _ in }

    // Impulso della batteria
    @Published private(set) var glowing = false
    @Published private(set) var glowColor = Color.white
    /// L'alone esiste solo durante l'impulso, così non pesa per il resto del tempo.
    @Published private(set) var glowMounted = false
    private var glowToken = 0

    /// Menu ✨ aperto: le animazioni continue si fermano per lasciarlo scorrere fluido.
    @Published var menuOpen = false

    // Musica
    @Published var track: Track? {
        didSet {
            guard oldValue?.id != track?.id else { return }
            liked = false
            musicResting = false
            scheduleRest()
            onTrackChange()
        }
    }
    @Published var liked = false
    @Published var isPlaying = false {
        didSet { if oldValue != isPlaying { playingChanged() } }
    }
    /// Resta vero un attimo dopo la pausa, così i puntini si posano invece di bloccarsi.
    @Published var dotsAwake = false
    @Published var artwork: NSImage?
    @Published var accent = Color.white
    @Published var position: Double = 0
    @Published var positionDate = Date()
    /// Punto scelto mentre trascini la barra.
    @Published var scrub: Double?
    /// La musica è ferma da un po': il notch torna piccolo.
    @Published private(set) var musicResting = false
    private var restToken = 0
    @Published private(set) var peeking = false
    private var peekToken = 0

    // Testo sincronizzato
    enum LyricsState: Equatable { case off, loading, ready, missing }
    @Published var lyricsOn = UserDefaults.standard.bool(forKey: "lyricsOn") {
        didSet {
            UserDefaults.standard.set(lyricsOn, forKey: "lyricsOn")
            onLyricsToggle()
        }
    }
    @Published var lyrics: [LyricLine] = []
    @Published var lyricsState = LyricsState.off

    // Appunti, webcam, microfono, download
    @Published var clips: [Clip] = []
    @Published var clipsBlocked = false
    @Published var sensors = SensorState()
    /// Avanzamento 0...1, -1 se non si sa quanto manca, nil se non c'è nulla in corso.
    @Published var download: Double?

    // Batteria
    @Published var batteryPercent = 100
    @Published var isPlugged = false

    // Avvisi e timer
    @Published private(set) var notice: Notice?
    /// Ultimo avviso mostrato: resta visibile mentre il notch si richiude.
    private(set) var shownNotice: Notice?
    private var noticeQueue: [Notice] = []
    /// Hai cliccato un avviso: il notch resta chiuso finché non esci col mouse.
    @Published private var heldClosed = false
    private var noticeToken = 0
    @Published private(set) var countdown: Countdown?
    private var countdownCheck: Timer?
    @Published var timerMinutes = max(1, UserDefaults.standard.object(forKey: "timerMinutes") as? Int ?? 25) {
        didSet { UserDefaults.standard.set(timerMinutes, forKey: "timerMinutes") }
    }

    /// Diverso da nil mentre stai scrivendo il tempo con la matitina.
    @Published private(set) var entry: TimeEntry? {
        didSet { if (oldValue == nil) != (entry == nil) { onEntryChange(entry != nil) } }
    }
    var onEntryChange: (Bool) -> Void = { _ in }

    var onTrackChange: () -> Void = {}
    var onLike: () -> Void = {}
    var onCopyAgain: (Clip) -> Void = { _ in }
    var onAskClipboard: () -> Void = {}
    var onCommand: (SpotifyCommand) -> Void = { _ in }
    var onSeek: (Double) -> Void = { _ in }
    var onHoverStart: () -> Void = {}
    var onPlayingChange: (Bool) -> Void = { _ in }
    var onLyricsToggle: () -> Void = {}
    var onCountdownEnd: () -> Void = {}
    var onUpdate: () -> Void = {}

    // MARK: Forma

    var mode: Mode {
        if notice != nil { return .notice }
        if hovering && !heldClosed && !pages.isEmpty { return .expanded }
        if banner != nil { return .power }
        guard track != nil, !musicResting || isPlaying else { return .idle }
        if peeking { return .peek }
        if lyricsOn && isPlaying && !lyrics.isEmpty { return .lyrics }
        return .music
    }

    /// Il bordino segue il timer; se non c'è, il download; se no, la durata della canzone.
    var hasBorder: Bool { countdown != nil || download != nil || showsSongBorder }

    var showsSongBorder: Bool {
        guard isOn(.songBorder), (track?.duration ?? 0) > 0 else { return false }
        return mode == .expanded || isPlaying || !musicResting
    }

    var layout: Layout { Layout(mode: mode, size: bodySize, gulp: gulp) }

    /// Larghezza delle "ali" ai lati del notch.
    static let musicWing: CGFloat = 42
    static let powerWing: CGFloat = 98
    static let textWing: CGFloat = 88

    // Altezze delle parti della scheda aperta.
    static let trackHeight: CGFloat = 84 + 12 + 16
    static let emptyHeight: CGFloat = 40
    static let lyricHeight: CGFloat = 20
    static let timerHeight: CGFloat = 88
    static let gap: CGFloat = 12
    static let clipHeight: CGFloat = 34
    static let clipGap: CGFloat = 6
    static let shelfHeight: CGFloat = 84
    static let sensorRowHeight: CGFloat = 16

    /// Spazio in più, ai lati, per i puntini di webcam e microfono.
    var sensorWing: CGFloat {
        guard sensors.active else { return 0 }
        return mode == .idle ? 22 : 14
    }

    /// Dimensione della zona nera (senza i raccordi in alto).
    var bodySize: CGSize {
        let w = geometry.width, h = geometry.height
        var size: CGSize
        switch mode {
        case .idle: size = CGSize(width: w + 2 * sensorWing, height: h)
        case .music: size = CGSize(width: w + 2 * (Self.musicWing + sensorWing), height: h)
        case .peek: size = CGSize(width: w + 2 * Self.textWing, height: h + 40)
        case .lyrics: size = CGSize(width: w + 2 * Self.textWing, height: h + 26)
        case .power: size = CGSize(width: w + 2 * Self.powerWing, height: h)
        case .notice: size = CGSize(width: max(w + 180, 370), height: h + (shownNotice?.detail == nil ? 62 : 78))
        case .expanded:
            var content: CGFloat
            switch currentPage {
            case .timer:
                content = Self.timerHeight
            case .clipboard:
                let rows = CGFloat(clipsBlocked ? 1 : max(clips.count, 1))
                content = rows * Self.clipHeight + (rows - 1) * Self.clipGap
            case .shelf:
                content = Self.shelfHeight
            case .spotify:
                content = track == nil ? Self.emptyHeight : Self.trackHeight
                if track != nil && lyricsOn { content += Self.gap + Self.lyricHeight }
            }
            if sensors.active { content += Self.gap + Self.sensorRowHeight }
            // Con quattro linguette serve più spazio accanto al notch.
            let width = pages.count > 3 ? max(w + 300, 485) : max(w + 240, 425)
            size = CGSize(width: width, height: h + 8 + content + 16)
        }
        // Il bordo del timer o del brano deve stare appena fuori dal notch fisico, o non si vedrebbe.
        if hasBorder && (mode == .idle || mode == .music || mode == .power) {
            size.height += 4
            if mode == .idle { size.width += 8 }
        }
        // Durante l'impulso il notch si gonfia appena, così la luce esce dal bordo fisico.
        if glowing && mode != .expanded && mode != .notice {
            size.width += 10
            size.height += 6
        }
        if gulp && mode != .expanded && mode != .notice {
            size.width += 34
            size.height += 12
        }
        return size
    }

    var topRadius: CGFloat {
        switch mode {
        case .idle: return gulp ? 8 : (hasBorder || glowing || sensors.active ? 4 : 0)
        case .expanded, .notice: return 12
        default: return 6
        }
    }

    var bottomRadius: CGFloat {
        switch mode {
        case .expanded: return 26
        case .notice: return 22
        case .peek, .lyrics: return 16
        default: return gulp ? 16 : 10
        }
    }

    /// Il notch "deglutisce" il buio appena aspirato.
    func swallow() {
        gulp = true
        onMain(after: 0.17) { [weak self] in self?.gulp = false }
    }

    /// Il notch si illumina una volta sola e si spegne.
    func pulse(_ color: Color) {
        glowToken += 1
        let token = glowToken
        glowColor = color
        glowMounted = true
        // Un istante dopo, o comparirebbe di colpo invece di accendersi.
        onMain(after: 0.03) { [weak self] in
            guard let self, self.glowToken == token else { return }
            self.glowing = true
        }
        onMain(after: 0.78) { [weak self] in
            guard let self, self.glowToken == token else { return }
            self.glowing = false
        }
        onMain(after: 1.7) { [weak self] in
            guard let self, self.glowToken == token else { return }
            self.glowMounted = false
        }
    }

    func hoverEnded() {
        hovering = false
        heldClosed = false
        temporaryPage = nil
        dropTargeted = false
        scheduleRest()
        if notice != nil { dismissNotice() }
    }

    // MARK: Musica

    func currentPosition(at date: Date) -> Double {
        if let scrub { return scrub }
        let p = isPlaying ? position + date.timeIntervalSince(positionDate) : position
        return min(max(p, 0), max(track?.duration ?? 0, 0))
    }

    /// Fine del trascinamento: Spotify salta al punto scelto.
    func finishScrub() {
        guard let target = scrub else { return }
        position = target
        positionDate = Date()
        scrub = nil
        onSeek(target)
    }

    /// Fa ripartire il conto della pausa; se la musica suona, lo annulla.
    func scheduleRest() {
        restToken += 1
        guard track != nil, !isPlaying, isOn(.musicRest) else {
            if musicResting { musicResting = false }
            return
        }
        let token = restToken
        onMain(after: Double(Preferences.shared.restDelay)) { [weak self] in
            guard let self, self.restToken == token, !self.isPlaying, self.track != nil else { return }
            self.musicResting = true
        }
    }

    /// Mostra per un attimo il titolo del nuovo brano.
    func peek() {
        guard isOn(.songTitle) else { return }
        peekToken += 1
        let token = peekToken
        peeking = true
        onMain(after: 3) { [weak self] in
            guard let self, self.peekToken == token else { return }
            self.peeking = false
        }
    }

    func lyric(at date: Date) -> String {
        // Un filo di anticipo, così la riga arriva insieme alla voce.
        let now = currentPosition(at: date) + 0.2
        return lyrics.last(where: { $0.time <= now })?.text ?? ""
    }

    private func playingChanged() {
        onPlayingChange(isPlaying)
        scheduleRest()
        if isPlaying {
            dotsAwake = true
        } else {
            onMain(after: 1.0) { [weak self] in
                guard let self, !self.isPlaying else { return }
                self.dotsAwake = false
            }
        }
    }

    // MARK: Avvisi

    func show(_ new: Notice) {
        guard notice == nil else { noticeQueue.append(new); return }
        shownNotice = new
        notice = new
        noticeToken += 1
        let token = noticeToken
        onMain(after: 9) { [weak self] in
            guard let self, self.noticeToken == token, self.notice != nil else { return }
            // Se ci sei sopra col mouse resta aperto: si chiude quando esci.
            if !self.hovering { self.dismissNotice() }
        }
    }

    /// Chiude l'avviso dopo un clic, senza aprire la scheda che ci sta sotto.
    func noticeClicked() {
        heldClosed = hovering
        dismissNotice()
    }

    func dismissNotice() {
        notice = nil
        guard !noticeQueue.isEmpty else { return }
        let next = noticeQueue.removeFirst()
        onMain(after: 0.6) { [weak self] in self?.show(next) }
    }

    // MARK: Timer

    func beginEntry() { entry = TimeEntry() }
    func cancelEntry() { entry = nil }

    func press(_ key: EntryKey) {
        guard var e = entry else { return }
        switch key {
        case .digit(let n):
            if e.field == .minutes {
                if e.minutes.count < 3 { e.minutes += "\(n)" }
            } else if e.seconds.count < 2 {
                e.seconds += "\(n)"
            }
        case .delete:
            if e.field == .minutes {
                e.minutes = String(e.minutes.dropLast())
            } else if e.seconds.isEmpty {
                e.field = .minutes   // cancella ancora: torna ai minuti
            } else {
                e.seconds = String(e.seconds.dropLast())
            }
        case .enter:
            if e.field == .minutes {
                e.field = .seconds
            } else if e.total > 0 {
                entry = nil
                startCountdown(seconds: Double(e.total))
                return
            } else {
                NSSound.beep()
                e = TimeEntry()
            }
        case .cancel:
            entry = nil
            return
        }
        entry = e
    }

    func startCountdown(seconds: Double) {
        countdown = Countdown(duration: seconds, end: Date().addingTimeInterval(seconds), pausedLeft: nil)
        countdownCheck?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            onMain { [weak self] in self?.checkCountdown() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        countdownCheck = timer
    }

    func toggleCountdownPause() {
        guard var c = countdown else { return }
        if let left = c.pausedLeft {
            c.end = Date().addingTimeInterval(left)
            c.pausedLeft = nil
        } else {
            c.pausedLeft = c.left(at: Date())
        }
        countdown = c
    }

    func stopCountdown() {
        countdownCheck?.invalidate()
        countdownCheck = nil
        countdown = nil
    }

    private func checkCountdown() {
        guard let c = countdown, !c.isPaused, c.left(at: Date()) <= 0 else { return }
        stopCountdown()
        onCountdownEnd()
    }
}
