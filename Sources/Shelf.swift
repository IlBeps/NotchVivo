import AppKit
import SwiftUI

/// Un file appoggiato nel notch.
struct ShelfItem: Identifiable, Equatable {
    let id = UUID()
    let url: URL

    var name: String { url.lastPathComponent }
    var exists: Bool { FileManager.default.fileExists(atPath: url.path) }
}

/// I file appoggiati nel notch. L'originale resta dov'è: qui si ricorda solo dove si trova.
@MainActor
final class Shelf {
    private let model: NotchModel
    private let queue = OperationQueue()

    init(model: NotchModel) { self.model = model }

    /// Qui finiscono solo le cose che non sono ancora file, come un'immagine presa da una pagina web.
    private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        return base.appendingPathComponent("NotchVivo", isDirectory: true)
            .appendingPathComponent("File", isDirectory: true)
    }

    func start() {
        let paths = UserDefaults.standard.stringArray(forKey: "shelf") ?? []
        model.shelf = paths.map { ShelfItem(url: URL(fileURLWithPath: $0)) }
        tidy()
    }

    /// Accetta ciò che è stato lasciato sul notch.
    func take(from board: NSPasteboard) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            add(urls)
            return true
        }
        guard let promises = board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)
                as? [NSFilePromiseReceiver], !promises.isEmpty else { return false }
        let destination = Self.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return false
        }
        for promise in promises {
            promise.receivePromisedFiles(atDestination: destination, options: [:],
                                         operationQueue: queue) { [weak self] url, error in
                let arrived = error == nil
                onMain { [weak self] in
                    if arrived { self?.add([url]) }
                }
            }
        }
        return true
    }

    private func add(_ urls: [URL]) {
        let known = Set(model.shelf.map(\.url.path))
        model.shelf += urls.filter { !known.contains($0.path) }.map { ShelfItem(url: $0) }
        save()
    }

    /// Toglie dal notch. Il file non viene cancellato.
    func remove(_ urls: [URL]) {
        let paths = Set(urls.map(\.path))
        model.shelf.removeAll { paths.contains($0.url.path) }
        save()
    }

    private func save() {
        UserDefaults.standard.set(model.shelf.map(\.url.path), forKey: "shelf")
    }

    /// All'avvio mette nel Cestino le copie che non servono più.
    private func tidy() {
        let used = model.shelf.map(\.url.path)
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.folder,
                                                                    includingPropertiesForKeys: nil)) ?? []
        for folder in folders where !used.contains(where: { $0.hasPrefix(folder.path + "/") }) {
            try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        }
    }
}

/// Segue un file mentre lo porti fuori dal notch.
@MainActor
final class ShelfDragSource: NSObject, NSDraggingSource {
    static let shared = ShelfDragSource()

    private(set) var isDragging = false
    private var urls: [URL] = []
    var onTaken: ([URL]) -> Void = { _ in }

    func begin(_ urls: [URL], from view: NSView, event: NSEvent) {
        let present = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !present.isEmpty else { NSSound.beep(); return }
        let point = view.convert(event.locationInWindow, from: nil)
        let items = present.enumerated().map { index, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let shift = CGFloat(min(index, 4)) * 5
            item.setDraggingFrame(NSRect(x: point.x - 24 + shift, y: point.y - 24 - shift, width: 48, height: 48),
                                  contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        self.urls = present
        isDragging = true
        view.beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .move, .link, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                         operation: NSDragOperation) {
        isDragging = false
        // Se nessuno lo ha accettato, resta nel notch.
        if !operation.isEmpty { onTaken(urls) }
        urls = []
    }
}

/// Parte trascinabile: SwiftUI da solo non dice se il file è stato davvero consegnato.
struct ShelfDragArea: NSViewRepresentable {
    let urls: [URL]

    func makeNSView(context: Context) -> ShelfDragView {
        let view = ShelfDragView()
        view.urls = urls
        return view
    }

    func updateNSView(_ view: ShelfDragView, context: Context) { view.urls = urls }
}

final class ShelfDragView: NSView {
    var urls: [URL] = []
    private var press: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        press = event
        // Doppio clic: apre il file.
        if event.clickCount == 2, urls.count == 1, let url = urls.first { NSWorkspace.shared.open(url) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = press else { return }
        let dx = event.locationInWindow.x - start.locationInWindow.x
        let dy = event.locationInWindow.y - start.locationInWindow.y
        guard dx * dx + dy * dy > 9 else { return }
        press = nil
        ShelfDragSource.shared.begin(urls, from: self, event: start)
    }

    override func mouseUp(with event: NSEvent) { press = nil }
}

/// Riceve i file lasciati sul notch.
final class DropContainer: NSView {
    var isInside: () -> Bool = { false }
    var onTarget: (Bool) -> Void = { _ in }
    var onDrop: (NSPasteboard) -> Bool = { _ in false }
    private var targeted = false

    static let types: [NSPasteboard.PasteboardType] =
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(Self.types)
    }

    required init?(coder: NSCoder) { fatalError("non usato") }

    private var pinned: NSView?

    /// Il contenuto tiene sempre la stessa misura, in alto al centro, qualunque sia quella della finestra.
    func pin(_ view: NSView, size: CGSize) {
        view.autoresizingMask = []
        view.setFrameSize(size)
        addSubview(view)
        pinned = view
        centerPinned()
    }

    // A mano: con i margini automatici, un contenuto più largo della finestra finisce di lato.
    override func resizeSubviews(withOldSize oldSize: NSSize) { centerPinned() }

    private func centerPinned() {
        guard let pinned else { return }
        pinned.setFrameOrigin(NSPoint(x: bounds.midX - pinned.frame.width / 2,
                                      y: bounds.maxY - pinned.frame.height))
    }

    private func target(_ on: Bool) {
        guard targeted != on else { return }
        targeted = on
        onTarget(on)
    }

    private func operation(_ sender: NSDraggingInfo) -> NSDragOperation {
        // Un file appena preso da qui non va rimesso dentro.
        let ok = isOn(.shelf) && !ShelfDragSource.shared.isDragging && isInside()
        target(ok)
        guard ok else { return [] }
        let allowed = sender.draggingSourceOperationMask
        if allowed.contains(.copy) { return .copy }
        if allowed.contains(.generic) { return .generic }
        return allowed.contains(.link) ? .link : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { operation(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { target(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { target(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { onDrop(sender.draggingPasteboard) }
}

/// Un file nella schermata: si trascina fuori, si apre col doppio clic, si toglie con la ×.
@MainActor
struct ShelfTile: View {
    let title: String
    let urls: [URL]
    let icon: NSImage?
    let missing: Bool
    let onRemove: (() -> Void)?
    @State private var hovering = false

    init(title: String, urls: [URL], icon: NSImage?, missing: Bool, onRemove: (() -> Void)?) {
        self.title = title
        self.urls = urls
        self.icon = icon
        self.missing = missing
        self.onRemove = onRemove
    }

    var body: some View {
        VStack(spacing: 5) {
            if let icon {
                Image(nsImage: icon).resizable().frame(width: 42, height: 42)
            } else {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 42, height: 42)
            }
            Text(missing ? "Non trovato" : title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: 66)
        }
        .opacity(missing ? 0.45 : 1)
        .frame(width: 76, height: NotchModel.shelfHeight)
        .background(Color.white.opacity(hovering ? 0.16 : 0.07),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay { ShelfDragArea(urls: urls) }
        .overlay(alignment: .topTrailing) {
            if let onRemove, hovering {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.9), .black.opacity(0.6))
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Togli dal notch (il file resta dov'è)")
            }
        }
        .onHover { hovering = $0 }
        .help(title)
    }
}
