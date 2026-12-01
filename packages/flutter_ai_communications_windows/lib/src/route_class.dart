import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

/// Maps Windows device metadata to a [RouteClass].
///
/// Built-in speakers/mics are speakerphone. There is no handset on desktop.
RouteClass windowsRouteClass({required String name, String enumerator = ''}) {
  final lowerName = name.toLowerCase();
  final lowerEnumerator = enumerator.toLowerCase();
  if (lowerEnumerator.contains('bth') ||
      lowerEnumerator.contains('bluetooth') ||
      lowerName.contains('bluetooth')) {
    return RouteClass.bluetooth;
  }
  if (lowerName.contains('headset') ||
      lowerName.contains('headphone') ||
      lowerName.contains('earphone') ||
      lowerName.contains('webcam') ||
      lowerName.contains('camera') ||
      lowerName.contains('brio') ||
      lowerEnumerator.contains('usb') ||
      lowerEnumerator.contains('hdmaudbus')) {
    return RouteClass.wired;
  }
  if (lowerEnumerator.contains('hdaudio') ||
      lowerEnumerator.contains('root') ||
      lowerEnumerator.contains('mmdevapi') ||
      lowerName.contains('realtek') ||
      lowerName.contains('built-in') ||
      lowerName.contains('speaker') ||
      lowerName.contains('microphone') ||
      lowerName.contains('mic ')) {
    return RouteClass.speakerphone;
  }
  return RouteClass.wired;
}

/// Pair key for built-in speakerphone Endpoints.
const windowsBuiltInPairId = 'built-in';

/// Pair identity shared by a capture/render Endpoint.
String windowsPairId({
  required RouteClass routeClass,
  required String id,
  required String name,
  String containerId = '',
}) {
  if (routeClass == RouteClass.speakerphone) {
    return windowsBuiltInPairId;
  }
  if (containerId.isNotEmpty) {
    return containerId;
  }
  return id;
}

/// An Endpoint of the Windows catalog.
///
/// [osDefault] marks the endpoint of [defaultId]: the OS default of its flow
/// for the communications role, the one FAC opens when no id is given. Without
/// the flag, a default-device change produced a catalog identical to the one
/// before it (#141). [defaultId] is null when the OS names no default (a host
/// with no capture device).
Endpoint windowsEndpoint({
  required String id,
  required String name,
  required bool isCapture,
  String enumerator = '',
  String containerId = '',
  String? defaultId,
}) {
  final route = windowsRouteClass(name: name, enumerator: enumerator);
  return Endpoint(
    id: id,
    name: name,
    routeClass: route,
    isCapture: isCapture,
    pairId: windowsPairId(
      routeClass: route,
      id: id,
      name: name,
      containerId: containerId,
    ),
    osDefault: defaultId != null && id == defaultId,
  );
}
