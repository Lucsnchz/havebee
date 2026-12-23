import Foundation
import IOKit.ps

/// La corriente de la Mac, y no dejarla dormir mientras los agentes trabajan solos.
@MainActor
final class PowerSource {
    static let shared = PowerSource()
    private var activity: NSObjectProtocol?

    /// Enchufada (una Mac de escritorio, siempre).
    static var isPluggedIn: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return source as String == kIOPMACPowerKey
    }

    /// La pantalla se puede apagar igual. Con la tapa cerrada y sin un monitor, macOS la duerme de todos modos.
    func keepAwake(_ on: Bool) {
        guard on != (activity != nil) else { return }
        if on {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .idleSystemSleepDisabled],
                                                             reason: "Havebee: trabajo de noche")
        } else if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }
}
