import Testing
@testable import MacRoutePolicy

private let headset = MacObservedGraph(
    echoPath: .cancelled,
    voiceProcessingCaptureUID: "headset:input",
    voiceProcessingRenderUID: "headset:output"
)

@Test func aHeadsetThatStaysListedAndAliveStaysBound() {
    let next = headset.droppingDevicesThatLeft(presentUIDs: ["headset:input", "headset:output"])
    #expect(next == headset)
}

@Test func aBoundCaptureThatDiedIsDroppedAndTheRenderStaysBound() {
    // A dead device is listed but not alive, so the caller leaves it out of the present set.
    let next = headset.droppingDevicesThatLeft(presentUIDs: ["headset:output", "built-in"])
    #expect(next.voiceProcessingCaptureUID == nil)
    #expect(next.voiceProcessingRenderUID == "headset:output")
    #expect(next.echoPath == .cancelled)
}

@Test func aDeviceThatReturnsUnderTheSameUIDIsNotBoundAgain() {
    let gone = headset.droppingDevicesThatLeft(presentUIDs: ["built-in"])
    let back = gone.droppingDevicesThatLeft(presentUIDs: ["headset:input", "headset:output"])
    #expect(back.voiceProcessingCaptureUID == nil)
    #expect(back.voiceProcessingRenderUID == nil)
}

@Test func droppingDevicesLeavesTheOriginalGraphUnchanged() {
    _ = headset.droppingDevicesThatLeft(presentUIDs: [])
    #expect(headset.voiceProcessingCaptureUID == "headset:input")
    #expect(headset.voiceProcessingRenderUID == "headset:output")
}

@Test func aGraphThatEndedChangesTheCatalogCapabilities() {
    #expect(MacObservedGraph.idle.changesCatalogCapabilities(since: headset))
}

@Test func aGraphThatBoundVoiceProcessingChangesTheCatalogCapabilities() {
    #expect(headset.changesCatalogCapabilities(since: .idle))
}

@Test func aGraphThatMovedVoiceProcessingToAnotherDeviceChangesTheCatalogCapabilities() {
    let moved = MacObservedGraph(
        echoPath: .cancelled,
        voiceProcessingCaptureUID: "built-in:input",
        voiceProcessingRenderUID: "built-in:output"
    )
    #expect(moved.changesCatalogCapabilities(since: headset))
}

@Test func aRenderOnlyChangeChangesTheCatalogCapabilities() {
    let renderGone = headset.droppingDevicesThatLeft(presentUIDs: ["headset:input"])
    #expect(renderGone.changesCatalogCapabilities(since: headset))
}

@Test func anIdleGraphThatStaysIdleChangesNothing() {
    #expect(!MacObservedGraph.idle.changesCatalogCapabilities(since: .idle))
}

@Test func theSameBindingChangesNothingEvenWhenTheEchoPathDiffers() {
    // The Echo path is not in the catalog, so it never pushes one.
    let open = MacObservedGraph(
        echoPath: .open,
        voiceProcessingCaptureUID: "headset:input",
        voiceProcessingRenderUID: "headset:output"
    )
    #expect(!open.changesCatalogCapabilities(since: headset))
}
