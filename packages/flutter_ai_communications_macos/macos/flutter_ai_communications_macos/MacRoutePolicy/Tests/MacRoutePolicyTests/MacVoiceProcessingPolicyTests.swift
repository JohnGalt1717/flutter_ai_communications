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

@Test func onlyAnOpenEchoPathWithNoiseCancellingOnGetsTheRenderGate() {
    #expect(
        MacVoiceProcessingPolicy.gateMode(noiseCancelling: true, echoPath: .open) == "render"
    )
    #expect(
        MacVoiceProcessingPolicy.gateMode(noiseCancelling: true, echoPath: .cancelled) == "none"
    )
    #expect(MacVoiceProcessingPolicy.gateMode(noiseCancelling: true, echoPath: nil) == "none")
}

@Test func noiseCancellingOffNeverGetsTheRenderGate() {
    #expect(
        MacVoiceProcessingPolicy.gateMode(noiseCancelling: false, echoPath: .open) == "none"
    )
}

@Test func anEndpointOnTheDeviceVoiceProcessingIsBoundToReportsAecNsAndAgc() {
    #expect(
        MacVoiceProcessingPolicy.observedProcessing(
            deviceUID: "AA-BB-CC:input",
            voiceProcessingDeviceUID: "AA-BB-CC:input"
        ) == MacVoiceProcessingPolicy.Processing(aec: true, ns: true, agc: true)
    )
}

@Test func anEndpointOnAnyOtherDeviceReportsNoProcessing() {
    #expect(
        MacVoiceProcessingPolicy.observedProcessing(
            deviceUID: "AppleUSBAudioEngine:BRIO:1",
            voiceProcessingDeviceUID: "built-in-mic"
        ) == MacVoiceProcessingPolicy.Processing(aec: false, ns: false, agc: false)
    )
}

@Test func anIdleCatalogOrAGraphWithoutVoiceProcessingReportsNoProcessing() {
    #expect(
        MacVoiceProcessingPolicy.observedProcessing(
            deviceUID: "AA-BB-CC:input",
            voiceProcessingDeviceUID: nil
        ) == MacVoiceProcessingPolicy.Processing(aec: false, ns: false, agc: false)
    )
}

@Test func anAirPodsMicWithBuiltInSpeakersIsNeitherBoundNorReportedAsProcessing() {
    let bound = enable(capturePairId: "AA-BB-CC", renderPairId: "built-in")
    #expect(bound == false)
    #expect(
        MacVoiceProcessingPolicy.observedProcessing(
            deviceUID: "AA-BB-CC:input",
            voiceProcessingDeviceUID: bound ? "AA-BB-CC:input" : nil
        ) == MacVoiceProcessingPolicy.Processing(aec: false, ns: false, agc: false)
    )
}

@Test func aBoundDeviceThatLeftTheDeviceListIsNoLongerBound() {
    #expect(
        MacVoiceProcessingPolicy.stillBoundDeviceUID(
            "AA-BB-CC:input",
            presentUIDs: ["built-in-mic", "AA-BB-CC:input"]
        ) == "AA-BB-CC:input"
    )
    #expect(
        MacVoiceProcessingPolicy.stillBoundDeviceUID(
            "AA-BB-CC:input",
            presentUIDs: ["built-in-mic"]
        ) == nil
    )
    #expect(MacVoiceProcessingPolicy.stillBoundDeviceUID(nil, presentUIDs: ["x"]) == nil)
}

@Test func builtInTransportIsTheBuiltInPair() {
    #expect(
        MacVoiceProcessingPolicy.pairIdentity(
            uid: "BuiltInMicrophoneDevice",
            transport: "bltn",
            relatedUIDs: { [] }
        ) == "built-in"
    )
}

@Test func aPcieInterfaceIsNotTheBuiltInPair() {
    let pcie = MacVoiceProcessingPolicy.pairIdentity(
        uid: "AppleHDAEngineInput:RME",
        transport: "pci ",
        relatedUIDs: { [] }
    )
    let builtIn = MacVoiceProcessingPolicy.pairIdentity(
        uid: "BuiltInSpeakerDevice",
        transport: "bltn",
        relatedUIDs: { [] }
    )
    #expect(pcie != "built-in")
    #expect(pcie != builtIn)
    #expect(enable(capturePairId: pcie, renderPairId: builtIn) == false)
}

@Test func bluetoothInputAndOutputShareThePairWithoutTheirSuffix() {
    #expect(
        MacVoiceProcessingPolicy.pairIdentity(
            uid: "AA-BB-CC:input",
            transport: "blue",
            relatedUIDs: { [] }
        ) == "AA-BB-CC"
    )
    #expect(
        MacVoiceProcessingPolicy.pairIdentity(
            uid: "AA-BB-CC:output",
            transport: "blea",
            relatedUIDs: { [] }
        ) == "AA-BB-CC"
    )
}

@Test func otherDevicesPairByTheirSortedRelatedDeviceClique() {
    #expect(
        MacVoiceProcessingPolicy.pairIdentity(
            uid: "usb-b",
            transport: "usb ",
            relatedUIDs: { ["usb-a"] }
        ) == "usb-a|usb-b"
    )
}
