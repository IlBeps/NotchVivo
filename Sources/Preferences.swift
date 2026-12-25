import AppKit
import SwiftUI

/// Tutto ciò che si può accendere e spegnere da ✨ → Personalizza.
@MainActor
final class Preferences: ObservableObject {
    static let shared = Preferences()

    enum Feature: String, CaseIterable, Identifiable {
        case spotify, songTitle, songBorder, lyrics, like, musicRest
        case timer, clipboard, shelf
        case calendar, downloads, sensors
        case chargeWave, chargeBanner, chargeOnLock, batteryPulse
        case darkness, haptic
        case updates

        var id: String { rawValue }

        var title: String {
            switch self {
            case .spotify: return "Spotify"
            case .songTitle: return "Titolo al cambio brano"
            case .songBorder: return "Bordino della canzone"
            case .lyrics: return "Testo sincronizzato"
            case .like: return "Cuore dei Mi piace"
            case .musicRest: return "Restringi quando la musica è ferma"
            case .timer: return "Timer"
            case .clipboard: return "Ultime copie"
            case .shelf: return "File nel notch"
            case .calendar: return "Avvisi del calendario"
            case .downloads: return "Download"
            case .sensors: return "Webcam e microfono"
            case .chargeWave: return "Onda del caricatore"
            case .chargeBanner: return "Percentuale ai lati"
            case .chargeOnLock: return "Anche a Mac bloccato"
            case .batteryPulse: return "Impulso della batteria"
            case .darkness: return "Aspira il buio"
            case .haptic: return "Vibrazione del trackpad"
            case .updates: return "Controlla gli aggiornamenti"
            }
        }

        var detail: String {
            switch self {
            case .spotify: return "Copertina, puntini a ritmo e comandi"
            case .songTitle: return "Il notch si apre un attimo con titolo e artista"
            case .songBorder: return "Si consuma durante il brano"
            case .lyrics: return "Il fumetto accanto ai comandi"
            case .like: return "Il cuore accanto ai comandi"
            case .musicRest: return "In pausa il notch torna piccolo; si riapre appena riparte"
            case .timer: return "La schermata del conto alla rovescia"
            case .clipboard: return "Le ultime 3 cose copiate"
            case .shelf: return "Trascini un file sul notch e lo riprendi dopo"
            case .calendar: return "Il notch si apre quando scatta un avviso"
            case .downloads: return "Bordino azzurro e avviso alla fine"
            case .sensors: return "Puntino verde e puntino giallo"
            case .chargeWave: return "Corre lungo il bordo quando colleghi o scolleghi"
            case .chargeBanner: return "Il notch si apre ai lati con la carica"
            case .chargeOnLock: return "Onda e percentuale sopra la schermata di blocco"
            case .batteryPulse: return "Giallo al 20%, rosso al 10%, verde a carica completa"
            case .darkness: return "All'avvio e quando si riaccende lo schermo"
            case .haptic: return "Un tocco leggero quando entri nel notch"
            case .updates: return "Una volta al giorno, su GitHub; si installa con un clic"
            }
        }
    }

    struct Category: Identifiable {
        let title: String
        let features: [Feature]
        var id: String { title }
    }

    static let groups: [Category] = [
        Category(title: "Musica", features: [.spotify, .songTitle, .songBorder, .lyrics, .like, .musicRest]),
        Category(title: "Schermate", features: [.timer, .clipboard, .shelf]),
        Category(title: "Avvisi", features: [.calendar, .downloads, .sensors]),
        Category(title: "Batteria", features: [.chargeWave, .chargeBanner, .chargeOnLock, .batteryPulse]),
        Category(title: "Effetti", features: [.darkness, .haptic]),
        Category(title: "Aggiornamenti", features: [.updates])
    ]

    /// Si salvano le funzioni spente: quelle nuove partono accese.
    @Published private var off: Set<String>
    /// Secondi di pausa prima che il notch si restringa.
    @Published var restDelay: Int {
        didSet {
            UserDefaults.standard.set(restDelay, forKey: "restDelay")
            onChange(.musicRest)
        }
    }
    var onChange: (Feature) -> Void = { _ in }

    private init() {
        off = Set(UserDefaults.standard.stringArray(forKey: "featuresOff") ?? [])
        restDelay = UserDefaults.standard.object(forKey: "restDelay") as? Int ?? 30
    }

    func isOn(_ feature: Feature) -> Bool { !off.contains(feature.rawValue) }

    func set(_ feature: Feature, _ on: Bool) {
        guard isOn(feature) != on else { return }
        if on { off.remove(feature.rawValue) } else { off.insert(feature.rawValue) }
        UserDefaults.standard.set(off.sorted(), forKey: "featuresOff")
        onChange(feature)
    }

    func binding(_ feature: Feature) -> Binding<Bool> {
        Binding(get: { self.isOn(feature) }, set: { self.set(feature, $0) })
    }
}

/// Scorciatoia per il resto dell'app.
@MainActor
func isOn(_ feature: Preferences.Feature) -> Bool { Preferences.shared.isOn(feature) }

@MainActor
struct PreferencesView: View {
    @ObservedObject var preferences: Preferences

    var body: some View {
        Form {
            ForEach(Preferences.groups) { group in
                Section(group.title) {
                    ForEach(group.features) { feature in
                        row(feature)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 620)
    }

    @ViewBuilder
    private func row(_ feature: Preferences.Feature) -> some View {
        Toggle(isOn: preferences.binding(feature)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title)
                Text(feature.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(!isAvailable(feature))
        if feature == .musicRest && preferences.isOn(.musicRest) && preferences.isOn(.spotify) {
            Picker("Dopo", selection: $preferences.restDelay) {
                Text("10 secondi").tag(10)
                Text("30 secondi").tag(30)
                Text("1 minuto").tag(60)
                Text("5 minuti").tag(300)
            }
        }
    }

    /// Le voci che dipendono da un'altra si disattivano con quella.
    private func isAvailable(_ feature: Preferences.Feature) -> Bool {
        switch feature {
        case .songTitle, .songBorder, .lyrics, .like, .musicRest:
            return preferences.isOn(.spotify)
        case .chargeOnLock:
            return preferences.isOn(.chargeWave) || preferences.isOn(.chargeBanner)
        default:
            return true
        }
    }
}

@MainActor
final class PreferencesWindow {
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 620),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Personalizza NotchVivo"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: PreferencesView(preferences: .shared))
            w.center()
            window = w
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}
