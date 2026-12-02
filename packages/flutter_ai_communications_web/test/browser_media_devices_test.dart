@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_ai_communications_web/flutter_ai_communications_web.dart';
import 'package:flutter_ai_communications_web/src/browser_media_devices.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

/// A `MediaDevices` made of a browser `EventTarget`, so `addEventListener`,
/// `removeEventListener` and `dispatchEvent` are the browser's own. It lists
/// two scripted devices and never touches a real one: no `getUserMedia`, no
/// microphone.
final class _FakeMediaDevices {
  _FakeMediaDevices() {
    final addEventListener = _object.getProperty<JSFunction>(
      'addEventListener'.toJS,
    );
    final removeEventListener = _object.getProperty<JSFunction>(
      'removeEventListener'.toJS,
    );
    _object.setProperty(
      'addEventListener'.toJS,
      ((JSString type, JSFunction listener) {
        added.add((type.toDart, listener));
        addEventListener.callAsFunction(_object, type, listener);
      }).toJS,
    );
    _object.setProperty(
      'removeEventListener'.toJS,
      ((JSString type, JSFunction listener) {
        removed.add((type.toDart, listener));
        removeEventListener.callAsFunction(_object, type, listener);
      }).toJS,
    );
    _object.setProperty(
      'enumerateDevices'.toJS,
      (() => Future<JSAny?>.value(_scripted.jsify()).toJS).toJS,
    );
  }

  static const _scripted = [
    {
      'kind': 'audioinput',
      'deviceId': 'mic-1',
      'label': 'USB Headset',
      'groupId': 'usb',
    },
    {
      'kind': 'audiooutput',
      'deviceId': 'spk-1',
      'label': 'USB Headset',
      'groupId': 'usb',
    },
  ];

  final web.EventTarget _target = web.EventTarget();
  JSObject get _object => _target as JSObject;

  final added = <(String, JSFunction)>[];
  final removed = <(String, JSFunction)>[];

  web.MediaDevices get mediaDevices => _object as web.MediaDevices;

  void fireDeviceChange() => _target.dispatchEvent(web.Event('devicechange'));
}

void main() {
  test('the web adapter library compiles for the browser (not constructed: '
      'its AudioContext and getUserMedia are out of scope here)', () {
    expect(FlutterAiCommunicationsWeb, isNotNull);
  });

  test('registers one devicechange listener for any number of subscribers '
      'and removes that same listener on the last cancel', () async {
    final fake = _FakeMediaDevices();
    final source = BrowserMediaDevices(fake.mediaDevices);
    expect(fake.added, isEmpty, reason: 'nothing registers before a listener');

    final first = source.deviceChanges.listen((_) {});
    final second = source.deviceChanges.listen((_) {});
    expect(fake.added.map((call) => call.$1), ['devicechange']);

    await first.cancel();
    expect(fake.removed, isEmpty, reason: 'one subscriber is still listening');

    await second.cancel();
    expect(fake.removed.map((call) => call.$1), ['devicechange']);
    expect(
      identical(fake.removed.single.$2, fake.added.single.$2),
      isTrue,
      reason: 'the listener removed is the exact one added',
    );
  });

  test('delivers each devicechange the browser fires, and none after the '
      'last cancel', () async {
    final fake = _FakeMediaDevices();
    final source = BrowserMediaDevices(fake.mediaDevices);
    var changes = 0;
    final subscription = source.deviceChanges.listen((_) => changes++);

    fake.fireDeviceChange();
    fake.fireDeviceChange();
    await Future<void>.delayed(Duration.zero);
    expect(changes, 2);

    await subscription.cancel();
    fake.fireDeviceChange();
    await Future<void>.delayed(Duration.zero);
    expect(changes, 2, reason: 'the listener is gone');
  });

  test('does not assign ondevicechange, so the host keeps that slot', () async {
    final fake = _FakeMediaDevices();
    final host = ((web.Event _) {}).toJS;
    fake.mediaDevices.ondevicechange = host;

    final source = BrowserMediaDevices(fake.mediaDevices);
    final subscription = source.deviceChanges.listen((_) {});
    expect(
      identical(fake.mediaDevices.ondevicechange, host),
      isTrue,
      reason: 'the host handler is still the one assigned',
    );
    await subscription.cancel();
    expect(
      identical(fake.mediaDevices.ondevicechange, host),
      isTrue,
      reason: 'cancel leaves the host handler alone',
    );
  });

  test('enumerateDevices maps what the browser lists', () async {
    final fake = _FakeMediaDevices();
    final devices = await BrowserMediaDevices(
      fake.mediaDevices,
    ).enumerateDevices();
    expect(devices.map((d) => (d.kind, d.deviceId, d.label, d.groupId)), [
      ('audioinput', 'mic-1', 'USB Headset', 'usb'),
      ('audiooutput', 'spk-1', 'USB Headset', 'usb'),
    ]);
  });
}
