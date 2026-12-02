import Testing
@testable import IosRoutePolicy

// The literals below are what Apple's framework reports for
// `AVAudioSession.Port.<case>.rawValue`, read from a Mac Catalyst binary
// (not the Swift case names, and not the AVAudioSessionPort* constant names).
@Test func portTypeConstantsAreTheRealAVAudioSessionRawValues() {
    #expect(IosPortType.builtInMic == "MicrophoneBuiltIn")
    #expect(IosPortType.builtInReceiver == "Receiver")
    #expect(IosPortType.builtInSpeaker == "Speaker")
    #expect(IosPortType.bluetoothHFP == "BluetoothHFP")
    #expect(IosPortType.bluetoothA2DP == "BluetoothA2DPOutput")
    #expect(IosPortType.bluetoothLE == "BluetoothLE")
    #expect(IosPortType.headphones == "Headphones")
    #expect(IosPortType.headsetMic == "MicrophoneWired")
    #expect(IosPortType.usbAudio == "USBAudio")
    #expect(IosPortType.carAudio == "CarAudio")
}

@Test func realA2dpRawValueIsABluetoothRenderOnlyOutput() {
    #expect(IosRoutePolicy.routeClass(portType: "BluetoothA2DPOutput") == "bluetooth")
    #expect(IosRoutePolicy.isCaptureCapableAccessory(portType: "BluetoothA2DPOutput") == false)
    #expect(IosRoutePolicy.formFactor(portType: "BluetoothA2DPOutput") == "unknown")
    // The Swift case name is not a raw value the OS ever reports.
    #expect(IosRoutePolicy.routeClass(portType: "BluetoothA2DP") == "wired")
}

@Test func realWiredHeadsetMicRawValueIsCaptureCapable() {
    #expect(IosRoutePolicy.isCaptureCapableAccessory(portType: "MicrophoneWired"))
    #expect(IosRoutePolicy.routeClass(portType: "MicrophoneWired") == "wired")
    #expect(IosRoutePolicy.isCaptureCapableAccessory(portType: "HeadsetMic") == false)
}

@Test func routedA2dpOutputWithRealRawValueIsListedAsBluetooth() {
    let a2dp = IosPortDescription(
        portType: "BluetoothA2DPOutput", name: "Soundbar", uid: "33:33:33:33:33:33-tacl"
    )
    let items = IosRoutePolicy.catalog(
        IosRouteSnapshot(
            currentInputs: [],
            currentOutputs: [a2dp],
            availableInputs: [],
            idiomIsPhone: true
        )
    )
    #expect(items.first { $0.id == "33:33:33:33:33:33-out" }?.routeClass == "bluetooth")
}

@Test func wiredHeadsetMicIsListedAsACaptureEndpoint() {
    let mic = IosPortDescription(portType: "MicrophoneWired", name: "Headset Mic", uid: "Wired Microphone")
    let items = IosRoutePolicy.catalog(
        IosRouteSnapshot(
            currentInputs: [],
            currentOutputs: [],
            availableInputs: [mic],
            idiomIsPhone: true
        )
    )
    let capture = items.first { $0.id == "Wired Microphone-in" }
    #expect(capture?.routeClass == "wired")
    #expect(capture?.isCapture == true)
}
