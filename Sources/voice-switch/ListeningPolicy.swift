public struct ListeningPolicy {
    private enum Meet {
        case idle, blocked, overridden
    }

    private var meet = Meet.idle
    private var userWantsListening = true
    public var microphoneConnected = false

    public init() {}

    public var shouldListen: Bool { userWantsListening && !microphoneConnected && meet != .blocked }
    public var offersPause: Bool { microphoneConnected ? userWantsListening : shouldListen }

    public mutating func configureMeet(inCall: Bool) {
        if !inCall { meet = .idle }
        else if meet == .idle { meet = .blocked }
    }

    public mutating func toggle(inCall: Bool? = nil) {
        let pausing = offersPause
        if let inCall { configureMeet(inCall: inCall) }
        userWantsListening = !pausing
        if userWantsListening && !microphoneConnected && meet == .blocked { meet = .overridden }
    }

    public mutating func pause() {
        userWantsListening = false
    }
}

public enum HangAction: Equatable { case none, relaunch(count: Int), askUser }

/// What the watchdog does about a main thread that last answered `hungSeconds` ago, after `healthySeconds` of answering.
/// Two relaunches in a row that hang again mean coreaudiod itself is stuck (2026-12-16): a third would hang too, so the
/// user is asked once, and the process that answers again is replaced by a clean one.
public func hangAction(hungSeconds: UInt64, healthySeconds: UInt64, relaunches: Int, asked: Bool) -> HangAction {
    guard hungSeconds >= 20 else { return asked ? .relaunch(count: 0) : .none }
    if asked { return .none }
    let inARow = healthySeconds >= 60 ? 0 : relaunches
    return inARow >= 2 ? .askUser : .relaunch(count: inARow + 1)
}
