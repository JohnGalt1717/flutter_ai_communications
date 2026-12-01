import Testing
@testable import MacRoutePolicy

@Test func configLineForACancelledRouteNamesVoiceProcessingAndNoGate() {
    let line = MacAudioConfigLog.line(
        noiseCancelling: true,
        voiceProcessingEnabled: true,
        echoPath: .cancelled,
        selectedCaptureId: "AA-BB-CC:input",
        boundCaptureId: "AA-BB-CC:input",
        selectedRenderId: "AA-BB-CC:output",
        boundRenderId: "AA-BB-CC:output",
        captureRate: 24000,
        renderRate: 48000,
        edgeRate: 24000
    )
    #expect(
        line
            == "fac.audio config nc=1 vp=1 aec=1 ns=1 agc=1 echo=cancelled gate=none "
            + "capture=AA-BB-CC:input/AA-BB-CC:input render=AA-BB-CC:output/AA-BB-CC:output "
            + "captureRate=24000 renderRate=48000 edgeRate=24000"
    )
}

@Test func configLineForAnOpenRouteNamesTheRenderGate() {
    let line = MacAudioConfigLog.line(
        noiseCancelling: true,
        voiceProcessingEnabled: false,
        echoPath: .open,
        selectedCaptureId: "brio",
        boundCaptureId: "brio",
        selectedRenderId: "usb-speakers",
        boundRenderId: "usb-speakers",
        captureRate: 48000,
        renderRate: 44100,
        edgeRate: 24000
    )
    #expect(
        line
            == "fac.audio config nc=1 vp=0 aec=0 ns=0 agc=0 echo=open gate=render "
            + "capture=brio/brio render=usb-speakers/usb-speakers "
            + "captureRate=48000 renderRate=44100 edgeRate=24000"
    )
}

@Test func configLineForAnOpenRouteWithNoiseCancellingOffNamesNoGate() {
    let line = MacAudioConfigLog.line(
        noiseCancelling: false,
        voiceProcessingEnabled: false,
        echoPath: .open,
        selectedCaptureId: "brio",
        boundCaptureId: "brio",
        selectedRenderId: "usb-speakers",
        boundRenderId: "usb-speakers",
        captureRate: 48000,
        renderRate: 44100,
        edgeRate: 24000
    )
    #expect(
        line
            == "fac.audio config nc=0 vp=0 aec=0 ns=0 agc=0 echo=open gate=none "
            + "capture=brio/brio render=usb-speakers/usb-speakers "
            + "captureRate=48000 renderRate=44100 edgeRate=24000"
    )
}

@Test func configLineKeepsOsDefaultSelectionsEmpty() {
    let line = MacAudioConfigLog.line(
        noiseCancelling: false,
        voiceProcessingEnabled: false,
        echoPath: nil,
        selectedCaptureId: nil,
        boundCaptureId: nil,
        selectedRenderId: nil,
        boundRenderId: nil,
        captureRate: 0,
        renderRate: 0,
        edgeRate: 24000
    )
    #expect(
        line
            == "fac.audio config nc=0 vp=0 aec=0 ns=0 agc=0 echo=none gate=none "
            + "capture=/ render=/ captureRate=0 renderRate=0 edgeRate=24000"
    )
}

@Test func configLineStartsWithTheFacAudioPrefixOtherLinesUse() {
    let line = MacAudioConfigLog.line(
        noiseCancelling: true,
        voiceProcessingEnabled: false,
        echoPath: nil,
        selectedCaptureId: nil,
        boundCaptureId: nil,
        selectedRenderId: nil,
        boundRenderId: nil,
        captureRate: 0,
        renderRate: 0,
        edgeRate: 24000
    )
    #expect(line.hasPrefix("fac.audio config "))
}
