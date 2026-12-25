import AppKit
import EventKit
import SwiftUI

/// Apre il notch quando scatta un avviso impostato in Calendario.
@MainActor
final class CalendarMonitor {
    var onAlert: (Notice) -> Void = { _ in }

    private let store = EKEventStore()
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var lastCheck = Date()
    private var shown = Set<String>()
    private var reloadToken = 0

    private var asked = false

    func start() {
        guard !asked else { return }
        asked = true
        store.requestFullAccessToEvents { [weak self] granted, _ in
            onMain { [weak self] in
                if granted { self?.begin() }
            }
        }
    }

    private func begin() {
        store.reset()   // rilegge i calendari con il permesso appena dato
        observer = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: nil) { [weak self] _ in
            onMain { [weak self] in self?.reloadSoon() }
        }
        check()
    }

    /// Le modifiche arrivano a raffica: ne basta una lettura.
    private func reloadSoon() {
        reloadToken += 1
        let token = reloadToken
        onMain(after: 1) { [weak self] in
            guard let self, self.reloadToken == token else { return }
            self.check()
        }
    }

    private func check() {
        let now = Date()
        let events = store.events(matching: store.predicateForEvents(
            withStart: now.addingTimeInterval(-86400), end: now.addingTimeInterval(31 * 86400), calendars: nil))
        var next = now.addingTimeInterval(1800)

        for event in events {
            guard let start = event.startDate, let end = event.endDate else { continue }
            for alarm in event.alarms ?? [] where alarm.proximity == .none {
                let fire = alarm.absoluteDate ?? start.addingTimeInterval(alarm.relativeOffset)
                if fire > now {
                    next = min(next, fire)
                } else if fire > lastCheck && end > now {
                    let key = "\(event.eventIdentifier ?? "")|\(fire.timeIntervalSince1970)"
                    guard shown.insert(key).inserted else { continue }
                    onAlert(Self.notice(title: event.title ?? "Evento", start: start, end: end,
                                        allDay: event.isAllDay, place: event.location,
                                        color: event.calendar?.color ?? .systemRed))
                }
            }
        }
        lastCheck = now

        timer?.invalidate()
        let t = Timer(fire: next.addingTimeInterval(0.1), interval: 0, repeats: false) { [weak self] _ in
            onMain { [weak self] in self?.check() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Dopo lo stop del Mac i timer possono arrivare tardi: si ricontrolla al risveglio.
    func wokeUp() {
        if timer != nil { check() }
    }

    static func notice(title: String, start: Date, end: Date, allDay: Bool,
                       place: String?, color: NSColor) -> Notice {
        let f = DateFormatter()
        f.locale = Locale(identifier: "it_IT")
        let sameDay = Calendar.current.isDateInToday(start)
        f.dateFormat = "EEEE d MMMM"
        let day = f.string(from: start)
        f.dateFormat = "HH:mm"
        let hours = "\(f.string(from: start)) – \(f.string(from: end))"

        let when: String
        if allDay {
            when = sameDay ? "Oggi, tutto il giorno" : "\(day), tutto il giorno"
        } else {
            let minutes = Int((start.timeIntervalSinceNow / 60).rounded())
            let countdown: String
            if minutes < -1 {
                countdown = "Già iniziato"
            } else if minutes < 1 {
                countdown = "Adesso"
            } else if minutes < 60 {
                countdown = "Tra \(minutes) min"
            } else if sameDay {
                let rest = minutes % 60
                countdown = "Tra \(minutes / 60) h" + (rest > 0 ? " \(rest) min" : "")
            } else {
                countdown = Calendar.current.isDateInTomorrow(start) ? "Domani" : day
            }
            when = "\(countdown) · \(hours)"
        }
        let firstLine = place?.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces)
        return Notice(symbol: "calendar", title: title, subtitle: when,
                      detail: (firstLine ?? "").isEmpty ? nil : firstLine,
                      color: Color(nsColor: color), action: .calendar)
    }
}
