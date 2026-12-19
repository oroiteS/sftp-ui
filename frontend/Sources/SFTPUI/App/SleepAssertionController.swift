import Foundation
import Observation

/// Owns a single system idle-sleep assertion while the transfer queue is active.
@MainActor
@Observable
public final class SleepAssertionController {
    @ObservationIgnored private let begin: () -> NSObjectProtocol
    @ObservationIgnored private nonisolated(unsafe) let end: (NSObjectProtocol) -> Void
    @ObservationIgnored private nonisolated(unsafe) var token: NSObjectProtocol?
    public private(set) var isPreventingSleep: Bool = false

    /// Allows tests to exercise the lifecycle without changing Mac power management.
    public init(
        begin: @escaping () -> NSObjectProtocol = {
            ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .suddenTerminationDisabled, .automaticTerminationDisabled],
                reason: "Active SFTP file transfers"
            )
        },
        end: @escaping (NSObjectProtocol) -> Void = { ProcessInfo.processInfo.endActivity($0) }
    ) {
        self.begin = begin
        self.end = end
    }

    /// Repeated progress events must never create extra activities.
    public func update(shouldPreventSleep: Bool) {
        guard shouldPreventSleep != isPreventingSleep else { return }
        if shouldPreventSleep {
            token = begin()
            isPreventingSleep = true
        } else {
            release()
        }
    }

    /// Ends the activity, if any, without preventing idle display sleep.
    public func release() {
        guard let token else { return }
        self.token = nil
        isPreventingSleep = false
        end(token)
    }

    /// Release any remaining system activity when the controller is destroyed.
    deinit {
        guard let token else { return }
        end(token)
    }
}
