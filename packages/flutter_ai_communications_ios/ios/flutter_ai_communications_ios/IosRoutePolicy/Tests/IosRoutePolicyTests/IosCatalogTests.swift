import Testing
@testable import IosRoutePolicy

private let builtinMic = IosPortDescription(
    portType: IosPortType.builtInMic, name: "iPhone Microphone", uid: "Built-In Microphone"
)
private let receiver = IosPortDescription(
    portType: IosPortType.builtInReceiver, name: "Receiver", uid: "Built-In Receiver"
)
private let speaker = IosPortDescription(
    portType: IosPortType.builtInSpeaker, name: "Speaker", uid: "Built-In Speaker"
)

private func hfp(_ name: String, address: String = "AA:BB:CC:DD:EE:FF") -> IosPortDescription {
    IosPortDescription(portType: IosPortType.bluetoothHFP, name: name, uid: "\(address)-tsco")
}

private func a2dp(_ name: String, address: String = "AA:BB:CC:DD:EE:FF") -> IosPortDescription {
    IosPortDescription(portType: IosPortType.bluetoothA2DP, name: name, uid: "\(address)-tacl")
}

private func catalog(
    currentInputs: [IosPortDescription] = [builtinMic],
    currentOutputs: [IosPortDescription] = [receiver],
    availableInputs: [IosPortDescription] = [builtinMic],
    idiomIsPhone: Bool = true
) -> [IosCatalogEndpoint] {
    IosRoutePolicy.catalog(
        IosRouteSnapshot(
            currentInputs: currentInputs,
            currentOutputs: currentOutputs,
            availableInputs: availableInputs,
            idiomIsPhone: idiomIsPhone
        )
    )
}

private func row(_ items: [IosCatalogEndpoint], _ id: String) -> IosCatalogEndpoint? {
    items.first { $0.id == id }
}

// MARK: built-in rows

@Test func phoneOnTheReceiverListsHandsetAndSpeakerWithSpeakerAsOsDefault() {
    let items = catalog()
    #expect(items.map(\.id) == ["handset-in", "handset-out", "speaker-in", "speaker-out"])
    #expect(row(items, "speaker-in")?.osDefault == true)
    #expect(row(items, "speaker-out")?.osDefault == true)
    #expect(row(items, "handset-out")?.osDefault == false)
    #expect(row(items, "handset-out")?.formFactor == "handset")
    #expect(row(items, "speaker-out")?.formFactor == "unknown")
}

@Test func padListsOnlyTheSpeaker() {
    let items = catalog(
        currentOutputs: [speaker],
        idiomIsPhone: false
    )
    #expect(items.map(\.id) == ["speaker-in", "speaker-out"])
}

// MARK: G7: an available Bluetooth headset that is not routed to

@Test func unroutedHfpHeadsetIsListedAsBothHalvesOfOnePair() {
    let airpods = hfp("AirPods Pro")
    let items = catalog(
        currentInputs: [builtinMic],
        currentOutputs: [speaker],
        availableInputs: [builtinMic, airpods]
    )
    let capture = row(items, "AA:BB:CC:DD:EE:FF-in")
    let render = row(items, "AA:BB:CC:DD:EE:FF-out")
    #expect(capture?.name == "AirPods Pro")
    #expect(render?.name == "AirPods Pro")
    #expect(capture?.isCapture == true)
    #expect(render?.isCapture == false)
    #expect(capture?.pairId == "AA:BB:CC:DD:EE:FF")
    #expect(render?.pairId == "AA:BB:CC:DD:EE:FF")
    #expect(render?.routeClass == "bluetooth")
    #expect(render?.formFactor == "headset")
    // The OS is not routed to it, so it is not the OS default.
    #expect(capture?.osDefault == false)
    #expect(render?.osDefault == false)
    #expect(row(items, "speaker-out")?.osDefault == true)
}

@Test func routedHfpHeadsetIsTheOsDefaultAndListedOnce() {
    let airpods = hfp("AirPods Pro")
    let items = catalog(
        currentInputs: [airpods],
        currentOutputs: [airpods],
        availableInputs: [builtinMic, airpods]
    )
    #expect(items.filter { $0.pairId == "AA:BB:CC:DD:EE:FF" }.count == 2)
    #expect(row(items, "AA:BB:CC:DD:EE:FF-in")?.osDefault == true)
    #expect(row(items, "AA:BB:CC:DD:EE:FF-out")?.osDefault == true)
    #expect(row(items, "speaker-out")?.osDefault == false)
}

@Test func hfpInputAndA2dpOutputOfOneDeviceMergeIntoOnePair() {
    let items = catalog(
        currentInputs: [builtinMic],
        currentOutputs: [a2dp("AirPods")],
        availableInputs: [builtinMic, hfp("AirPods Pro")]
    )
    #expect(items.filter { $0.pairId == "AA:BB:CC:DD:EE:FF" && !$0.isCapture }.count == 1)
    #expect(items.filter { $0.pairId == "AA:BB:CC:DD:EE:FF" && $0.isCapture }.count == 1)
    // The richer name wins and the routed output marks the pair as the OS default.
    #expect(row(items, "AA:BB:CC:DD:EE:FF-out")?.name == "AirPods Pro")
    #expect(row(items, "AA:BB:CC:DD:EE:FF-out")?.osDefault == true)
}

@Test func twoAvailableHeadsetsAreTwoPairs() {
    let items = catalog(
        currentOutputs: [speaker],
        availableInputs: [
            builtinMic,
            hfp("Left", address: "11:11:11:11:11:11"),
            hfp("Right", address: "22:22:22:22:22:22"),
        ]
    )
    #expect(row(items, "11:11:11:11:11:11-out")?.name == "Left")
    #expect(row(items, "22:22:22:22:22:22-out")?.name == "Right")
    #expect(row(items, "11:11:11:11:11:11-in") != nil)
    #expect(row(items, "22:22:22:22:22:22-in") != nil)
}

@Test func bluetoothLowEnergyInputImpliesItsOutputToo() {
    let le = IosPortDescription(portType: IosPortType.bluetoothLE, name: "LE Buds", uid: "LE-UID-1")
    let items = catalog(currentOutputs: [speaker], availableInputs: [builtinMic, le])
    #expect(row(items, "LE-UID-1-in")?.formFactor == "headset")
    #expect(row(items, "LE-UID-1-out")?.routeClass == "bluetooth")
}

// MARK: the OS limit: nothing is invented

@Test func a2dpOnlyDeviceThatIsNotRoutedIsNotInventedBecauseTheOsDoesNotReportIt() {
    // An A2DP-only speaker has no input port and no current-route output until
    // the OS routes to it, so AVAudioSession reports nothing to list.
    let items = catalog(currentOutputs: [speaker], availableInputs: [builtinMic])
    #expect(items.map(\.id) == ["handset-in", "handset-out", "speaker-in", "speaker-out"])
}

@Test func routedA2dpOutputIsRenderOnly() {
    let items = catalog(
        currentInputs: [builtinMic],
        currentOutputs: [a2dp("Soundbar", address: "33:33:33:33:33:33")],
        availableInputs: [builtinMic]
    )
    #expect(row(items, "33:33:33:33:33:33-out")?.routeClass == "bluetooth")
    #expect(row(items, "33:33:33:33:33:33-out")?.osDefault == true)
    #expect(row(items, "33:33:33:33:33:33-in") == nil)
}

@Test func inputsThatAreNotBluetoothImplyNoOutput() {
    let usb = IosPortDescription(portType: IosPortType.usbAudio, name: "USB Mic", uid: "USB-UID")
    let car = IosPortDescription(portType: IosPortType.carAudio, name: "Car", uid: "CAR-UID")
    let items = catalog(currentOutputs: [speaker], availableInputs: [builtinMic, usb, car])
    #expect(row(items, "USB-UID-out") == nil)
    #expect(row(items, "CAR-UID-out") == nil)
    #expect(items.map(\.id) == ["handset-in", "handset-out", "speaker-in", "speaker-out"])
}

@Test func routedWiredHeadphonesAndCarAreRenderRows() {
    let headphones = IosPortDescription(
        portType: IosPortType.headphones, name: "Headphones", uid: "Wired Headphones"
    )
    let car = IosPortDescription(portType: IosPortType.carAudio, name: "Car", uid: "CAR-UID")
    let items = catalog(currentOutputs: [headphones, car])
    #expect(row(items, "Wired Headphones-out")?.routeClass == "wired")
    #expect(row(items, "CAR-UID-out")?.formFactor == "car")
}

// MARK: ids

@Test func idsFollowThePortUidNotTheDisplayName() {
    let before = catalog(
        currentOutputs: [speaker],
        availableInputs: [builtinMic, hfp("AirPods Pro")]
    )
    let renamed = catalog(
        currentOutputs: [speaker],
        availableInputs: [builtinMic, hfp("James's AirPods")]
    )
    #expect(before.map(\.id) == renamed.map(\.id))
    #expect(row(renamed, "AA:BB:CC:DD:EE:FF-out")?.name == "James's AirPods")
}

@Test func theSameSnapshotGivesTheSameCatalog() {
    let airpods = hfp("AirPods Pro")
    #expect(
        catalog(currentOutputs: [airpods], availableInputs: [builtinMic, airpods])
            == catalog(currentOutputs: [airpods], availableInputs: [builtinMic, airpods])
    )
}

// MARK: port mapping

@Test func portTypesMapToRouteClasses() {
    #expect(IosRoutePolicy.routeClass(portType: IosPortType.builtInMic) == "handset")
    #expect(IosRoutePolicy.routeClass(portType: IosPortType.builtInReceiver) == "handset")
    #expect(IosRoutePolicy.routeClass(portType: IosPortType.builtInSpeaker) == "speakerphone")
    #expect(IosRoutePolicy.routeClass(portType: IosPortType.bluetoothHFP) == "bluetooth")
    #expect(IosRoutePolicy.routeClass(portType: IosPortType.bluetoothA2DP) == "bluetooth")
    #expect(IosRoutePolicy.routeClass(portType: IosPortType.bluetoothLE) == "bluetooth")
    #expect(IosRoutePolicy.routeClass(portType: IosPortType.carAudio) == "car")
    #expect(IosRoutePolicy.routeClass(portType: IosPortType.headphones) == "wired")
    #expect(IosRoutePolicy.routeClass(portType: IosPortType.usbAudio) == "wired")
    #expect(IosRoutePolicy.routeClass(portType: "SomethingNew") == "wired")
}

@Test func pairIdIsFixedForBuiltinsAndTheUidTokenForAccessories() {
    #expect(IosRoutePolicy.pairId(routeClass: "handset", uid: "Built-In Receiver") == "handset")
    #expect(IosRoutePolicy.pairId(routeClass: "speakerphone", uid: "Built-In Speaker") == "speakerphone")
    #expect(IosRoutePolicy.pairId(routeClass: "bluetooth", uid: "AA:BB-tsco") == "AA:BB")
    #expect(IosRoutePolicy.pairId(routeClass: "bluetooth", uid: "AA:BB-tacl") == "AA:BB")
}
