import AppKit
import SwiftUI

enum NotchLevel {
    /// Sopra la barra dei menu.
    static let notch = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
    static let effects = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
}

/// Pannello trasparente che non ruba mai il focus alle altre app.
final class OverlayPanel: NSPanel {
    init(frame: NSRect, level: NSWindow.Level) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Senza questo, macOS sposterebbe la finestra sotto la barra dei menu.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Finestrella invisibile che riceve i tasti mentre scrivi il tempo del timer.
/// Quando si chiude, la tastiera torna da sola all'app che stavi usando.
final class KeyCatcherPanel: NSPanel {
    var onKey: (EntryKey) -> Void = { _ in }

    init(level: NSWindow.Level) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onKey(.enter)      // Invio, anche quello del tastierino
        case 51: onKey(.delete)
        case 53: onKey(.cancel)         // Esc
        default:
            if let c = event.characters?.first, c.isASCII, let n = c.wholeNumberValue { onKey(.digit(n)) }
        }
    }

    // Hai cliccato altrove: si annulla.
    override func resignKey() {
        super.resignKey()
        onKey(.cancel)
    }
}

/// Accetta il primo clic anche se l'app non è attiva.
final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchWindowController {
    private let model: NotchModel
    private let panel: OverlayPanel
    private var monitors: [Any] = []
    private var exitTimer: Timer?
    private var outsideSince: Date?
    /// Stai trascinando un file da qualche parte sullo schermo.
    private var fileDrag = false
    private let dragBoard = NSPasteboard(name: .drag)
    private var dragCount = 0
    private let keys = KeyCatcherPanel(level: NotchLevel.notch)

    /// Finestra piena solo a notch aperto. A riposo è piccola: anche se trasparente,
    /// macOS deve tenerne conto quando disegna ciò che ci passa vicino, come il menu ✨.
    private static let canvas = CGSize(width: 720, height: 340)
    private static let restingCanvas = CGSize(width: 480, height: 130)
    private var expandedCanvas = false

    init(model: NotchModel, levels: LevelStore, onDrop: @escaping (NSPasteboard) -> Bool) {
        self.model = model
        panel = OverlayPanel(frame: Self.frame(for: model.geometry, size: Self.restingCanvas), level: NotchLevel.notch)
        let host = ClickThroughHostingView(rootView: NotchView(model: model, levels: levels))
        host.safeAreaRegions = []
        host.sizingOptions = []
        let container = DropContainer(frame: NSRect(origin: .zero, size: Self.restingCanvas))
        // Cambia solo quanto ne mostra la finestra: se il contenuto si ridimensionasse con lei,
        // in apertura il notch partirebbe di lato.
        container.pin(host, size: Self.canvas)
        panel.contentView = container
        reposition()
        panel.orderFrontRegardless()
        dragCount = dragBoard.changeCount
        trackMouse()

        container.onDrop = onDrop
        container.isInside = { [weak self] in
            guard let self else { return false }
            return self.hotZone.contains(NSEvent.mouseLocation)
        }
        container.onTarget = { [weak model] on in
            model?.dropTargeted = on
            if on { model?.temporaryPage = .shelf }
        }

        keys.onKey = { [weak model] key in model?.press(key) }
        model.onEntryChange = { [weak self] writing in
            guard let self else { return }
            if writing {
                self.keys.setFrameOrigin(NSPoint(x: self.model.geometry.screenFrame.midX,
                                                 y: self.model.geometry.screenFrame.maxY - 2))
                self.keys.makeKeyAndOrderFront(nil)
            } else {
                self.keys.orderOut(nil)
            }
        }
    }

    func reposition() {
        let size = expandedCanvas ? Self.canvas : Self.restingCanvas
        let frame = Self.frame(for: model.geometry, size: size)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// Il notch è ancorato in alto al centro in entrambe le misure, quindi il cambio non si vede.
    private func setExpandedCanvas(_ on: Bool) {
        guard expandedCanvas != on else { return }
        expandedCanvas = on
        reposition()
    }

    /// Col menu ✨ aperto si smette di seguire il mouse in tutto il sistema:
    /// quegli eventi finirebbero in coda insieme a quelli del menu.
    func setMenuOpen(_ open: Bool) {
        guard model.menuOpen != open else { return }
        model.menuOpen = open
        if open {
            monitors.forEach { NSEvent.removeMonitor($0) }
            monitors.removeAll()
        } else {
            fileDrag = false
            dragCount = dragBoard.changeCount
            trackMouse()
        }
    }

    private static func frame(for g: NotchGeometry, size: CGSize) -> NSRect {
        NSRect(x: g.screenFrame.midX - size.width / 2,
               y: g.screenFrame.maxY - size.height,
               width: size.width, height: size.height)
    }

    // MARK: Passaggio del mouse

    private func trackMouse() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            onMain { [weak self] in self?.mouse(type) }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            onMain { [weak self] in self?.mouse(type) }
            return event
        }) { monitors.append(m) }
    }

    private func mouse(_ type: NSEvent.EventType) {
        switch type {
        case .leftMouseDown:
            dragCount = dragBoard.changeCount
            fileDrag = false
            return
        case .leftMouseUp:
            guard fileDrag else { return }
            fileDrag = false
            // Lascia il tempo di consegnare il file, poi i clic tornano a passare sotto.
            onMain(after: 0.3) { [weak self] in
                guard let self, !self.model.hovering, !self.fileDrag else { return }
                self.panel.ignoresMouseEvents = true
            }
            return
        case .leftMouseDragged:
            if !fileDrag && isOn(.shelf) && !ShelfDragSource.shared.isDragging && dragBoard.changeCount != dragCount {
                fileDrag = (dragBoard.types ?? []).contains { DropContainer.types.contains($0) }
            }
        default:
            break
        }
        mouseMoved()
    }

    /// La zona nera attuale, in coordinate dello schermo.
    private var hotZone: CGRect {
        let g = model.geometry
        let size = model.bodySize
        let slack: CGFloat = model.hovering ? 10 : 0
        return CGRect(x: g.screenFrame.midX - size.width / 2 - slack,
                      y: g.screenFrame.maxY - size.height - slack,
                      width: size.width + slack * 2,
                      height: size.height + slack + 4)   // +4: include il bordo dello schermo
    }

    private func mouseMoved() {
        // Col menu ✨ aperto il notch non deve aprirsi sotto al mouse.
        guard !model.hovering, !model.menuOpen else { return }
        let point = NSEvent.mouseLocation
        // Lontano dal bordo alto non c'è nulla da controllare.
        guard point.y > model.geometry.screenFrame.maxY - 180 else {
            if fileDrag && !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            return
        }
        let inside = hotZone.contains(point)

        // Il pannello riceve il file solo se arriva vicino: altrove non deve intralciare.
        if fileDrag { panel.ignoresMouseEvents = !hotZone.insetBy(dx: -40, dy: -40).contains(point) }
        guard inside else { return }

        if fileDrag {
            // Porti un file: al posto dell'avviso serve la schermata dei file.
            if model.notice != nil { model.dismissNotice() }
            model.temporaryPage = .shelf
        }
        setExpandedCanvas(true)   // prima di aprirsi, così c'è già spazio
        model.hovering = true
        panel.ignoresMouseEvents = false
        outsideSince = nil
        if isOn(.haptic) { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        model.onHoverStart()
        // Finché è aperto controlliamo noi quando il puntatore esce.
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            onMain { [weak self] in self?.checkExit() }
        }
        RunLoop.main.add(timer, forMode: .common)
        exitTimer = timer
    }

    private func checkExit() {
        // Mentre scrivi il tempo il mouse può andare dove vuole.
        guard model.hovering, model.entry == nil else { return }
        if model.scrub != nil {
            // Mentre trascini la barra il notch resta aperto, anche se esci dai bordi.
            guard NSEvent.pressedMouseButtons == 0 else { return }
            model.finishScrub()
        }
        if hotZone.contains(NSEvent.mouseLocation) {
            outsideSince = nil
            return
        }
        guard let since = outsideSince else {
            outsideSince = Date()
            return
        }
        guard Date().timeIntervalSince(since) > 0.15 else { return }
        exitTimer?.invalidate()
        exitTimer = nil
        outsideSince = nil
        model.hoverEnded()
        // Si rimpicciolisce quando l'animazione di chiusura è finita.
        onMain(after: 1) { [weak self] in
            guard let self, !self.model.hovering else { return }
            self.setExpandedCanvas(false)
        }
        panel.ignoresMouseEvents = true
    }
}
