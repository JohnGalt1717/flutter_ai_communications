# Changelog

## Unreleased

* `Endpoint.osDefault` is set on the Windows catalog for the communications default of each flow, so a default-device change changes the catalog (#141).
* The Bluetooth identity is read again on every pushed endpoint change (`BluetoothIdentitySource.refresh`), so a headset that connects later gets its alias and form factor (#142, Windows).

## 0.0.1

* Initial Windows adapter. WASAPI via Dart FFI.
* Fix: the audio device watch is native (`audio_device_watch.cpp`, one event per burst on an EventChannel) instead of a `NativeCallable.isolateLocal` `IMMNotificationClient`, whose first default-device change aborted the whole process (`Cannot invoke native callback outside an isolate`, #140). No polling.
