/// One entry of `MediaDevices.enumerateDevices()`, as the browser reports it.
///
/// Before the user grants microphone permission a browser withholds identity:
/// [deviceId] and [label] are empty strings.
final class WebMediaDevice {
  /// Creates a browser device entry.
  const WebMediaDevice({
    required this.kind,
    required this.deviceId,
    this.label = '',
    this.groupId = '',
  });

  /// `audioinput`, `audiooutput` or `videoinput`.
  final String kind;

  /// Per-origin device id. Empty while the browser withholds identity.
  final String deviceId;

  /// Display name. Empty until permission is granted.
  final String label;

  /// Browser group id; the microphone and speaker of one device share it.
  final String groupId;
}

/// The browser's `navigator.mediaDevices`, as far as the Endpoint catalog uses
/// it. The seam that lets the catalog run in a VM test without a browser.
abstract interface class MediaDevicesSource {
  /// The browser's current device list.
  Future<List<WebMediaDevice>> enumerateDevices();

  /// A broadcast stream with one event per `devicechange`.
  ///
  /// The first listener registers exactly one `devicechange` listener with
  /// `addEventListener`, and the last cancel removes that same listener. It is
  /// never the `ondevicechange` property: the property is one slot, so a second
  /// assigner (the host's flutter_webrtc code) silently replaces the first.
  Stream<void> get deviceChanges;
}
