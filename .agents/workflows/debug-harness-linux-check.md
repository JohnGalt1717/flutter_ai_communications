# Debug harness: Linux runner check (no real device opened)

Proves, on a Linux head, that a Session on the injected microphone and silent output opens no real audio device (ADR-0035). Run it before trusting a harness change, and stop the app at once if a real device shows up.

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
