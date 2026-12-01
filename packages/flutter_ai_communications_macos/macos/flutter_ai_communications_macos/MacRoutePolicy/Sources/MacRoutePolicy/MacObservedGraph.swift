import Foundation

/// What the running graph really has, as the catalog reports it.
///
/// Immutable: a new graph (or a graph that lost a device) is a new value.
public struct MacObservedGraph: Equatable, Sendable {
    /// The Echo path the graph reports to the Session. Not part of the catalog.
    public let echoPath: MacVoiceProcessingPolicy.EchoPath?
    /// Core Audio UID of the capture device VoiceProcessingIO is bound to.
    public let voiceProcessingCaptureUID: String?
    /// Core Audio UID of the render device VoiceProcessingIO is bound to.
    public let voiceProcessingRenderUID: String?

    public init(
        echoPath: MacVoiceProcessingPolicy.EchoPath?,
        voiceProcessingCaptureUID: String?,
        voiceProcessingRenderUID: String?
    ) {
        self.echoPath = echoPath
        self.voiceProcessingCaptureUID = voiceProcessingCaptureUID
        self.voiceProcessingRenderUID = voiceProcessingRenderUID
    }

    /// No graph is running.
    public static let idle = MacObservedGraph(
        echoPath: nil,
        voiceProcessingCaptureUID: nil,
        voiceProcessingRenderUID: nil
    )

    /// The graph without the devices that left. A device that left the device
    /// list, or is listed but no longer alive, is no longer bound, even if it
    /// returns under the same UID: the running graph does not rebind by itself.
    /// `presentUIDs` holds the UIDs of the devices that are listed and alive.
    public func droppingDevicesThatLeft(presentUIDs: Set<String>) -> MacObservedGraph {
        MacObservedGraph(
            echoPath: echoPath,
            voiceProcessingCaptureUID: MacVoiceProcessingPolicy.stillBoundDeviceUID(
                voiceProcessingCaptureUID,
                presentUIDs: presentUIDs
            ),
            voiceProcessingRenderUID: MacVoiceProcessingPolicy.stillBoundDeviceUID(
                voiceProcessingRenderUID,
                presentUIDs: presentUIDs
            )
        )
    }

    /// Whether the catalog's Endpoint aec/ns/agc differ from what `previous`
    /// reported, so the catalog must be pushed. Endpoint capabilities follow the
    /// devices VoiceProcessingIO is bound to; the Echo path is not in the catalog.
    public func changesCatalogCapabilities(since previous: MacObservedGraph) -> Bool {
        voiceProcessingCaptureUID != previous.voiceProcessingCaptureUID
            || voiceProcessingRenderUID != previous.voiceProcessingRenderUID
    }
}
