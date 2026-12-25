import AppKit
import SwiftUI

/// Un effetto da provare senza aspettare che succeda davvero.
struct TestAction: Identifiable {
    let title: String
    let run: @MainActor () -> Void
    var id: String { title }
}

struct TestGroup: Identifiable {
    let title: String
    let actions: [TestAction]
    var id: String { title }
}

@MainActor
struct TestsView: View {
    let groups: [TestGroup]

    var body: some View {
        Form {
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.actions) { action in
                        HStack {
                            Text(action.title)
                            Spacer()
                            Button("Prova") { action.run() }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 400, height: 560)
    }
}

/// Una finestra e non un sottomenu: resta aperta tra una prova e l'altra,
/// e il menu ✨ scorre senza saltare righe.
@MainActor
final class TestsWindow {
    private var window: NSWindow?

    func show(_ groups: [TestGroup]) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 560),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Prove di NotchVivo"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: TestsView(groups: groups))
            w.center()
            window = w
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}
