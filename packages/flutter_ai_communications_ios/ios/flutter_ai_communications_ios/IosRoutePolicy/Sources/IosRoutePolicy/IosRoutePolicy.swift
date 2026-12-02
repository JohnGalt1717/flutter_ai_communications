/// Catalog and observe policy for the iOS adapter.
///
/// Handset is only an Endpoint when a receiver exists. iPad has a speaker
/// and a mic, not an earpiece, so advertising handset makes Observed diverge
/// from Desired after a speaker-handset switch.
public struct IosCatalogEndpoint: Equatable, Sendable {
    public let id: String
    public let name: String
    public let routeClass: String
    public let isCapture: Bool
    public let pairId: String
    public let formFactor: String
    public let osDefault: Bool

    public init(
        id: String,
        name: String,
        routeClass: String,
        isCapture: Bool,
        pairId: String,
        formFactor: String = "unknown",
        osDefault: Bool = false
    ) {
        self.id = id
        self.name = name
        self.routeClass = routeClass
        self.isCapture = isCapture
        self.pairId = pairId
        self.formFactor = formFactor
        self.osDefault = osDefault
    }
}

/// One AVAudioSession port as the OS reports it (`AVAudioSessionPortDescription`).
public struct IosPortDescription: Equatable, Sendable {
    public let portType: String
    public let name: String
    public let uid: String

    public init(portType: String, name: String, uid: String) {
        self.portType = portType
        self.name = name
        self.uid = uid
    }
}

/// Everything the OS reports about routing at one moment.
public struct IosRouteSnapshot: Equatable, Sendable {
    public let currentInputs: [IosPortDescription]
    public let currentOutputs: [IosPortDescription]
    public let availableInputs: [IosPortDescription]
    public let idiomIsPhone: Bool

    public init(
        currentInputs: [IosPortDescription],
        currentOutputs: [IosPortDescription],
        availableInputs: [IosPortDescription],
        idiomIsPhone: Bool
    ) {
        self.currentInputs = currentInputs
        self.currentOutputs = currentOutputs
        self.availableInputs = availableInputs
        self.idiomIsPhone = idiomIsPhone
    }
}

/// One AVAudioSession route port as Observed by the plugin (issue #94).
public struct IosObservedPort: Equatable, Sendable {
    public let routeClass: String
    public let pairId: String
    public let portType: String

    public init(routeClass: String, pairId: String, portType: String = "") {
        self.routeClass = routeClass
        self.pairId = pairId
        self.portType = portType
    }
}

public enum IosRoutePolicy {
    public static func shouldAdvertiseHandset(hasReceiver: Bool) -> Bool {
        hasReceiver
    }

    /// A receiver is present when the current route is the earpiece, or the
    /// idiom is phone (iPhone still has a receiver while speaker is active).
    public static func hasReceiver(
        currentOutputIsReceiver: Bool,
        idiomIsPhone: Bool
    ) -> Bool {
        currentOutputIsReceiver || idiomIsPhone
    }

    public static func builtinEndpoints(hasReceiver: Bool) -> [IosCatalogEndpoint] {
        var items: [IosCatalogEndpoint] = []
        if shouldAdvertiseHandset(hasReceiver: hasReceiver) {
            items.append(
                IosCatalogEndpoint(
                    id: "handset-in",
                    name: "Handset",
                    routeClass: "handset",
                    isCapture: true,
                    pairId: "handset"
                )
            )
            items.append(
                IosCatalogEndpoint(
                    id: "handset-out",
                    name: "Handset",
                    routeClass: "handset",
                    isCapture: false,
                    pairId: "handset"
                )
            )
        }
        items.append(
            IosCatalogEndpoint(
                id: "speaker-in",
                name: "Speakerphone",
                routeClass: "speakerphone",
                isCapture: true,
                pairId: "speakerphone"
            )
        )
        items.append(
            IosCatalogEndpoint(
                id: "speaker-out",
                name: "Speakerphone",
                routeClass: "speakerphone",
                isCapture: false,
                pairId: "speakerphone"
            )
        )
        return items
    }

    /// The Endpoint catalog for what the OS reports now.
    ///
    /// iOS has no "available outputs" API. `AVAudioSession` reports the
    /// current route (`currentRoute.inputs` and `.outputs`) and the inputs
    /// available for routing (`availableInputs`, which is empty under the
    /// playback category). An output appears in one of two ways:
    ///
    /// - It is on the current route: every current output is listed.
    /// - It is the output half of an available Bluetooth HFP or LE input. Such
    ///   a port is bidirectional and the adapter routes to the output by
    ///   preferring that input, so the paired output is listed even while the
    ///   OS routes elsewhere (the speaker override hides a connected headset).
    ///
    /// Limit: a Bluetooth A2DP output with no HFP or LE input (a speaker or
    /// headphones with no microphone), wired headphones without a microphone,
    /// and an AirPlay device are visible only while they are the current
    /// route. `AVAudioSession` reports no port for them until the OS routes to
    /// them, and `AVRoutePickerView` and `MPVolumeView` are system UI that
    /// exposes no list. Nothing is invented for them.
    ///
    /// Selection limit: iOS routes a Bluetooth HFP or LE device as one pair, by
    /// preferring its input (`setPreferredInput`), so a listed output of such
    /// a device is only reachable together with its paired input. The
    /// Communications manager resolves that mate (Explicit selection takes the
    /// render's hardware Pair capture), and the adapter prefers the selected
    /// capture's pair. A host that picks that output with a different capture
    /// (the built-in microphone) gets the route the OS chooses: pick output
    /// and input as a pair.
    public static func catalog(_ snapshot: IosRouteSnapshot) -> [IosCatalogEndpoint] {
        let currentInput = snapshot.currentInputs.first
        let currentOutput = snapshot.currentOutputs.first
        let hasReceiver = hasReceiver(
            currentOutputIsReceiver: snapshot.currentOutputs.contains { $0.portType == IosPortType.builtInReceiver },
            idiomIsPhone: snapshot.idiomIsPhone
        )
        let builtins = builtinEndpoints(hasReceiver: hasReceiver).map {
            IosCatalogEndpoint(
                id: $0.id,
                name: $0.name,
                routeClass: $0.routeClass,
                isCapture: $0.isCapture,
                pairId: $0.pairId,
                formFactor: formFactor(routeClass: $0.routeClass),
                osDefault: builtinIsOsDefault(
                    routeClass: $0.routeClass,
                    isCapture: $0.isCapture,
                    inputPortType: currentInput?.portType,
                    outputPortType: currentOutput?.portType
                )
            )
        }
        let fromInputs = snapshot.availableInputs.flatMap {
            inputEndpoints($0, osDefault: $0.uid == currentInput?.uid)
        }
        let fromOutputs = snapshot.currentOutputs.compactMap {
            outputEndpoint($0, osDefault: $0.uid == currentOutput?.uid)
        }
        return (fromInputs + fromOutputs).reduce(builtins, merging)
    }

    /// A capture row for a capture-capable accessory input, plus the paired
    /// output row when the port is a Bluetooth HFP or LE port.
    private static func inputEndpoints(
        _ port: IosPortDescription,
        osDefault: Bool
    ) -> [IosCatalogEndpoint] {
        let route = routeClass(portType: port.portType)
        guard !isBuiltin(route), isCaptureCapableAccessory(portType: port.portType) else {
            return []
        }
        let capture = accessoryEndpoint(port, route: route, capture: true, osDefault: osDefault)
        guard impliesPairedOutput(portType: port.portType) else { return [capture] }
        return [capture, accessoryEndpoint(port, route: route, capture: false, osDefault: false)]
    }

    private static func outputEndpoint(
        _ port: IosPortDescription,
        osDefault: Bool
    ) -> IosCatalogEndpoint? {
        let route = routeClass(portType: port.portType)
        guard !isBuiltin(route) else { return nil }
        return accessoryEndpoint(port, route: route, capture: false, osDefault: osDefault)
    }

    private static func accessoryEndpoint(
        _ port: IosPortDescription,
        route: String,
        capture: Bool,
        osDefault: Bool
    ) -> IosCatalogEndpoint {
        let pair = pairId(routeClass: route, uid: port.uid)
        return IosCatalogEndpoint(
            id: endpointId(routeClass: route, pairId: pair, capture: capture),
            name: port.name,
            routeClass: route,
            isCapture: capture,
            pairId: pair,
            formFactor: formFactor(portType: port.portType),
            osDefault: osDefault
        )
    }

    /// The second half of a pair already listed: keep the longer name and mark
    /// the pair the OS default when either half is.
    private static func merging(
        _ items: [IosCatalogEndpoint],
        _ candidate: IosCatalogEndpoint
    ) -> [IosCatalogEndpoint] {
        guard let index = items.firstIndex(where: {
            $0.pairId == candidate.pairId && $0.isCapture == candidate.isCapture
        }) else {
            return items + [candidate]
        }
        let existing = items[index]
        let merged = IosCatalogEndpoint(
            id: existing.id,
            name: existing.name.count < candidate.name.count ? candidate.name : existing.name,
            routeClass: existing.routeClass,
            isCapture: existing.isCapture,
            pairId: existing.pairId,
            formFactor: existing.formFactor,
            osDefault: existing.osDefault || candidate.osDefault
        )
        return items.enumerated().map { $0.offset == index ? merged : $0.element }
    }

    /// Bluetooth HFP and LE ports carry both directions, so an available input
    /// of that type proves the device's output exists.
    static func impliesPairedOutput(portType: String) -> Bool {
        portType == IosPortType.bluetoothHFP || portType == IosPortType.bluetoothLE
    }

    /// Route class of an AVAudioSession port type (`AVAudioSession.Port.rawValue`).
    public static func routeClass(portType: String) -> String {
        switch portType {
        case IosPortType.builtInMic, IosPortType.builtInReceiver:
            return "handset"
        case IosPortType.builtInSpeaker:
            return "speakerphone"
        case IosPortType.bluetoothHFP, IosPortType.bluetoothA2DP, IosPortType.bluetoothLE:
            return "bluetooth"
        case IosPortType.carAudio:
            return "car"
        default:
            return "wired"
        }
    }

    /// Pair key is the port UID hardware token, not the display name (issue #90).
    public static func pairId(routeClass: String, uid: String) -> String {
        switch routeClass {
        case "handset", "speakerphone":
            return routeClass
        default:
            return hardwarePairToken(uid: uid)
        }
    }

    public static func catalogIds(
        outputRouteClass: String?,
        accessoryPairId: String
    ) -> (capture: String?, render: String?) {
        guard let outputRouteClass else {
            return (nil, nil)
        }
        let output = IosObservedPort(
            routeClass: outputRouteClass,
            pairId: accessoryPairId
        )
        let input: IosObservedPort? =
            (outputRouteClass == "speakerphone" || outputRouteClass == "handset")
            ? output
            : nil
        return catalogIds(output: output, input: input)
    }

    /// Observed capture from the input port, render from the output port.
    ///
    /// Accessory output without a capture-capable input does not invent `-in`.
    public static func catalogIds(
        output: IosObservedPort?,
        input: IosObservedPort?
    ) -> (capture: String?, render: String?) {
        (
            capture: observedCaptureId(output: output, input: input),
            render: observedRenderId(output)
        )
    }

    private static func observedRenderId(_ output: IosObservedPort?) -> String? {
        guard let output else {
            return nil
        }
        return endpointId(routeClass: output.routeClass, pairId: output.pairId, capture: false)
    }

    private static func observedCaptureId(
        output: IosObservedPort?,
        input: IosObservedPort?
    ) -> String? {
        guard let input else {
            return nil
        }
        let builtin = isBuiltin(input.routeClass)
        if !builtin && !isCaptureCapableAccessory(portType: input.portType) {
            return nil
        }
        if builtin, let output, isBuiltin(output.routeClass) {
            return endpointId(
                routeClass: output.routeClass,
                pairId: output.pairId,
                capture: true
            )
        }
        return endpointId(routeClass: input.routeClass, pairId: input.pairId, capture: true)
    }

    private static func isBuiltin(_ routeClass: String) -> Bool {
        routeClass == "speakerphone" || routeClass == "handset"
    }

    private static func endpointId(
        routeClass: String,
        pairId: String,
        capture: Bool
    ) -> String {
        switch routeClass {
        case "speakerphone":
            return capture ? "speaker-in" : "speaker-out"
        case "handset":
            return capture ? "handset-in" : "handset-out"
        default:
            return capture ? "\(pairId)-in" : "\(pairId)-out"
        }
    }

    /// Native form factor from AVAudioSession port type. Unknown A2DP stays
    /// name-based; HFP is a headset and carAudio is a car head unit.
    public static func formFactor(portType: String) -> String {
        switch portType {
        case IosPortType.bluetoothHFP, IosPortType.bluetoothLE:
            return "headset"
        case IosPortType.carAudio:
            return "car"
        case IosPortType.builtInReceiver:
            return "handset"
        default:
            return "unknown"
        }
    }

    /// Built-in handset is the earpiece. Speakerphone is not a Bluetooth speaker.
    public static func formFactor(routeClass: String) -> String {
        routeClass == "handset" ? "handset" : "unknown"
    }

    /// Speakerphone is the built-in osDefault when no accessory is current.
    /// `playAndRecord` sits on the receiver; that is not the product default
    /// (same as Android `syntheticOsDefault` → speakerphone).
    public static func builtinIsOsDefault(
        routeClass: String,
        isCapture: Bool,
        inputPortType: String?,
        outputPortType: String?
    ) -> Bool {
        guard routeClass == "speakerphone" else { return false }
        if isCapture {
            return isBuiltinPort(portType: inputPortType)
        }
        return isBuiltinPort(portType: outputPortType)
    }

    public static func isBuiltinPort(portType: String?) -> Bool {
        switch portType {
        case nil, IosPortType.builtInMic, IosPortType.builtInSpeaker, IosPortType.builtInReceiver:
            return true
        default:
            return false
        }
    }

    /// Input ports that may appear as capture Endpoints (issue #88).
    public static func isCaptureCapableAccessory(portType: String) -> Bool {
        switch portType {
        case IosPortType.bluetoothHFP, IosPortType.bluetoothLE, IosPortType.headsetMic:
            return true
        default:
            return false
        }
    }

    /// Hardware pair token: strip trailing -tsco / -tacl from a port uid (issue #90/#88).
    public static func hardwarePairToken(uid: String) -> String {
        if uid.hasSuffix("-tsco") { return String(uid.dropLast(5)) }
        if uid.hasSuffix("-tacl") { return String(uid.dropLast(5)) }
        return uid
    }
}
