# Debug harness: Linux runner check (no real device opened)

Proves, on a Linux head, that a Session on the injected microphone and silent output opens no real audio device, that the injected camera opens no `/dev/video*` node, and that the injected screen captures no display (ADR-0035). Run it before trusting a harness change, and stop the app at once if a real device shows up.

## Load first

`device-agent-lens` (attach with `flutter_agent_lens`). Read ADR-0035. `free -g`: pause below 8 GiB available.

## Run

1. Record the audio clients that exist before FAC starts: `pactl list short source-outputs` and `pactl list short sink-inputs`. Note them; they are not FAC's.
2. From `example/`: `flutter run -d linux --vm-service-port=50005`. The example installs the harness under `kDebugMode`.
3. Make Sessions inject-only before the lobby opens a real one: `ext.fac.override virtualOnly=true`. Or, in the example, rank the injected pair first in the Host preference editor (`pref-row-up-fac-debug-injected-out` until it is first, then `pref-apply`) and press `lobby-join`.
4. Check: `ext.fac.info` answers `virtualSession: true`.
5. `pactl list short source-outputs` and `pactl list short sink-inputs` again. **Expected: the same lines as step 1, and none that name this app** (`flutter_ai_communications_example`, `Flutter`, or a Pulse client opened by the process). A new source-output or sink-input for the app is a real device: stop the app (`q` in the `flutter run` terminal), and report the line.
6. Inject and read back without a device: `ext.fac.inject data=<base64 PCM16 mono 24 kHz>`, then `ext.fac.playback offset=0`. The played bytes come from the Playback tap, not a speaker.
7. Real Session control: `ext.fac.override clear=true`, restart the lobby (Reset in the editor, then Join). Now `pactl` shows the app's client again, which proves the check can see one.

## Notes

- A real lobby Session runs before step 3 unless the override or a saved preference is in place at start. Keep step 1 and step 5 around it, or start the app with the injected pair already first in the saved preference.
- `pactl` names the client by the application name Pulse reports; compare against step 1, not against a fixed string.
- Nothing here changes device volume or plays audio.

## Camera and screen (the injected camera and the injected screen)

The host may have a real camera (`ls /dev/video*`) and a live desktop. The app window is the example's own; nothing below may capture the desktop or open a camera. **Start the example locked virtual-only** so not even the lobby's first Session can open a real device:

1. `ls /dev/video* 2>/dev/null`, `fuser /dev/video* 2>&1`, `lsof /dev/video* 2>&1`: record who holds the nodes now (the three are empty on a head nobody uses). Start `dbus-monitor --session "destination='org.freedesktop.portal.Desktop'"` in a second shell and leave it running (a screen capture on Wayland goes through the xdg-desktop-portal ScreenCast interface, so any `org.freedesktop.portal.ScreenCast` or `org.freedesktop.portal.Request` call from the app is a real capture).
2. From `example/`: `flutter run -d linux --dart-define=FAC_DEBUG_VIRTUAL_ONLY=true --vm-service-port=50005`. The define can only narrow the harness: it starts virtual-only and locks the override, so no real camera, microphone or screen is reachable. (For one real microphone and an injected screen, instead start without the define and `ext.fac.override injectedScreen=true injectedCamera=true` before the lobby is joined.)
3. `ext.fac.info`: `override.virtualOnly: true` (or `injectedCamera`/`injectedScreen: true`), `virtualCameraId`, `virtualScreenId`.
4. In the example join the lobby, turn the camera on (`camera-pick`, then the injected camera) and Share the injected screen (`screen-share`, then `screen-source-fac-debug-injected-screen`). `ext.fac.info` shows `cameraPath` and `screenPath` set and `cameraFramesPushed` and `screenFramesPushed` counting up.
5. Check: `fuser -v /dev/video* 2>&1` and `lsof -p <pid> | grep -E '/dev/video|pipewire|X11'`: **no `/dev/video*` held by the app**; the dbus-monitor shell shows **no ScreenCast or Request call** from the app (`XGetImage` on the root window cannot be seen from outside, so the plugin's `StartInjected` also never opens an X display: `lsof -p <pid>` shows no `X11-unix` socket opened by the screen graph; GTK's own connection for the window is the app's). Any hit is a real device: stop the app (`q`) and report the line.
6. Inject a frame and see it: `ext.fac.injectCamera data=<base64 PNG> kind=png` (a few hundred bytes of PNG fits inline), then `ext.fac.injectScreen` the same. The Video surface shows it; `ext.fac.injectCamera clear=true` goes back to the counter pattern (a row of 16 black and white squares along the top edge counts frames).
7. Control, so the check can see a real device: a normal run without the define, camera on a real camera. Now `fuser /dev/video0` names the app. Stop it again.

Stop at once and report if any step shows a real device. This check was not run on the machine that wrote the change (it has `/dev/video0` and `/dev/video1` and a live desktop and no headless X server); the fake-adapter tests count every real adapter call (zero) and the Linux channel tests prove the injected path calls no device method.
