/// Why AVAudioSession posted a route change (`AVAudioSessionRouteChangeReason`).
public enum IosRouteChangeReason: Equatable, Sendable {
    case unknown
    case newDeviceAvailable
    case oldDeviceUnavailable
    case categoryChange
    case override
    case wakeFromSleep
    case noSuitableRouteForCategory
    case routeConfigurationChange

    /// `avRawValue` is the `AVAudioSessionRouteChangeReasonKey` number. A
    /// missing key or a value Apple has not defined is `.unknown`.
    public init(avRawValue: UInt?) {
        switch avRawValue {
        case 1: self = .newDeviceAvailable
        case 2: self = .oldDeviceUnavailable
        case 3: self = .categoryChange
        case 4: self = .override
        case 6: self = .wakeFromSleep
        case 7: self = .noSuitableRouteForCategory
        case 8: self = .routeConfigurationChange
        default: self = .unknown
        }
    }
}

/// What to rebuild after `AVAudioSession.mediaServicesWereResetNotification`
/// (the audio daemon restarted and every audio object of the app is stale,
/// Apple Technical Q&A QA1749).
public enum IosMediaServicesRecovery: Equatable, Sendable {
    /// A Session is running: configure the session and rebuild the engine.
    case rebuildGraph
    /// No Session, but catalog observation holds an active session: activate it again.
    case reactivateObservationSession
    /// Nothing of ours is live.
    case none
}

/// Decisions the iOS adapter makes when AVAudioSession reports an event.
public enum IosRouteEventPolicy {
    /// Whether a route-change event must re-apply the speaker override.
    ///
    /// The OS can move the route off the speaker on its own (VoiceProcessingIO
    /// start, a headset leaving, a category change), and each such move is a
    /// route-change event, so the adapter re-asserts from the event, once, with
    /// no timer. Two cases never re-assert:
    ///
    /// - `.override`: the notification our own `overrideOutputAudioPort` call
    ///   posts. Re-asserting on it calls the override again and loops whenever
    ///   the override cannot make the route match.
    /// - `.noSuitableRouteForCategory`: no override can fix it.
    ///
    /// A route that already matches the desired speaker never re-asserts.
    public static func shouldReassertSpeaker(
        reason: IosRouteChangeReason,
        running: Bool,
        desiresSpeaker: Bool,
        observedMatchesDesired: Bool
    ) -> Bool {
        guard running, desiresSpeaker, !observedMatchesDesired else { return false }
        switch reason {
        case .override, .noSuitableRouteForCategory:
            return false
        case .unknown, .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange,
            .wakeFromSleep, .routeConfigurationChange:
            return true
        }
    }

    public static func mediaServicesRecovery(
        running: Bool,
        observationOwnsSession: Bool
    ) -> IosMediaServicesRecovery {
        if running { return .rebuildGraph }
        if observationOwnsSession { return .reactivateObservationSession }
        return .none
    }
}
