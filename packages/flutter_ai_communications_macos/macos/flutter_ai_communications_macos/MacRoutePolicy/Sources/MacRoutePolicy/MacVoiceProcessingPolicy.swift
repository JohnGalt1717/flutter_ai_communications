/// Voice-processing and Echo path policy for the macOS adapter.
///
/// VoiceProcessingIO is the only echo cancellation the adapter has. It runs
/// only when capture and render are the same hardware Pair (built-in, one
/// Bluetooth or USB headset). A mismatched pair, such as a USB webcam
/// microphone with separate speakers, does not get it: the Fieldist macOS
/// engine records that a bind on a mismatched input and output can succeed
/// while the input callback stays silent, and a mic-only USB composite (BRIO)
/// resets its UVC function under VoiceProcessingIO. Nothing here proves
/// VoiceProcessingIO on a mismatched pair, so it is not enabled and not
/// claimed. That route is an open Echo path and the Session applies its
/// Render gate.
public enum MacVoiceProcessingPolicy {
    /// The Echo path the native graph reports to the Session. A graph with no
    /// duplex route reports none.
    public enum EchoPath: String, Equatable, Sendable {
        case cancelled
        case open
    }

    /// Processing VoiceProcessingIO brings with it. All three or none.
    public struct Processing: Equatable, Sendable {
        public let aec: Bool
        public let ns: Bool
        public let agc: Bool
    }

    /// Pair identities come from `pairIdentity` hardware metadata, never from
    /// display names. A missing identity (device not resolved) never matches.
    public static func shouldEnableVoiceProcessing(
        noiseCancelling: Bool,
        wantsCapture: Bool,
        wantsPlayback: Bool,
        capturePairId: String?,
        renderPairId: String?
    ) -> Bool {
        guard noiseCancelling, wantsCapture, wantsPlayback else { return false }
        guard let capturePairId, let renderPairId else { return false }
        return capturePairId == renderPairId
    }

    /// What the graph really has after VoiceProcessingIO was tried. Capture-only
    /// and playback-only graphs have no render to hear, so they report none.
    public static func echoPath(
        voiceProcessingEnabled: Bool,
        wantsCapture: Bool,
        wantsPlayback: Bool
    ) -> EchoPath? {
        guard wantsCapture, wantsPlayback else { return nil }
        return voiceProcessingEnabled ? .cancelled : .open
    }

    public static func processing(voiceProcessingEnabled: Bool) -> Processing {
        Processing(
            aec: voiceProcessingEnabled,
            ns: voiceProcessingEnabled,
            agc: voiceProcessingEnabled
        )
    }

    /// An Endpoint can take part in an echo-cancelled route only when its Pair
    /// has both a capture and a render side. A mic-only or speaker-only Pair
    /// can never be a same-device route.
    public static func processingCapability(
        pairHasCapture: Bool,
        pairHasRender: Bool
    ) -> Processing {
        processing(voiceProcessingEnabled: pairHasCapture && pairHasRender)
    }

    /// Who protects capture from render. The Session applies the Render gate on
    /// an open Echo path.
    public static func gateMode(echoPath: EchoPath?) -> String {
        echoPath == .open ? "render" : "none"
    }
}
