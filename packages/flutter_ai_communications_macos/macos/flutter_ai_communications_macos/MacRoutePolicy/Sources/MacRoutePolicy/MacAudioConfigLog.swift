/// The `fac.audio config` line logged after every graph start.
///
/// Same `fac.audio ...` key=value style as the other NSLog lines. Ids and
/// rates only, never audio.
public enum MacAudioConfigLog {
    public static func line(
        noiseCancelling: Bool,
        voiceProcessingEnabled: Bool,
        echoPath: MacVoiceProcessingPolicy.EchoPath?,
        selectedCaptureId: String?,
        boundCaptureId: String?,
        selectedRenderId: String?,
        boundRenderId: String?,
        captureRate: Double,
        renderRate: Double,
        edgeRate: Double
    ) -> String {
        let processing = MacVoiceProcessingPolicy.processing(
            voiceProcessingEnabled: voiceProcessingEnabled
        )
        let fields: [(String, String)] = [
            ("nc", flag(noiseCancelling)),
            ("vp", flag(voiceProcessingEnabled)),
            ("aec", flag(processing.aec)),
            ("ns", flag(processing.ns)),
            ("agc", flag(processing.agc)),
            ("echo", echoPath?.rawValue ?? "none"),
            ("gate", MacVoiceProcessingPolicy.gateMode(
                noiseCancelling: noiseCancelling,
                echoPath: echoPath
            )),
            ("capture", "\(selectedCaptureId ?? "")/\(boundCaptureId ?? "")"),
            ("render", "\(selectedRenderId ?? "")/\(boundRenderId ?? "")"),
            ("captureRate", rate(captureRate)),
            ("renderRate", rate(renderRate)),
            ("edgeRate", rate(edgeRate)),
        ]
        let body = fields.map { "\($0.0)=\($0.1)" }.joined(separator: " ")
        return "fac.audio config \(body)"
    }

    private static func flag(_ value: Bool) -> String {
        value ? "1" : "0"
    }

    private static func rate(_ value: Double) -> String {
        String(Int(value.rounded()))
    }
}
