import Foundation

/// Voice-processing and Echo path policy for the macOS adapter.
///
/// VoiceProcessingIO is the only echo cancellation the adapter has. It runs
/// only when capture and render are the same hardware Pair (built-in, one
/// Bluetooth or USB headset). A mismatched pair, such as a USB webcam
/// microphone with separate speakers, does not get it: a bind on a mismatched
/// input and output can succeed while the input callback stays silent, and a
/// mic-only USB composite (BRIO) resets its UVC function under
/// VoiceProcessingIO. Nothing here proves VoiceProcessingIO on a mismatched
/// pair, so it is not enabled and not claimed. That route is an open Echo path
/// and, with Noise cancelling on, the Session applies its Render gate.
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

    /// What an Endpoint really has: VoiceProcessingIO is bound to its device on
    /// the running graph. An Endpoint on a route without VoiceProcessingIO (an
    /// AirPods microphone with built-in speakers), or in an idle catalog,
    /// reports none, so it is never taken for a communications headset.
    public static func observedProcessing(
        deviceUID: String,
        voiceProcessingDeviceUID: String?
    ) -> Processing {
        processing(voiceProcessingEnabled: voiceProcessingDeviceUID == deviceUID)
    }

    /// The device UID VoiceProcessingIO is still bound to. A device that left
    /// the device list is no longer bound, even if it returns under the same
    /// UID: the running graph does not rebind by itself.
    public static func stillBoundDeviceUID(
        _ boundUID: String?,
        presentUIDs: Set<String>
    ) -> String? {
        guard let boundUID, presentUIDs.contains(boundUID) else { return nil }
        return boundUID
    }

    /// Pair key from Core Audio hardware metadata. Only the built-in transport
    /// is the built-in Pair; a PCIe interface is its own device, never the
    /// built-in speakers' Pair. `relatedUIDs` is the Core Audio clique of the
    /// device (`kAudioDevicePropertyRelatedDevices`), read only when needed.
    public static func pairIdentity(
        uid: String,
        transport: String,
        relatedUIDs: () -> Set<String>
    ) -> String {
        let t = transport.lowercased()
        if t.contains("bltn") {
            return "built-in"
        }
        if t.contains("blue") || t.contains("blea") {
            for suffix in [":input", ":output"] where uid.hasSuffix(suffix) {
                return String(uid.dropLast(suffix.count))
            }
            return uid
        }
        return relatedUIDs().union([uid]).sorted().joined(separator: "|")
    }

    /// Who protects capture from render. The Session applies the Render gate on
    /// an open Echo path only while Noise cancelling is on (`EchoGuard.isActive`);
    /// with it off the Session never gates.
    public static func gateMode(noiseCancelling: Bool, echoPath: EchoPath?) -> String {
        noiseCancelling && echoPath == .open ? "render" : "none"
    }
}
