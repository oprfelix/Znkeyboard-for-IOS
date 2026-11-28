import Foundation

/// Shift state shared by the keyboard view and the deterministic core checks.
public struct ShiftStateMachine: Sendable, Equatable {
    public enum Mode: Sendable, Equatable {
        case off
        case oneShot
        case locked
    }

    public private(set) var mode: Mode = .off

    private let doubleTapInterval: TimeInterval
    private var lastCompletedTapAt: TimeInterval?

    public init(doubleTapInterval: TimeInterval = 0.30) {
        self.doubleTapInterval = max(0, doubleTapInterval)
    }

    /// A completed, non-overlapping Shift press. Times use one monotonic clock.
    public mutating func shiftTapped(beganAt: TimeInterval, endedAt: TimeInterval) {
        switch mode {
        case .off:
            mode = .oneShot
            lastCompletedTapAt = endedAt
        case .oneShot:
            if let lastCompletedTapAt,
               beganAt >= lastCompletedTapAt,
               beganAt - lastCompletedTapAt <= doubleTapInterval {
                mode = .locked
                self.lastCompletedTapAt = nil
            } else {
                // A late or overlapping press is a fresh single tap, never a lock.
                mode = .oneShot
                lastCompletedTapAt = endedAt
            }
        case .locked:
            mode = .off
            lastCompletedTapAt = nil
        }
    }

    /// Cancellation is not a Shift tap and leaves the last successful tap untouched.
    public mutating func shiftCancelled() {}

    /// Sentence capitalization may set a one-shot state, but cannot override a manual lock.
    public mutating func setAutomaticShift(_ enabled: Bool) {
        guard mode != .locked else { return }
        mode = enabled ? .oneShot : .off
        lastCompletedTapAt = nil
    }

    /// A typed letter consumes temporary shift but leaves Caps Lock active.
    @discardableResult
    public mutating func consumeLetter() -> Bool {
        guard mode == .oneShot else { return false }
        mode = .off
        lastCompletedTapAt = nil
        return true
    }

    public mutating func reset() {
        mode = .off
        lastCompletedTapAt = nil
    }
}
