import AppKit
import SwiftUI

/// Rettangolo con angoli arrotondati in basso e raccordi "al contrario" in alto, come il notch vero.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = max(0, topRadius)
        let b = max(0, min(bottomRadius, r.height - t, r.width / 2 - t))
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t),
                       control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + b, y: r.maxY),
                       control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - b),
                       control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY),
                       control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Solo il contorno del notch (lato sinistro, sotto, lato destro), per il bordino.
struct NotchOutline: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var inset: CGFloat = 1

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in r: CGRect) -> Path {
        let t = max(0, topRadius)
        let left = r.minX + t + inset, right = r.maxX - t - inset, bottom = r.maxY - inset
        let b = max(0, min(bottomRadius, r.height - t, r.width / 2 - t) - inset)
        var p = Path()
        p.move(to: CGPoint(x: left - t, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: r.minY + t), control: CGPoint(x: left, y: r.minY))
        p.addLine(to: CGPoint(x: left, y: bottom - b))
        p.addQuadCurve(to: CGPoint(x: left + b, y: bottom), control: CGPoint(x: left, y: bottom))
        p.addLine(to: CGPoint(x: right - b, y: bottom))
        p.addQuadCurve(to: CGPoint(x: right, y: bottom - b), control: CGPoint(x: right, y: bottom))
        p.addLine(to: CGPoint(x: right, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: right + t, y: r.minY), control: CGPoint(x: right, y: r.minY))
        return p
    }
}

/// La forma del notch in un dato istante dell'animazione.
struct OutlineGeometry {
    var size: CGSize
    var topRadius: CGFloat
    var bottomRadius: CGFloat
}

/// Fa seguire al bordino la stessa animazione della zona nera, fotogramma per fotogramma.
/// Senza, il bordino (che si ridisegna da solo col tempo) salterebbe subito alla misura finale.
struct AnimatedOutline<Content: View>: View, Animatable {
    var width: CGFloat
    var height: CGFloat
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    let content: (OutlineGeometry) -> Content

    init(size: CGSize, topRadius: CGFloat, bottomRadius: CGFloat,
         @ViewBuilder content: @escaping (OutlineGeometry) -> Content) {
        self.width = size.width
        self.height = size.height
        self.topRadius = topRadius
        self.bottomRadius = bottomRadius
        self.content = content
    }

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(width, height), AnimatablePair(topRadius, bottomRadius)) }
        set {
            width = newValue.first.first
            height = newValue.first.second
            topRadius = newValue.second.first
            bottomRadius = newValue.second.second
        }
    }

    var body: some View {
        content(OutlineGeometry(size: CGSize(width: width, height: height),
                                topRadius: topRadius, bottomRadius: bottomRadius))
            .frame(width: width, height: height)
            // Le misure arrivano già animate: animarle di nuovo le farebbe restare indietro.
            .transaction { $0.animation = nil }
    }
}

@MainActor
struct NotchView: View {
    @ObservedObject var model: NotchModel
    let levels: LevelStore

    private var expanded: Bool { model.mode == .expanded }
    private var opening: Bool {
        switch model.mode {
        case .expanded, .power, .peek, .notice: return true
        default: return false
        }
    }
    private var showsMusic: Bool {
        guard model.track != nil else { return false }
        switch model.mode {
        case .expanded: return model.currentPage == .spotify
        case .music, .peek, .lyrics: return true
        default: return false
        }
    }
    private var fullWidth: CGFloat { model.bodySize.width + model.topRadius * 2 }

    /// Si apre con un filo di elasticità, ma si richiude senza mai rimbalzare:
    /// altrimenti si nota lo stacco tra il notch vero e quello disegnato.
    private var motion: Animation {
        if model.gulp { return .easeOut(duration: 0.16) }
        return opening ? .spring(response: 0.42, dampingFraction: 0.82)
                       : .spring(response: 0.52, dampingFraction: 1.0)
    }

    var body: some View {
        let top = model.topRadius
        let full = CGSize(width: fullWidth, height: model.bodySize.height)

        content(full: full, top: top)
            .frame(width: full.width, height: full.height, alignment: .topLeading)
            .clipShape(NotchShape(topRadius: top, bottomRadius: model.bottomRadius))
            .overlay(alignment: .top) {
                AnimatedOutline(size: full, topRadius: top, bottomRadius: model.bottomRadius) { shape in
                    progressBorder(shape)
                }
                .opacity(model.hasBorder ? 1 : 0)
                .allowsHitTesting(false)
            }
            .overlay { if model.glowMounted { batteryGlow(top: top) } }
            // L'ombra sta su una sagoma ferma dietro, e solo a notch aperto: applicata al contenuto,
            // andrebbe ricalcolata a ogni movimento dei puntini, anche quando non si vede.
            .background {
                if expanded {
                    NotchShape(topRadius: top, bottomRadius: model.bottomRadius)
                        .fill(Color.black)
                        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                        // In chiusura sparisce subito: svanendo piano resterebbe grande
                        // dietro al notch che si restringe, come un alone grigio.
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
            .animation(motion, value: model.layout)
            .animation(.easeInOut(duration: 0.3), value: model.track)
            .environment(\.colorScheme, .dark)
    }

    private func content(full: CGSize, top: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color.black
            powerBanner
            if expanded {
                expandedHeader.transition(.opacity)
                expandedCard.transition(.opacity)
            }
            if model.sensors.active && model.mode != .notice && model.mode != .power && !expanded {
                sensorDots(full: full, top: top).transition(.opacity)
            }
            if model.mode == .notice {
                noticeCard.transition(.opacity)
            }
            if model.mode == .peek {
                peekText.transition(.opacity)
            }
            if model.mode == .lyrics {
                lyricLine(size: 12.5)
                    .frame(height: 24)
                    .padding(.horizontal, 16 + top)
                    .padding(.top, model.geometry.height - 2)
                    .frame(width: full.width)
                    .transition(.opacity)
            }
            if showsMusic {
                artworkView(full: full, top: top)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
                dots(full: full, top: top)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
    }

    /// L'impulso della batteria, solo attorno al notch.
    private func batteryGlow(top: CGFloat) -> some View {
        NotchOutline(topRadius: top, bottomRadius: model.bottomRadius)
            .stroke(model.glowColor, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            .shadow(color: model.glowColor, radius: 5)
            .shadow(color: model.glowColor.opacity(0.8), radius: 14)
            .animation(.easeInOut(duration: 0.7)) { $0.opacity(model.glowing ? 1 : 0) }
            .allowsHitTesting(false)
    }

    // MARK: Timer

    /// Pieno alla partenza, poi si consuma da sinistra verso destra.
    /// Il timer (giallo) ha la precedenza, poi i download (azzurro, che si riempie),
    /// poi la canzone, col colore della copertina.
    @ViewBuilder
    private func progressBorder(_ shape: OutlineGeometry) -> some View {
        if let countdown = model.countdown {
            TimelineView(.animation(minimumInterval: countdown.tick,
                                    paused: countdown.isPaused || model.menuOpen)) { context in
                borderLine(shape, left: countdown.fraction(at: context.date),
                           color: .yellow, dimmed: countdown.isPaused)
            }
        } else if let download = model.download {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: download >= 0 || model.menuOpen)) { context in
                downloadLine(shape, download, now: context.date.timeIntervalSinceReferenceDate)
            }
        } else if let track = model.track, track.duration > 0 {
            // Resta presente anche quando va nascosto: così svanisce mentre si restringe col notch.
            // Uno scatto ogni mezzo punto circa: più spesso non si noterebbe.
            TimelineView(.animation(minimumInterval: min(max(track.duration / 800, 0.15), 0.5),
                                    paused: !model.hasBorder || model.menuOpen
                                        || (!model.isPlaying && model.scrub == nil))) { context in
                borderLine(shape, left: 1 - model.currentPosition(at: context.date) / track.duration,
                           color: model.accent, dimmed: !model.isPlaying)
            }
        }
    }

    private func borderLine(_ shape: OutlineGeometry, left: Double, color: Color, dimmed: Bool) -> some View {
        borderSegment(shape, from: 1 - left, to: 1, color: color, dimmed: dimmed)
    }

    /// Si riempie da sinistra a destra; se la dimensione è ignota, un tratto che scorre.
    private func downloadLine(_ shape: OutlineGeometry, _ value: Double, now: Double) -> some View {
        let sweep = now.truncatingRemainder(dividingBy: 1.6) / 1.6 * 1.3 - 0.3
        return borderSegment(shape, from: value < 0 ? sweep : 0, to: value < 0 ? sweep + 0.3 : value,
                             color: downloadColor, dimmed: false)
    }

    private func borderSegment(_ shape: OutlineGeometry, from: Double, to: Double,
                               color: Color, dimmed: Bool) -> some View {
        NotchOutline(topRadius: shape.topRadius, bottomRadius: shape.bottomRadius)
            .trim(from: CGFloat(min(max(from, 0), 1)), to: CGFloat(min(max(to, 0), 1)))
            .stroke(color.opacity(dimmed ? 0.45 : 1),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            .shadow(color: color.opacity(0.55), radius: 4)
            .frame(width: shape.size.width, height: shape.size.height)
    }

    private var timerCard: some View {
        Group {
            if let countdown = model.countdown {
                runningTimer(countdown)
            } else if let entry = model.entry {
                timeEntry(entry)
            } else {
                timerSetup
            }
        }
        .frame(height: NotchModel.timerHeight)
    }

    private func runningTimer(_ countdown: Countdown) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    Text(clock(countdown.left(at: context.date).rounded(.up)))
                        .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.yellow.opacity(countdown.isPaused ? 0.5 : 1))
                }
                Text(countdown.isPaused ? "In pausa" : "Tempo rimanente")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
            }
            Spacer()
            HStack(spacing: 12) {
                stepButton(countdown.isPaused ? "play.fill" : "pause.fill", size: 42, tint: .yellow, repeats: false) {
                    model.toggleCountdownPause()
                }
                stepButton("stop.fill", size: 42, repeats: false) { model.stopCountdown() }
            }
        }
    }

    private var timerSetup: some View {
        VStack(spacing: 14) {
            HStack(spacing: 18) {
                stepButton("minus", size: 34) { model.timerMinutes = max(1, model.timerMinutes - 1) }
                Text("\(model.timerMinutes) min")
                    .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 150)
                stepButton("plus", size: 34) { model.timerMinutes = min(240, model.timerMinutes + 1) }
            }
            .frame(height: 44)
            HStack(spacing: 8) {
                ForEach([5, 15, 25, 50], id: \.self) { minutes in
                    pill("\(minutes)", selected: model.timerMinutes == minutes) { model.timerMinutes = minutes }
                }
                Button { model.beginEntry() } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 38, height: 26)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Scrivi il tempo")
                Spacer(minLength: 0)
                Button { model.startCountdown(seconds: Double(model.timerMinutes) * 60) } label: {
                    Label("Avvia", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 16)
                        .frame(height: 30)
                        .background(Color.yellow, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .frame(height: 30)
        }
    }

    /// Matitina: minuti, Invio, secondi, Invio e parte.
    private func timeEntry(_ entry: TimeEntry) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                entryField(entry.minutes, unit: "min", active: entry.field == .minutes)
                entryField(entry.seconds, unit: "sec", active: entry.field == .seconds)
            }
            .frame(height: 50)
            HStack {
                Text(entry.field == .minutes ? "Scrivi i minuti e premi Invio"
                                             : "Scrivi i secondi e premi Invio per partire")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 0)
                Button { model.cancelEntry() } label: {
                    Text("Annulla")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(height: 20)
        }
    }

    private func entryField(_ text: String, unit: String, active: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text.isEmpty ? "0" : text)
                .font(.system(size: 32, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(active ? Color.yellow.opacity(text.isEmpty ? 0.4 : 1)
                                        : Color.white.opacity(text.isEmpty ? 0.3 : 0.9))
            Text(unit)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.yellow.opacity(active ? 0.9 : 0), lineWidth: 1.5)
        }
    }

    private func pill(_ title: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(selected ? Color.yellow : Color.white.opacity(0.85))
                .frame(width: 38, height: 26)
                .background(selected ? Color.yellow.opacity(0.2) : Color.white.opacity(0.12), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Bottone tondo. Con − e + puoi tenere premuto per scorrere i minuti.
    private func stepButton(_ symbol: String, size: CGFloat, tint: Color = .white, repeats: Bool = true,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(tint.opacity(0.15), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(repeats ? .enabled : .disabled)
    }

    // MARK: Appunti

    private var clipboardCard: some View {
        VStack(spacing: NotchModel.clipGap) {
            if model.clipsBlocked {
                clipMessage("macOS blocca la lettura degli appunti", button: "Consenti") { model.onAskClipboard() }
            } else if model.clips.isEmpty {
                clipMessage("Le ultime 3 cose che copi appariranno qui", button: nil) {}
            } else {
                ForEach(model.clips) { clip in
                    ClipRow(clip: clip) { model.onCopyAgain(clip) }
                        .frame(height: NotchModel.clipHeight)
                }
            }
        }
    }

    private func clipMessage(_ text: String, button: String?, action: @escaping () -> Void) -> some View {
        HStack {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.55))
            if let button {
                Spacer(minLength: 0)
                Button(button, action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: NotchModel.clipHeight)
    }

    // MARK: File

    private var shelfCard: some View {
        let outline = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return Group {
            if model.shelf.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 20))
                    Text(model.dropTargeted ? "Lascia qui" : "Trascina qui un file, lo riprendi quando vuoi")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(.white.opacity(model.dropTargeted ? 0.95 : 0.55))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    outline.strokeBorder(Color.white.opacity(model.dropTargeted ? 0 : 0.2),
                                         style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if model.shelf.count > 1 {
                            ShelfTile(title: "Tutti (\(model.shelf.count))", urls: model.shelf.map(\.url),
                                      icon: nil, missing: false, onRemove: nil)
                        }
                        ForEach(model.shelf) { item in
                            ShelfTile(title: item.name, urls: [item.url],
                                      icon: NSWorkspace.shared.icon(forFile: item.url.path),
                                      missing: !item.exists) { model.onShelfRemove(item) }
                        }
                    }
                }
            }
        }
        .frame(height: NotchModel.shelfHeight)
        .overlay {
            outline.strokeBorder(downloadColor, lineWidth: 2)
                .opacity(model.dropTargeted ? 1 : 0)
                .allowsHitTesting(false)
        }
    }

    // MARK: Webcam e microfono

    /// Verde: webcam. Giallo: microfono.
    private func sensorDots(full: CGSize, top: CGFloat) -> some View {
        let box: CGFloat = 14
        let wing: CGFloat = model.mode == .idle ? 22 : 18
        return VStack(spacing: 4) {
            if model.sensors.camera { sensorDot(.green) }
            if model.sensors.mic { sensorDot(.yellow) }
        }
        .frame(width: box, height: model.geometry.height)
        .offset(x: full.width - top - (wing + box) / 2)
    }

    private func sensorDot(_ color: Color) -> some View {
        Circle().fill(color)
            .frame(width: 6, height: 6)
            .shadow(color: color.opacity(0.8), radius: 3)
    }

    private var sensorRow: some View {
        HStack(spacing: 14) {
            if model.sensors.camera {
                HStack(spacing: 6) { sensorDot(.green); Text("Webcam accesa") }
            }
            if let app = model.sensors.micApp {
                HStack(spacing: 6) { sensorDot(.yellow); Text("Microfono: \(app)") }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.white.opacity(0.7))
        .lineLimit(1)
        .frame(height: NotchModel.sensorRowHeight)
    }

    // MARK: Avvisi

    private var noticeCard: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(model.shownNotice?.color ?? .white)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.shownNotice?.title ?? "")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Text(model.shownNotice?.subtitle ?? "")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                if let detail = model.shownNotice?.detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: model.shownNotice?.symbol ?? "calendar")
                .font(.system(size: 20))
                .foregroundStyle(model.shownNotice?.color ?? .white)
        }
        .frame(height: model.shownNotice?.detail == nil ? 38 : 54)
        .contentShape(Rectangle())
        .onTapGesture {
            switch model.shownNotice?.action {
            case .calendar?: open("com.apple.iCal")
            case .downloads?: NSWorkspace.shared.open(DownloadMonitor.folder)
            case .update?: model.onUpdate()
            default: break
            }
            model.noticeClicked()
        }
        .padding(.horizontal, 22 + model.topRadius)
        .padding(.top, model.geometry.height + 8)
        .frame(width: fullWidth)
    }

    // MARK: Musica

    /// Una sola copertina, che dall'ala sinistra cresce fino alla scheda.
    private func artworkView(full: CGSize, top: CGFloat) -> some View {
        let h = model.geometry.height
        let small = h - 10
        let side: CGFloat = expanded ? 84 : small
        let x: CGFloat = expanded ? top + 20 : top + (NotchModel.musicWing - small) / 2
        let y: CGFloat = expanded ? h + 8 : 5
        return ZStack {
            if let image = model.artwork {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Color(white: 0.18)
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.4))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: expanded ? 12 : 6, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { openSpotify() }
        .offset(x: x, y: y)
    }

    private func dots(full: CGSize, top: CGFloat) -> some View {
        let box = CGSize(width: 28, height: 20)
        let h = model.geometry.height
        let x = expanded
            ? full.width - top - 20 - box.width
            : full.width - top - model.sensorWing - (NotchModel.musicWing + box.width) / 2
        let y = expanded ? h + 8 : (h - box.height) / 2
        return DotsView(levels: levels, playing: model.isPlaying,
                        awake: model.dotsAwake && !model.menuOpen, color: model.accent)
            .frame(width: box.width, height: box.height)
            .offset(x: x, y: y)
    }

    private var expandedCard: some View {
        VStack(spacing: NotchModel.gap) {
            switch model.currentPage {
            case .timer:
                timerCard
            case .clipboard:
                clipboardCard
            case .shelf:
                shelfCard
            case .spotify:
                if model.track == nil {
                    emptyCard
                } else {
                    trackCard
                    if model.lyricsOn {
                        lyricLine(size: 13).frame(height: NotchModel.lyricHeight)
                    }
                }
            }
            if model.sensors.active { sensorRow }
        }
        .padding(.horizontal, 20 + model.topRadius)
        .padding(.top, model.geometry.height + 8)
        .frame(width: fullWidth)
    }

    private var trackCard: some View {
        VStack(spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Color.clear.frame(width: 84, height: 84)   // spazio della copertina
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.track?.title ?? "")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.trailing, 36)            // spazio dei puntini
                    Text(model.track?.artist ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .padding(.trailing, 36)
                    Spacer(minLength: 0)
                    HStack(spacing: 22) {
                        control("backward.fill", size: 15, .previous)
                        control(model.isPlaying ? "pause.fill" : "play.fill", size: 21, .playPause)
                        control("forward.fill", size: 15, .next)
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .leading) { if isOn(.like) { likeButton } }
                    .overlay(alignment: .trailing) { if isOn(.lyrics) { lyricsButton } }
                }
                .frame(height: 84)
            }
            progress
        }
    }

    private var likeButton: some View {
        Button { model.onLike() } label: {
            Image(systemName: model.liked ? "heart.fill" : "heart")
                .font(.system(size: 15))
                .foregroundStyle(model.liked ? Color.green : Color.white.opacity(0.55))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 28, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Mi piace")
    }

    private var lyricsButton: some View {
        Button { model.lyricsOn.toggle() } label: {
            Image(systemName: model.lyricsOn ? "quote.bubble.fill" : "quote.bubble")
                .font(.system(size: 14))
                .foregroundStyle(model.lyricsOn ? model.accent : Color.white.opacity(0.55))
                .frame(width: 28, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Testo sincronizzato")
    }

    /// La riga che si sta cantando.
    private func lyricLine(size: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let text = lyricText(at: context.date)
            ZStack {
                Text(text)
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(.white.opacity(model.lyricsState == .ready ? 0.95 : 0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .id(text)
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity)
            .animation(.easeInOut(duration: 0.2), value: text)
        }
    }

    private func lyricText(at date: Date) -> String {
        switch model.lyricsState {
        case .off: return ""
        case .loading: return "Cerco il testo…"
        case .missing: return "Testo non trovato per questo brano"
        case .ready:
            let line = model.lyric(at: date)
            return line.isEmpty ? "♪" : line
        }
    }

    private var peekText: some View {
        VStack(spacing: 1) {
            Text(model.track?.title ?? "")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Text(model.track?.artist ?? "")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
        }
        .lineLimit(1)
        .padding(.horizontal, 18 + model.topRadius)
        .padding(.top, model.geometry.height)
        .frame(width: fullWidth)
    }

    /// Clicca o trascina per spostarti nel brano.
    private var progress: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = max(model.track?.duration ?? 0, 0.1)
            let now = model.currentPosition(at: context.date)
            HStack(spacing: 8) {
                Text(clock(now)).frame(width: 34, alignment: .leading)
                seekBar(now: now, duration: duration)
                Text(clock(duration)).frame(width: 34, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.55))
        }
        .frame(height: 16)
    }

    private func seekBar(now: Double, duration: Double) -> some View {
        let dragging = model.scrub != nil
        let thickness: CGFloat = dragging ? 7 : 4
        return GeometryReader { geo in
            let width: CGFloat = max(geo.size.width, 12)
            let filled: CGFloat = width * CGFloat(min(now / duration, 1))
            let knob: CGFloat = min(max(filled - 5.5, 0), width - 11)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(height: thickness)
                Capsule().fill(model.accent).frame(width: max(4, filled), height: thickness)
                Circle().fill(Color.white)
                    .frame(width: 11, height: 11)
                    .offset(x: knob)
                    .opacity(dragging ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let x: CGFloat = min(max(value.location.x / width, 0), 1)
                        model.scrub = Double(x) * duration
                    }
                    .onEnded { _ in model.finishScrub() }
            )
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
    }

    private func control(_ symbol: String, size: CGFloat, _ command: SpotifyCommand) -> some View {
        Button { model.onCommand(command) } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(.white)
                .frame(width: 34, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Scheda senza musica

    private var emptyCard: some View {
        Button { openSpotify() } label: {
            HStack(spacing: 8) {
                Image(systemName: "music.note")
                Text("Niente in riproduzione · Apri Spotify")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.85))
            .frame(maxWidth: .infinity)
            .frame(height: NotchModel.emptyHeight)
            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// Ai due lati del notch quando è aperto.
    private var expandedHeader: some View {
        HStack {
            HStack(spacing: 3) {
                ForEach(model.pages, id: \.self) { page in
                    switch page {
                    case .spotify: tab(page, symbol: "music.note", help: "Spotify")
                    case .timer: tab(page, symbol: "timer", help: "Timer")
                    case .clipboard: tab(page, symbol: "doc.on.clipboard", help: "Ultime copie")
                    case .shelf: tab(page, symbol: model.shelf.isEmpty ? "tray" : "tray.full.fill", help: "File")
                    }
                }
            }
            Spacer()
            HStack(spacing: 3) {
                if model.isPlugged {
                    Image(systemName: "bolt.fill").foregroundStyle(.green)
                }
                Text("\(model.batteryPercent)%")
            }
        }
        .font(.system(size: 11, weight: .semibold).monospacedDigit())
        .foregroundStyle(.white.opacity(0.6))
        .padding(.horizontal, 20 + model.topRadius)
        .frame(width: model.bodySize.width + model.topRadius * 2, height: model.geometry.height)
    }

    /// Linguetta per passare da una schermata all'altra.
    private func tab(_ page: NotchModel.Page, symbol: String, help: String) -> some View {
        let selected = model.currentPage == page
        let running = page == .timer && model.countdown != nil
        let tint: Color = running ? .yellow : .white
        return Button {
            model.cancelEntry()
            model.temporaryPage = nil
            model.page = page
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint.opacity(selected ? 1 : 0.45))
                .frame(width: 28, height: 22)
                .background(Color.white.opacity(selected ? 0.18 : 0), in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: Carica

    private var powerBanner: some View {
        let visible = model.mode == .power
        let plugged = model.shownBanner == .plugged
        return HStack(spacing: 0) {
            Text("\(model.batteryPercent)%")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .frame(width: NotchModel.powerWing)
            Color.clear.frame(width: model.geometry.width)
            HStack(spacing: 4) {
                Image(systemName: plugged ? "bolt.fill" : "powerplug")
                Text(plugged ? (model.batteryPercent >= 100 ? "Carico" : "In carica") : "Scollegato")
            }
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .frame(width: NotchModel.powerWing)
        }
        .foregroundStyle(plugged ? Color(nsColor: AppDelegate.chargeColor(model.batteryPercent))
                                 : Color.white.opacity(0.85))
        .frame(height: model.geometry.height)
        .frame(width: model.bodySize.width + model.topRadius * 2)
        .opacity(visible ? 1 : 0)
    }

    // MARK: Aiuti

    private func openSpotify() { open(SpotifyMonitor.bundleID) }

    private func open(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(),
                                           completionHandler: nil)
    }

    private func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return "\(s / 60):" + (s % 60 < 10 ? "0" : "") + "\(s % 60)"
    }
}

/// I 5 puntini: fermi e tondi in pausa, si allungano con la musica.
@MainActor
struct DotsView: View {
    let levels: LevelStore
    let playing: Bool
    let awake: Bool
    let color: Color
    @State private var driver = DotsDriver()

    init(levels: LevelStore, playing: Bool, awake: Bool, color: Color) {
        self.levels = levels
        self.playing = playing
        self.awake = awake
        self.color = color
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !awake)) { context in
            let heights = driver.step(now: context.date.timeIntervalSinceReferenceDate,
                                      playing: playing, levels: levels)
            Canvas { ctx, size in
                let dot: CGFloat = 4
                let gap = (size.width - dot * 5) / 4
                for i in 0..<5 {
                    let h = dot + (size.height - dot) * CGFloat(heights[i])
                    let rect = CGRect(x: CGFloat(i) * (dot + gap), y: (size.height - h) / 2,
                                      width: dot, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: dot / 2), with: .color(color))
                }
            }
        }
    }
}

/// Ammorbidisce i livelli: sale di scatto sul colpo, scende morbido.
final class DotsDriver {
    private var values = [Double](repeating: 0, count: 5)
    private var last: Double = 0

    func step(now: Double, playing: Bool, levels: LevelStore) -> [Double] {
        let dt = min(max(now - last, 0), 0.1)
        last = now
        let real = playing ? levels.current() : nil
        for i in 0..<5 {
            var target = 0.0
            if playing {
                if let real { target = Double(real[i]) } else { target = Self.simulated(i, now) }
            }
            let speed = target > values[i] ? 38.0 : 11.0
            values[i] += (target - values[i]) * (1 - exp(-dt * speed))
        }
        return values
    }

    /// Usato solo se l'audio reale non è disponibile (permesso negato o Spotify su un altro dispositivo).
    private static func simulated(_ i: Int, _ t: Double) -> Double {
        let phase = Double(i) * 1.7
        let beat = pow(max(0, sin(t * 6.3 + phase)), 2)
        return 0.15 + 0.5 * beat + 0.25 * abs(sin(t * 3.1 + phase * 2.3))
    }
}

/// Una copia: un clic e torna negli appunti.
@MainActor
struct ClipRow: View {
    let clip: Clip
    let action: () -> Void
    @State private var hovering = false
    @State private var copied = false

    init(clip: Clip, action: @escaping () -> Void) {
        self.clip = clip
        self.action = action
    }

    var body: some View {
        Button {
            action()
            copied = true
            onMain(after: 1.2) { copied = false }
        } label: {
            HStack(spacing: 10) {
                thumbnail.frame(width: 22, height: 22)
                Text(clip.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(copied ? "Copiato" : "Copia")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(copied ? Color.green : Color.white.opacity(0.6))
                    .opacity(hovering || copied ? 1 : 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white.opacity(hovering ? 0.16 : 0.08),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if case .image(let image, _, _) = clip.content {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 4))
        } else {
            Image(systemName: clip.symbol)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
        }
    }
}
