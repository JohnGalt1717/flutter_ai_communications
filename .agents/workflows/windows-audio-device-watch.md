# Windows audio device watch

Real-host proof that an OS audio endpoint change reaches the catalog stream by a push, and that the watch survives its own start/stop under a storm of changes. Windows only. Not a CI job: the default playback device must change while the test waits.

## What is under test

`audio_device_watch.cpp` (the Windows plugin) registers `IMMNotificationClient` and queues what MMDevice's own worker thread reports. A message-only window wakes the platform thread, which sends one event per burst on the `flutter_ai_communications/audio_devices` EventChannel. `WasapiDeviceChangeWatch` turns each event into one catalog push. Nothing polls, and nothing calls back into the Dart VM from another thread: a `NativeCallable.isolateLocal` invoked by MMDevice's thread aborts the process (`Cannot invoke native callback outside an isolate`, issue #140).

## Prerequisites

- Windows host, Flutter, Visual Studio C++ tools.
- Two or more active playback endpoints (`pwsh tool/windows-default-audio-device.ps1 list`). A host with no capture endpoint is fine: the default-capture notification carries no device id and is posted all the same.
- No elevation. The default playback device is a per-user setting.

## Push proof

1. Note the current default: `pwsh tool/windows-default-audio-device.ps1 list`.
2. From `example/`, run the test with a log file (it builds the example with the native plugin):

   ```text
   $env:FAC_DEVICE_WATCH_LOG = "$PWD\watch.log"
   flutter test integration_test/windows_audio_device_watch_test.dart -d windows
   ```

3. When `watch.log` shows `WATCH READY`, change the default twice and back:

   ```text
   pwsh tool/windows-default-audio-device.ps1 set "<other device name>"
   pwsh tool/windows-default-audio-device.ps1 set "<original device name>"
   ```

4. Create the file `watch.log.done`. The test ends with `pass` when at least `FAC_DEVICE_WATCH_MIN_PUSHES` (default 2) pushes arrived after the seed, and `watch.log` has one `push #n` line per push.
5. Restore the original default.

The log is the receipt: the seed line, the `push #n` lines (one burst per `set`, a few per change because the OS reports each role) and `end: n pushes after the seed (app alive)`.

## Lifetime proof

Start and stop the native watch 150 times while the default changes about every 120 ms:

```text
$env:FAC_DEVICE_WATCH_LOG = "$PWD\watch.log"
$env:FAC_DEVICE_WATCH_CYCLES = '150'
flutter test integration_test/windows_audio_device_watch_test.dart -d windows
# in a second terminal, once the log shows CYCLES READY (the storm restores the original default when it ends):
pwsh tool/windows-default-audio-device.ps1 storm 120 130
# when the log shows AFTER READY, within 20 s, change the default once more:
pwsh tool/windows-default-audio-device.ps1 set "<other device name>"
```

Pass: `end: 150 cycles, <n> pushes (app alive)` and `a change after the cycles was pushed` (the test waits 20 s after `AFTER READY` for that change, so flip the default then, not before). A crash, a hang or a lost watch fails it. Restore the original default afterwards.
