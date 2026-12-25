import AppKit

/// Porta una finestra sopra la schermata di blocco.
/// Apple non offre un modo ufficiale: usa funzioni private di SkyLight, cercate all'avvio.
/// Se un aggiornamento di macOS le toglie, l'app continua a funzionare e l'effetto torna allo sblocco.
@MainActor
final class LockScreenSpace {
    static let shared = LockScreenSpace()

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias CreateSpace = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias SetLevel = @convention(c) (Int32, Int32, Int32) -> Int32
    private typealias ShowSpaces = @convention(c) (Int32, CFArray) -> Int32
    private typealias AddWindows = @convention(c) (Int32, Int32, CFArray, Int32) -> Int32

    private var connection: Int32 = 0
    private var space: Int32 = 0
    private var addWindows: AddWindows?

    var isAvailable: Bool { space != 0 && addWindows != nil }

    private init() {
        guard let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
              let main = dlsym(lib, "SLSMainConnectionID"),
              let create = dlsym(lib, "SLSSpaceCreate"),
              let level = dlsym(lib, "SLSSpaceSetAbsoluteLevel"),
              let show = dlsym(lib, "SLSShowSpaces"),
              let add = dlsym(lib, "SLSSpaceAddWindowsAndRemoveFromSpaces") else { return }
        connection = unsafeBitCast(main, to: MainConnection.self)()
        space = unsafeBitCast(create, to: CreateSpace.self)(connection, 1, 0)
        guard space != 0 else { return }
        // La schermata di blocco sta a 300: 400 è appena sopra.
        _ = unsafeBitCast(level, to: SetLevel.self)(connection, space, 400)
        _ = unsafeBitCast(show, to: ShowSpaces.self)(connection, [NSNumber(value: space)] as CFArray)
        addWindows = unsafeBitCast(add, to: AddWindows.self)
    }

    func raise(_ window: NSWindow) {
        guard isAvailable, window.windowNumber > 0 else { return }
        _ = addWindows?(connection, space, [NSNumber(value: window.windowNumber)] as CFArray, 7)
    }
}
