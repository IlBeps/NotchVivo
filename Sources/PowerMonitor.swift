import Foundation
import IOKit.ps

struct PowerState: Equatable {
    var percent: Int
    var plugged: Bool
}

/// Avvisa quando cambia la batteria o si collega/scollega il caricatore.
@MainActor
final class PowerMonitor {
    var onChange: (PowerState, _ plugChanged: Bool) -> Void = { _, _ in }
    private var last: PowerState?
    private var source: CFRunLoopSource?

    func start() {
        refresh()
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            onMain { monitor.refresh() }
        }, context)?.takeRetainedValue()
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, CFRunLoopMode.commonModes)
        }
    }

    private func refresh() {
        guard let state = Self.read(), state != last else { return }
        let plugChanged = last != nil && last?.plugged != state.plugged
        last = state
        onChange(state, plugChanged)
    }

    private static func read() -> PowerState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for item in list {
            guard let d = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = d[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            return PowerState(percent: Int((Double(current) / Double(maximum) * 100).rounded()),
                              plugged: d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }
}
