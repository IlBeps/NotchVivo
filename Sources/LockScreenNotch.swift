import AppKit
import SwiftUI

/// Copia del notch per la schermata di blocco: mostra solo la carica.
/// È separata da quello vero, così brani, copie e impegni non si vedono a Mac bloccato.
@MainActor
final class LockScreenNotch {
    private var panel: OverlayPanel?
    private var token = 0

    func show(_ banner: NotchModel.Banner, percent: Int, geometry: NotchGeometry, seconds: Double) {
        close()
        guard LockScreenSpace.shared.isAvailable else { return }
        let model = NotchModel()
        model.geometry = geometry
        model.batteryPercent = percent
        model.isPlugged = banner == .plugged

        let size = CGSize(width: 520, height: 90)
        let p = OverlayPanel(frame: NSRect(x: geometry.screenFrame.midX - size.width / 2,
                                           y: geometry.screenFrame.maxY - size.height,
                                           width: size.width, height: size.height),
                             level: NotchLevel.notch)
        p.canBecomeVisibleWithoutLogin = true
        let host = NSHostingView(rootView: NotchView(model: model, levels: LevelStore()))
        host.safeAreaRegions = []
        host.sizingOptions = []
        p.contentView = host
        p.orderFrontRegardless()
        LockScreenSpace.shared.raise(p)
        panel = p

        token += 1
        let current = token
        onMain(after: 0.05) { model.banner = banner }
        onMain(after: 0.05 + seconds) { model.banner = nil }
        onMain(after: 0.8 + seconds) { [weak self] in
            guard let self, self.token == current else { return }
            self.close()
        }
    }

    func close() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }
}
