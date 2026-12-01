import Testing
@testable import MacRoutePolicy

private func enable(
    noiseCancelling: Bool = true,
    wantsCapture: Bool = true,
    wantsPlayback: Bool = true,
    capturePairId: String?,
    renderPairId: String?
) -> Bool {
    MacVoiceProcessingPolicy.shouldEnableVoiceProcessing(
        noiseCancelling: noiseCancelling,
        wantsCapture: wantsCapture,
        wantsPlayback: wantsPlayback,
        capturePairId: capturePairId,
        renderPairId: renderPairId
    )
}

@Test func builtInMicAndSpeakersShareThePairSoTheyGetVoiceProcessing() {
    #expect(enable(capturePairId: "built-in", renderPairId: "built-in"))
}

@Test func airPodsInputAndOutputShareThePairSoTheyGetVoiceProcessing() {
    #expect(enable(capturePairId: "AA-BB-CC", renderPairId: "AA-BB-CC"))
}

@Test func usbHeadsetInputAndOutputShareThePairSoTheyGetVoiceProcessing() {
    #expect(
        enable(
            capturePairId: "AppleUSBAudioEngine:Jabra:1",
            renderPairId: "AppleUSBAudioEngine:Jabra:1"
        )
    )
}

@Test func webcamMicWithSeparateUsbSpeakersDoesNotGetVoiceProcessing() {
    #expect(
        enable(
            capturePairId: "AppleUSBAudioEngine:BRIO:1",
            renderPairId: "AppleUSBAudioEngine:Speakers:2"
        ) == false
    )
}

@Test func builtInMicWithExternalSpeakersDoesNotGetVoiceProcessing() {
    #expect(
        enable(capturePairId: "built-in", renderPairId: "AppleUSBAudioEngine:Speakers:2")
            == false
    )
}

@Test func airPodsMicWithBuiltInSpeakersDoesNotGetVoiceProcessing() {
    #expect(enable(capturePairId: "AA-BB-CC", renderPairId: "built-in") == false)
}

@Test func unresolvedDevicesNeverMatch() {
    #expect(enable(capturePairId: nil, renderPairId: nil) == false)
    #expect(enable(capturePairId: "built-in", renderPairId: nil) == false)
    #expect(enable(capturePairId: nil, renderPairId: "built-in") == false)
}

@Test func noiseCancellingOffNeverEnablesVoiceProcessing() {
    #expect(
        enable(noiseCancelling: false, capturePairId: "built-in", renderPairId: "built-in")
            == false
    )
}

@Test func captureOnlyAndPlaybackOnlyGraphsDoNotEnableVoiceProcessing() {
    #expect(
        enable(wantsPlayback: false, capturePairId: "built-in", renderPairId: "built-in")
            == false
    )
    #expect(
        enable(wantsCapture: false, capturePairId: "built-in", renderPairId: "built-in")
            == false
    )
}

@Test func voiceProcessingOnIsACancelledEchoPath() {
    #expect(
        MacVoiceProcessingPolicy.echoPath(
            voiceProcessingEnabled: true,
            wantsCapture: true,
            wantsPlayback: true
        ) == .cancelled
    )
}

@Test func voiceProcessingOffOnADuplexGraphIsAnOpenEchoPath() {
    #expect(
        MacVoiceProcessingPolicy.echoPath(
            voiceProcessingEnabled: false,
            wantsCapture: true,
            wantsPlayback: true
        ) == .open
    )
}

@Test func graphsWithoutBothEdgesReportNoEchoPath() {
    #expect(
        MacVoiceProcessingPolicy.echoPath(
            voiceProcessingEnabled: false,
            wantsCapture: true,
            wantsPlayback: false
        ) == nil
    )
    #expect(
        MacVoiceProcessingPolicy.echoPath(
            voiceProcessingEnabled: false,
            wantsCapture: false,
            wantsPlayback: true
        ) == nil
    )
}

@Test func echoPathWireNamesAreTheDartWireNames() {
    #expect(MacVoiceProcessingPolicy.EchoPath.cancelled.rawValue == "cancelled")
    #expect(MacVoiceProcessingPolicy.EchoPath.open.rawValue == "open")
}

@Test func onlyAnOpenEchoPathGetsTheRenderGate() {
    #expect(MacVoiceProcessingPolicy.gateMode(echoPath: .open) == "render")
    #expect(MacVoiceProcessingPolicy.gateMode(echoPath: .cancelled) == "none")
    #expect(MacVoiceProcessingPolicy.gateMode(echoPath: nil) == "none")
}

@Test func aPairWithBothSidesReportsAecNsAndAgc() {
    #expect(
        MacVoiceProcessingPolicy.processingCapability(pairHasCapture: true, pairHasRender: true)
            == MacVoiceProcessingPolicy.Processing(aec: true, ns: true, agc: true)
    )
}

@Test func aMicOnlyPairReportsNoProcessing() {
    #expect(
        MacVoiceProcessingPolicy.processingCapability(pairHasCapture: true, pairHasRender: false)
            == MacVoiceProcessingPolicy.Processing(aec: false, ns: false, agc: false)
    )
}

@Test func aSpeakerOnlyPairReportsNoProcessing() {
    #expect(
        MacVoiceProcessingPolicy.processingCapability(pairHasCapture: false, pairHasRender: true)
            == MacVoiceProcessingPolicy.Processing(aec: false, ns: false, agc: false)
    )
}
