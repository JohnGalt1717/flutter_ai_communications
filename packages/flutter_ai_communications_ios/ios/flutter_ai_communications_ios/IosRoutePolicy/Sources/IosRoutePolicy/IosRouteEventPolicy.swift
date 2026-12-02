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
    /// A route whose render is already the speaker never re-asserts.
    ///
    /// Only the render side is compared. With the speaker wanted and a
    /// Bluetooth microphone selected, the speaker override moves the input to
    /// the built-in microphone, so capture can never match; comparing capture
    /// would re-assert on every route event for as long as the Session runs.
    public static func shouldReassertSpeaker(
        reason: IosRouteChangeReason,
        running: Bool,
        desiredRenderId: String?,
        observedRenderId: String?
    ) -> Bool {
        guard running,
            wantsSpeaker(renderId: desiredRenderId),
            observedRenderId != speakerRenderId
        else { return false }
        switch reason {
        case .override, .noSuitableRouteForCategory:
            return false
        case .unknown, .newDeviceAvailable, .oldDeviceUnavailable, .categoryChange,
            .wakeFromSleep, .routeConfigurationChange:
            return true
        }
    }

    /// The catalog id the adapter observes when the speaker is the output.
    static let speakerRenderId = "speaker-out"

    /// The speaker is wanted when the selected render is the built-in speaker
    /// (`speakerphone-out` is the older spelling of the same Endpoint).
    public static func wantsSpeaker(renderId: String?) -> Bool {
        renderId == speakerRenderId || renderId == "speakerphone-out"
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
