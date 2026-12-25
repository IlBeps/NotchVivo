import AppKit
import MetalKit

/// Finestra a tutto schermo, visibile solo durante gli effetti, disegnata dalla GPU.
@MainActor
final class EffectOverlay: NSObject, MTKViewDelegate {
    enum Kind {
        case suck, plug, unplug

        var duration: Double {
            switch self {
            case .suck: return 1.5
            case .plug: return 1.5
            case .unplug: return 1.35
            }
        }
        /// Istante (0...1) in cui l'effetto tocca il notch.
        var hit: Double {
            switch self {
            case .suck: return 0.86
            case .plug: return 0.68
            case .unplug: return 0
            }
        }
        var index: Float {
            switch self {
            case .suck: return 0
            case .plug: return 1
            case .unplug: return 2
            }
        }
    }

    private let device = MTLCreateSystemDefaultDevice()
    private lazy var commands = device?.makeCommandQueue()
    private lazy var pipeline = makePipeline()
    private var panel: OverlayPanel?
    private var view: MTKView?

    private var kind = Kind.suck
    private var geometry = NotchGeometry(screenFrame: .zero, width: 190, height: 32)
    private var color = SIMD4<Float>(1, 1, 1, 1)
    private var startTime: Double?
    private var onHit: (@MainActor () -> Void)?

    func play(_ kind: Kind, geometry: NotchGeometry, color: NSColor = .white,
              onLockScreen: Bool = false, onHit: @escaping @MainActor () -> Void) {
        guard !wakePanel else { onHit(); return }
        fireHit()   // chiude l'eventuale effetto precedente
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !reduceMotion, let device, pipeline != nil else { onHit(); return }

        self.kind = kind
        self.geometry = geometry
        self.onHit = onHit
        let c = color.usingColorSpace(.sRGB) ?? .white
        self.color = SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), 1)
        startTime = nil

        if raisedPanel || onLockScreen { dropPanel() }
        if panel == nil {
            let p = OverlayPanel(frame: geometry.screenFrame, level: NotchLevel.effects)
            view = attachView(to: p, device: device)
            panel = p
        }
        panel?.setFrame(geometry.screenFrame, display: false)
        panel?.canBecomeVisibleWithoutLogin = onLockScreen
        panel?.orderFrontRegardless()
        if onLockScreen, let panel {
            LockScreenSpace.shared.raise(panel)
            raisedPanel = true
        }
        view?.isPaused = false
    }

    private func attachView(to p: OverlayPanel, device: MTLDevice) -> MTKView {
        let v = MTKView(frame: NSRect(origin: .zero, size: p.frame.size), device: device)
        v.colorPixelFormat = .bgra8Unorm
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        v.layer?.isOpaque = false
        v.enableSetNeedsDisplay = false
        v.isPaused = true
        v.preferredFramesPerSecond = 60
        v.autoresizingMask = [.width, .height]
        v.delegate = self
        p.contentView = v
        return v
    }

    // MARK: Riaccensione dello schermo

    /// Vero da quando lo schermo si spegne a quando il buio è stato aspirato.
    var isWaking: Bool { wakePanel }
    private(set) var isArmed = false
    private var wakePanel = false
    private var raisedPanel = false
    private var wakeRun = 0
    private var framesDrawn = 0

    /// A schermo spento: prepara il nero, così al risveglio è la prima cosa che si vede.
    func armWake(geometry: NotchGeometry) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard !isArmed, !reduceMotion, pipeline != nil else { return }
        finish()
        dropPanel()
        let p = OverlayPanel(frame: geometry.screenFrame, level: NotchLevel.effects)
        p.backgroundColor = .black
        p.canBecomeVisibleWithoutLogin = true
        p.orderFrontRegardless()
        LockScreenSpace.shared.raise(p)
        panel = p
        isArmed = true
        wakePanel = true
    }

    /// Lo schermo si è riacceso: aspira il nero preparato.
    func playWake(geometry: NotchGeometry, onHit: @escaping @MainActor () -> Void) {
        guard isArmed, let p = panel, let device else { return }
        isArmed = false
        kind = .suck
        self.geometry = geometry
        self.onHit = onHit
        startTime = nil
        framesDrawn = 0
        p.setFrame(geometry.screenFrame, display: true)
        let v = attachView(to: p, device: device)
        view = v
        v.isPaused = false
        // Sicurezza: qualunque cosa succeda, il nero non resta sullo schermo.
        wakeRun += 1
        let run = wakeRun
        onMain(after: 4) { [weak self] in
            guard let self, self.wakePanel, !self.isArmed, self.wakeRun == run else { return }
            self.finish()
        }
    }

    private func dropPanel() {
        view?.isPaused = true
        view?.delegate = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        view = nil
        wakePanel = false
        raisedPanel = false
        isArmed = false
    }

    /// Prepara la grafica all'avvio, così il primo effetto non parte a scatti.
    func prepare() {
        _ = commands
        _ = pipeline
    }

    private func fireHit() {
        let action = onHit
        onHit = nil
        action?()
    }

    private func finish() {
        fireHit()
        view?.isPaused = true
        panel?.orderOut(nil)
        if wakePanel || raisedPanel { dropPanel() }   // la finestra sopra il blocco non si riusa
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let begin = startTime ?? now
        startTime = begin
        // Al risveglio si parte già dal nero pieno, tenuto un attimo mentre lo schermo si illumina.
        let elapsed = wakePanel ? 0.11 + max(0, now - begin - 0.11) : now - begin
        let progress = min(elapsed / kind.duration, 1)
        if progress >= kind.hit { fireHit() }

        if let pipeline, let pass = view.currentRenderPassDescriptor,
           let drawable = view.currentDrawable, let buffer = commands?.makeCommandBuffer(),
           let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) {
            let size = geometry.screenFrame.size
            var uniforms: [SIMD4<Float>] = [
                SIMD4(Float(size.width), Float(size.height), Float(elapsed), Float(progress)),
                SIMD4(kind.index, Float(size.width / 2), Float(geometry.width), Float(geometry.height)),
                color
            ]
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.stride * 3, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
            framesDrawn += 1
            if wakePanel && framesDrawn == 3 { panel?.backgroundColor = .clear }
        }
        if progress >= 1 { finish() }
    }

    private func makePipeline() -> MTLRenderPipelineState? {
        guard let device else { return nil }
        do {
            let library = try device.makeLibrary(source: Shaders.header + Shaders.effects + Shaders.entry,
                                                 options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "fullscreen")
            d.fragmentFunction = library.makeFunction(name: "paint")
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try device.makeRenderPipelineState(descriptor: d)
        } catch {
            NSLog("NotchVivo: effetti disattivati, shader non valido: \(error)")
            return nil
        }
    }
}
