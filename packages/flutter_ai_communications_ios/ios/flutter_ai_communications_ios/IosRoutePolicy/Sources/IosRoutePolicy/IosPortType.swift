/// The raw values of `AVAudioSession.Port`, the one place the policy names them.
///
/// The policy package cannot import `AVAudioSession.Port` (AVAudioSession does
/// not exist on macOS, where `swift test` runs), so the plugin sends
/// `port.rawValue` and the policy compares against these. They are NOT the
/// Swift case names: `.bluetoothA2DP` is `"BluetoothA2DPOutput"` and
/// `.headsetMic` is `"MicrophoneWired"`. `IosPortTypeTests` pins every value
/// to what Apple's framework reports (read from a Mac Catalyst binary that
/// printed `AVAudioSession.Port.<case>.rawValue`).
public enum IosPortType {
    public static let builtInMic = "MicrophoneBuiltIn"
    public static let builtInReceiver = "Receiver"
    public static let builtInSpeaker = "Speaker"
    public static let bluetoothHFP = "BluetoothHFP"
    public static let bluetoothA2DP = "BluetoothA2DPOutput"
    public static let bluetoothLE = "BluetoothLE"
    public static let headphones = "Headphones"
    public static let headsetMic = "MicrophoneWired"
    public static let usbAudio = "USBAudio"
    public static let carAudio = "CarAudio"
}
