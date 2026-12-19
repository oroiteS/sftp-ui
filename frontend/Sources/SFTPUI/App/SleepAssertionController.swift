import Foundation
import Observation

/// Owns a single system idle-sleep assertion while the transfer queue is active.
@MainActor
@Observable
public final class SleepAssertionController {
    private let begin: () -> NSObjectProtocol
    private let end: (NSObjectProtocol) -> Void
    private var token: NSObjectProtocol?

    public var isPreventingSleep: Bool { token != nil }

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
        if shouldPreventSleep { token = begin() } else { release() }
    }

    /// Ends the activity, if any, without preventing idle display sleep.
    public func release() {
        guard let token else { return }
        self.token = nil
        end(token)
    }

    /// Release any remaining system activity when the controller is destroyed.
    isolated deinit { release() }
}
