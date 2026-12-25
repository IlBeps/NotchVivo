import AppKit
import SwiftUI

/// Segue i download di Safari e dei browser come Chrome: è lo stesso avanzamento
/// che il Finder disegna sull'icona del file, quindi non serve leggere la cartella.
@MainActor
final class DownloadMonitor {
    private final class Item {
        let progress: Progress
        var best = 0.0
        init(_ progress: Progress) { self.progress = progress }
    }

    var onFinish: (Notice) -> Void = { _ in }

    private let model: NotchModel
    private var token: Any?
    private var items: [ObjectIdentifier: Item] = [:]
    private var timer: Timer?

    static var folder: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    init(model: NotchModel) { self.model = model }

    func start() {
        token = Progress.addSubscriber(forFileURL: Self.folder) { [weak self] progress in
            onMain { [weak self] in self?.began(progress) }
            return { onMain { [weak self] in self?.ended(progress) } }
        }
    }

    private func began(_ progress: Progress) {
        // Tra processi diversi questi dati arrivano solo dentro userInfo.
        let kind = progress.fileOperationKind?.rawValue
            ?? (progress.userInfo[.fileOperationKindKey] as? Progress.FileOperationKind)?.rawValue
            ?? progress.userInfo[.fileOperationKindKey] as? String
        let wanted = [Progress.FileOperationKind.downloading.rawValue, Progress.FileOperationKind.receiving.rawValue]
        if let kind, !wanted.contains(kind) { return }   // copie e scompattazioni del Finder
        items[ObjectIdentifier(progress)] = Item(progress)
        tick()
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            onMain { [weak self] in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard !items.isEmpty else { return }
        guard isOn(.downloads) else {
            if model.download != nil { model.download = nil }
            return
        }
        var sum = 0.0, known = 0
        for item in items.values {
            item.best = max(item.best, min(item.progress.fractionCompleted, 1))
            if !item.progress.isIndeterminate { sum += item.best; known += 1 }
        }
        // -1: in corso, ma il sito non dice quanto è grande il file.
        let value = known == 0 ? -1 : sum / Double(known)
        if model.download != value { model.download = value }
    }

    private func ended(_ progress: Progress) {
        guard let item = items.removeValue(forKey: ObjectIdentifier(progress)) else { return }
        let done = max(item.best, progress.fractionCompleted)
        let complete = !progress.isCancelled && (progress.isFinished || progress.isIndeterminate || done > 0.97)
        if items.isEmpty {
            timer?.invalidate()
            timer = nil
            model.download = nil
        } else {
            tick()
        }
        if complete && isOn(.downloads) { onFinish(Self.notice(file: Self.fileName(progress))) }
    }

    private static func fileName(_ progress: Progress) -> String? {
        let url = progress.fileURL
            ?? progress.userInfo[.fileURLKey] as? URL
            ?? (progress.userInfo[.fileURLKey] as? String).flatMap { URL(string: $0) }
        guard var name = url?.lastPathComponent else { return nil }
        for ending in [".crdownload", ".download", ".part"] where name.hasSuffix(ending) {
            name = String(name.dropLast(ending.count))
        }
        // Chrome usa un nome provvisorio fino all'ultimo momento.
        for temporary in ["Unconfirmed ", "Non confermato "] where name.hasPrefix(temporary) { return nil }
        return name
    }

    static func notice(file: String?) -> Notice {
        Notice(symbol: "arrow.down.circle.fill", title: file ?? "Download completato",
               subtitle: file == nil ? "Clicca per aprire la cartella" : "Scaricato · clicca per aprire la cartella",
               detail: nil, color: downloadColor, action: .downloads)
    }
}

let downloadColor = Color(red: 0.30, green: 0.68, blue: 1.0)
