import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals, protected;
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';

import 'media_devices_source.dart';
import 'web_route_class.dart';

/// The web adapter's Endpoint and Camera catalogs over a [MediaDevicesSource].
///
/// Loads without a browser, so the VM test runs the `endpointCatalog` contract
/// against it with a fake source. The audio graph, camera and screen send live
/// in the subclass that needs the browser.
///
/// What the browser can and cannot say (ADR-0034, web notes):
///
/// - Before microphone permission the browser withholds `deviceId` and
///   `label`. A device without a `deviceId` is not an Endpoint, so the catalog
///   is empty (a value, not an error) until the user grants permission. The
///   grant pushes the catalog: `refreshCatalog` runs when the permission
///   request resolves, and the `devicechange` event some browsers fire on a
///   grant is the same path.
/// - There is no default-change event and no OS default flag. Chromium lists a
///   pseudo device with `deviceId` `default` (and `communications` on Windows)
///   whose `groupId` is the real device's. That pseudo device is not a port, so
///   it is not an Endpoint; it marks the real device of the same kind and
///   `groupId` as `osDefault`. A browser that lists no such pseudo device marks
///   none. The browser fires `devicechange` when the default moves, which
///   re-reads the catalog.
/// - A failed re-read after `devicechange` is an error event on the Endpoint
///   catalog stream. The Camera catalog gets none: an error would end its
///   `async*` stream, and the next change recovers it.
/// - `deviceId` rotates per origin and can reset when site data is cleared, so
///   a host's persisted id can stop matching. `groupId` pairs the microphone
///   and speaker of one device and becomes the Pair.
class WebCatalogPlatform extends FlutterAiCommunicationsPlatform {
  /// Creates the catalog over [devices].
  WebCatalogPlatform(this._devices);

  final MediaDevicesSource _devices;

  /// Fires `onListen` for the first subscriber and `onCancel` for the last, so
  /// the one `devicechange` listener lives exactly while someone listens.
  late final StreamController<List<Endpoint>> _catalog =
      StreamController<List<Endpoint>>.broadcast(
        onListen: holdDeviceWatch,
        onCancel: releaseDeviceWatch,
      );
  final StreamController<List<CameraEndpoint>> _camerasOut =
      StreamController<List<CameraEndpoint>>.broadcast();

  /// The catalog last pushed; null until the first push, so the first read
  /// after a subscriber's replay always pushes.
  List<Endpoint>? _pushed;
  StreamSubscription<void>? _deviceWatch;
  var _watchHolds = 0;
  var _refresh = 0;

  @override
  String get platformName => 'web';

  @override
  Future<List<Endpoint>> enumerateEndpoints() async =>
      _endpointsOf(await _devices.enumerateDevices());

  @override
  Stream<List<Endpoint>> get endpointCatalog =>
      replayEndpointCatalog(_catalog.stream, enumerateEndpoints);

  @override
  Stream<List<CameraEndpoint>> get cameraCatalog async* {
    holdDeviceWatch();
    try {
      yield await enumerateCameras();
      yield* _camerasOut.stream;
    } finally {
      releaseDeviceWatch();
    }
  }

  @override
  Future<List<CameraEndpoint>> enumerateCameras() async =>
      _camerasOf(await _devices.enumerateDevices());

  /// Re-reads the browser, pushes the Endpoint catalog and the Camera catalog,
  /// and returns the Endpoint catalog it read.
  ///
  /// The Endpoint catalog is pushed when it differs from the last push (a
  /// permission grant changed the labels), or always when [force] is set, which
  /// is the answer to a `devicechange` event (ADR-0034 lets an OS event push an
  /// identical catalog). A read that a newer one overtook pushes nothing, so
  /// an older answer never replaces a newer one.
  @protected
  Future<List<Endpoint>> refreshCatalog({bool force = false}) async {
    final token = ++_refresh;
    final devices = await _devices.enumerateDevices();
    final next = _endpointsOf(devices);
    if (token == _refresh) {
      if (force || !listEquals(next, _pushed)) {
        _pushed = next;
        _catalog.add(List<Endpoint>.of(next));
      }
      _camerasOut.add(_camerasOf(devices));
    }
    return next;
  }

  /// Called after a `devicechange` re-read succeeded.
  @protected
  void onDeviceChange() {}

  /// Keeps the one `devicechange` listener registered. Pair each call with
  /// [releaseDeviceWatch]; the first hold registers it.
  @protected
  void holdDeviceWatch() {
    _watchHolds++;
    _deviceWatch ??= _devices.deviceChanges.listen(
      (_) => unawaited(_onDeviceChange()),
    );
  }

  /// Ends one hold. The last one removes the listener.
  @protected
  void releaseDeviceWatch() {
    if (_watchHolds == 0) {
      return;
    }
    _watchHolds--;
    if (_watchHolds == 0) {
      unawaited(_deviceWatch?.cancel());
      _deviceWatch = null;
    }
  }

  Future<void> _onDeviceChange() async {
    try {
      await refreshCatalog(force: true);
    } on Object catch (error, stack) {
      _catalog.addError(error, stack);
      return;
    }
    onDeviceChange();
  }

  static const _audioKinds = {'audioinput', 'audiooutput'};

  /// Chromium's pseudo devices. Each repeats a real device, so none is a port.
  static const _aliasIds = {'default', 'communications'};

  static List<Endpoint> _endpointsOf(List<WebMediaDevice> devices) {
    final named = [
      for (final device in devices)
        if (_audioKinds.contains(device.kind) && device.deviceId.isNotEmpty)
          device,
    ];
    final defaultGroups = {
      for (final device in named)
        if (device.deviceId == 'default' && device.groupId.isNotEmpty)
          device.kind: device.groupId,
    };
    final real = [
      for (final device in named)
        if (!_aliasIds.contains(device.deviceId)) device,
    ];
    final defaults = <(String, String)>{
      for (final entry in defaultGroups.entries)
        for (final device
            in real
                .where((d) => d.kind == entry.key && d.groupId == entry.value)
                .take(1))
          (device.kind, device.deviceId),
    };
    return List.unmodifiable([
      for (final device in real)
        Endpoint(
          id: device.deviceId,
          name: device.label.isEmpty ? device.deviceId : device.label,
          routeClass: webRouteClass(
            name: device.label.isEmpty ? device.deviceId : device.label,
            isCapture: device.kind == 'audioinput',
          ),
          isCapture: device.kind == 'audioinput',
          pairId: device.groupId.isEmpty ? device.deviceId : device.groupId,
          osDefault: defaults.contains((device.kind, device.deviceId)),
        ),
    ]);
  }

  static List<CameraEndpoint> _camerasOf(List<WebMediaDevice> devices) => [
    for (final device in devices)
      if (device.kind == 'videoinput')
        CameraEndpoint(
          id: device.deviceId,
          name: device.label.isEmpty ? 'Camera' : device.label,
          facing: CameraFacing.unspecified,
          modes: const [VideoFormat.defaultFormat],
        ),
  ];
}
