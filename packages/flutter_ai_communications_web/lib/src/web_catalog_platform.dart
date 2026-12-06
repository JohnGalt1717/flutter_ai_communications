import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals, protected;
import 'package:flutter_ai_communications_platform_interface/flutter_ai_communications_platform_interface.dart';
import 'package:flutter_ai_communications_shared/flutter_ai_communications_shared.dart';
import 'package:logging/logging.dart';

import 'media_devices_source.dart';
import 'web_route_class.dart';

/// One answered `enumerateDevices` read and the refresh that asked for it.
final class _Read {
  const _Read(this.token, this.devices, this.endpoints, this.force);

  final int token;
  final List<WebMediaDevice> devices;
  final List<Endpoint> endpoints;
  final bool force;
}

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
///   catalog stream when an Endpoint catalog subscriber exists. With none (only
///   the Camera catalog or the running graph holds the watch) it is logged at
///   Warning with its error and stack instead, since a broadcast controller
///   drops an error nobody listens to. Either way `onDeviceChange` still runs,
///   and the failure of a read a newer read already superseded is reported too.
///   The catalog changes only by an answer already read: when the newest read
///   fails, the newest older answer it overtook is pushed. The Camera catalog
///   gets no error: it would end its `async*` stream, and the next change
///   recovers it.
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
  /// identical catalog).
  ///
  /// Reads overlap, and the browser may answer them in any order. A read pushes
  /// when no newer read is still pending. A read that a newer pending read
  /// overtook is held, not pushed: the newer read's answer replaces it, and if
  /// the newer read fails the newest held answer is pushed in its place, so a
  /// failure never leaves the catalog older than an answer already in hand. A
  /// read older than the last push never pushes. A read that started before the
  /// last watch holder left pushes nothing: a subscriber that joined since
  /// replayed a read newer than it.
  @protected
  Future<List<Endpoint>> refreshCatalog({bool force = false}) async {
    final token = ++_refresh;
    final epoch = _epoch;
    _pending.add(token);
    final List<WebMediaDevice> devices;
    try {
      devices = await _devices.enumerateDevices();
    } on Object {
      _pending.remove(token);
      if (epoch == _epoch && !_newerPending(token)) {
        _pushHeld();
      }
      rethrow;
    }
    _pending.remove(token);
    final read = _Read(token, devices, _endpointsOf(devices), force);
    if (epoch == _epoch && token > _pushedToken) {
      if (!_newerPending(token)) {
        _push(read);
      } else if (token > (_held?.token ?? 0)) {
        _held = read;
      }
    }
    return read.endpoints;
  }

  /// Tokens of the reads that were started and have not answered yet.
  final _pending = <int>{};

  /// The newest successful read that a newer, still pending read overtook, and
  /// that no push has covered.
  _Read? _held;

  /// The token of the read last pushed. A read older than it never pushes.
  var _pushedToken = 0;

  /// Counts the times the last watch holder left. A read of an earlier epoch
  /// started before a subscriber's replay, so it neither pushes nor is held.
  var _epoch = 0;

  bool _newerPending(int token) => _pending.any((other) => other > token);

  void _push(_Read read) {
    _held = null;
    _pushedToken = read.token;
    if (read.force || !listEquals(read.endpoints, _pushed)) {
      _pushed = read.endpoints;
      _catalog.add(List<Endpoint>.of(read.endpoints));
    }
    _camerasOut.add(_camerasOf(read.devices));
  }

  void _pushHeld() {
    final held = _held;
    if (held != null && held.token > _pushedToken) {
      _push(held);
    }
  }

  /// Called after every `devicechange`, whether or not the re-read succeeded:
  /// the audio graph's observed route comes from the live track and sink, not
  /// from the catalog.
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
      _epoch++;
      _held = null;
    }
  }

  Future<void> _onDeviceChange() async {
    try {
      await refreshCatalog(force: true);
    } on Object catch (error, stack) {
      // Every failed re-read is reported, even one a newer read already
      // superseded: it says the browser's device list is failing.
      if (_catalog.hasListener) {
        _catalog.addError(error, stack);
      } else {
        // Only the camera catalog or the running graph holds the watch, and a
        // broadcast controller drops an error nobody listens to.
        _log.warning(
          'Re-reading the browser devices after devicechange failed.',
          error,
          stack,
        );
      }
    }
    try {
      onDeviceChange();
    } on Object catch (error, stack) {
      // Called from an unawaited future: a throw would be an unhandled error.
      _log.warning('Handling devicechange failed.', error, stack);
    }
  }

  static final _log = Logger('FlutterAiCommunicationsWeb');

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
