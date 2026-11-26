# Call audio probe (stage 0)

Experimental. Answers one question before any app work: on an unrooted phone, can a
shell-uid process hear the far end of an ongoing cellular call, speak into it, and let
the owner listen along? Uses hidden Android 13+ APIs; not part of the app build.

- It never dials or answers. Place the call by hand, to a second phone you own.
- Call commands refuse to run without an active call, or during an emergency call.
- Recordings are kept only with `--save`, on the device. `./probe.sh clean` deletes them.
- Runs are limited to 120 s. After every command that may mute the call microphone,
  `recover` runs and unmutes it (also if you had muted it yourself).

## Run

```sh
export ANDROID_SERIAL=<serial>     # when several devices are listed
./probe.sh probe                   # no call needed
./probe.sh speech                  # synthesize and push the test voice (macOS `say`)
```

Call the second phone, answer it, then:

| # | Command | Pass when |
|---|---|---|
| 1 | `./probe.sh capture --source=downlink --save` | Talk on phone 2; RMS is clearly above silence and the WAV is phone 2's voice |
| 2 | `./probe.sh inject --wav=/data/local/tmp/nova-call-poc/agent.wav` | A person on phone 2 hears the voice. Logs alone do not count |
| 3 | `./probe.sh inject --mute --wav=...` | Same, while phone 2 no longer hears phone 1's room |
| 4 | `./probe.sh duplex --seconds=20` | Phone 2 hears itself about 1 s later, without gaps. Extra delay over `--delay-ms` is the round trip |
| 5 | `./probe.sh listen --route=a --wav=...` | Phone 1 (headset) hears phone 2 and the agent; phone 2 hears no echo |
| 6 | `./probe.sh listen --route=b --wav=...` | Same, with system playback replaced by our mix |
| 7 | 5 and 6 again on the speaker | Echo judged separately; failing means headset only |
| 8 | `./probe.sh mic --save`, then `--mute --save` | Owner's voice is captured; tells whether private talk is possible |
| 9 | `./probe.sh takeover --wav=...` | Phone 2 alternates between agent and owner, switching within 1 s |
| 10 | Hang up during `inject`; on a new call, kill the probe process | Calls and media sound normal afterwards |

If `--path=api` is silent, retry 2–6 with `--path=assistant`, then `--path=direct`; for
capture use `--source=api`, `downlink` or `call`. `--rate=8000|16000|48000`,
`--local-usage=media|voice`, `--keep-mic` and `--trace` are also accepted.

## Results

### Xiaomi 14 (SM8650, Android 14)

Without a call:

| Check | Result |
|---|---|
| Shell permissions (interception, capture, routing, phone state, record, audio settings) | all granted |
| `isPstnCallAudioInterceptable` | true |
| Telephony output / input device | present |
| Constructing downlink and mic records, assistant and direct tracks | ok |
| Call commands with no call | refused |

With a call: **not run yet**. Steps 1–10 are open; nothing above proves audible audio.
