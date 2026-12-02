import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'media_devices_source.dart';

/// [MediaDevicesSource] over the browser's `navigator.mediaDevices`.
final class BrowserMediaDevices implements MediaDevicesSource {
  /// Reads [devices], or `navigator.mediaDevices` when it is null. The default
  /// is read at use, not at construction, so an insecure page (no
  /// `mediaDevices`) fails where the catalog is used, not when the plugin
  /// registers.
  BrowserMediaDevices([web.MediaDevices? devices]) : _devices = devices;

  final web.MediaDevices? _devices;

  late final StreamController<void> _changes = StreamController<void>.broadcast(
    onListen: _register,
    onCancel: _unregister,
  );
  JSFunction? _registered;

  web.MediaDevices get _target => _devices ?? web.window.navigator.mediaDevices;

  @override
  Stream<void> get deviceChanges => _changes.stream;

  @override
  Future<List<WebMediaDevice>> enumerateDevices() async {
    final devices = (await _target.enumerateDevices().toDart).toDart;
    return [
      for (final device in devices)
        WebMediaDevice(
          kind: device.kind,
          deviceId: device.deviceId,
          label: device.label,
          groupId: device.groupId,
        ),
    ];
  }

  void _register() {
    final listener = ((web.Event _) => _changes.add(null)).toJS;
    _registered = listener;
    _target.addEventListener('devicechange', listener);
  }

  void _unregister() {
    final listener = _registered;
    if (listener == null) {
      return;
    }
    _registered = null;
    _target.removeEventListener('devicechange', listener);
  }
}
