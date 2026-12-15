# Use NearSide on your phone

The mobile app **NearSide** (`clients/flutter`) supports both **iOS and Android**. Models, memory, to-dos, the diary and scheduled tasks run on the phone, with no computer or server needed. The interface is available in English and Chinese.

To share one Space between the phone and other devices (another phone or a computer), see [Multiple devices](multi-device.md): show a QR code under **Settings › Devices › Add device**, scan it or paste the invitation link on the new device, and compare the six digits. Every device keeps the whole Space and works offline.

## What it offers

| Capability | Notes |
|---|---|
| Text chat | Runs on the phone; deleting takes effect at once with a few seconds to undo, instead of asking first, and approvals are answered right in the message |
| Dictation into the composer (hold to speak, then edit and send) | Transcribed with the speech recognition set up on the phone; never sent automatically |
| Realtime voice | Yes; without a voice service of your own, an experience code can lend the gateway's voice; see [Experience code](experience-code.md) |
| Avatar video calls | For experience-code users; see [Experience code](experience-code.md) |
| Tasks and scheduled tasks | Run on the phone; in a multi-device Space you can pick the device for a task, and one device handles background work (see [Multiple devices](multi-device.md#who-does-background-work)) |
| Reminders | "Remind me…" becomes a to-do with a reminder time that rings on every device, even with the app closed; see [Reminders](reminders.md) |
| Days and widgets | The **Days** tab lays out the timeline and to-dos by day; iOS and Android both have home-screen widgets; see [Days and widgets](days-and-widgets.md) |
| Proactive messages | NearSide picks a time slot to tell you what is worth knowing; needs a computer handling background work in a multi-device Space; see [Proactive messages](proactive-messages.md) |
| Timeline, Profile, News, To-dos, Ideas, Goals | From local data; synced between devices in a multi-device Space |
| Connectors | Connectors page on the phone; on iOS also Apple Maps, Apple Music and Alarms, usable once connected |
| Skills | Add custom skills in **Settings › Skills**; rarely used tools load on demand as skills |
| Local web server | iOS: NearSide can start a web server in the phone's Linux and open it in the built-in browser, for up to 30 minutes |
| Phone control on a virtual screen | Android only |
| Memory | Kept in the Space; ask NearSide to remember or forget short facts, or add and edit them on the memory page |

## Talk, type, and manage tasks

- **Text and dictation:** Type in the composer or hold the microphone button, release to transcribe, edit the draft and send. A message that did not go out stays in the chat, where you can resend or copy it.
- **Local memory:** You can explicitly ask NearSide to remember or forget short facts; this data is excluded from OS cloud backups. In a multi-device Space, memory syncs between devices encrypted.

## Limits

- There is no continuous phone camera, screen sharing or background wake word.
- With a single device and no saved recovery code, losing the device loses the data. Joining a multi-device Space and saving the recovery code avoids that.
- A phone used on its own does not send proactive messages.

## NearSide under the hood

The table below maps each claim to the code that implements it. Paths are under `clients/flutter/`.

| Piece | iOS | Android / shared |
|---|---|---|
| On-device LLM | `packages/nova_local_ai/ios/…/QwenLoader.swift` | `packages/nova_local_ai/android/…/LlmEngine.kt` |
| Model catalog | `assets/local_models/catalog.json` (11 models: 6 chat, 3 speech recognition, 2 speech synthesis; RAM floors per platform) | shared |
| Offline call | `lib/voice/cascaded/cascaded_voice_provider.dart`, `vad_endpointing.dart` | `packages/nova_local_ai/lib/src/{speech,vad}.dart` |
| Linux | `ios/Runner/NovaWorkspaceBridge.swift`, `ios/Vendor/OpenMinis/` | `android/…/LinuxWorkspaceHost.kt` (PRoot) |
| Browser | `ios/Runner/BrowserWebHost.swift`, `lib/ui/browser_pip.dart` | `android/…/BrowserWebHost.kt` |
| Drive the phone | `ios/Runner/SendToNovaIntent.swift`, `ios/NovaShareExtension/` | `android/…/phone/a11y/`, `calls/NovaInCallService.kt` |
| Memory | `lib/memory/local_memory_observer.dart`, `lib/context/` | shared |
| Photos | `ios/Runner/PhotoInsight.swift` (Apple Vision tags on the phone) | not supported |

**The trade-offs, honestly.** iSH emulates x86 in user space without JIT, so the shell is slow. Expect seconds per step, not milliseconds. MLX runs only while the app is in the foreground. On-device models are mainly for chat and reading pictures: whether one can call tools or run tasks depends on the model (see `capabilities` in the catalog), and the MLX models on iOS do not call tools.

## Build from source

**iOS (17+, on a device):**

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
xcodebuild -downloadComponent MetalToolchain        # MLX needs the Metal toolchain
# The runtime's offline Python/document set is baked in Docker: start Docker, then pull the pinned image (the build never pulls it)
docker pull --platform linux/arm64 alpine:3.21.0@sha256:21dc6063fd678b478f57c0e13f47560d0ea4eeba26dfc947b2a4f81f686b9f45
export NOVA_LINUX_ROOT="$HOME/build/nearside/ios"   # keep build outputs on internal storage
python3 clients/flutter/tool/linux/ios/build_runtime.py --output-root "$NOVA_LINUX_ROOT" --sdk iphoneos
cd clients/flutter && flutter pub get
open ios/Runner.xcworkspace                         # set your team, pass NOVA_LINUX_ROOT, run on the device
```

Building the iSH runtime requires Docker (daemon running, storage on internal disk) with the pinned image above, plus Meson, Ninja, `ld.lld`, and libarchive; if Docker is not on your PATH, add `--docker /absolute/path/to/docker` ([details](../../clients/flutter/tool/linux/ios/README.md), [document set](../../clients/flutter/tool/linux/documents/README.md)). TestFlight Release archives use `clients/flutter/tool/ios/archive_testflight.sh`.

**Android (arm64):**

The APK must include the Linux runtime (PRoot + Alpine), or packaging fails. Build the runtime from the repository root first, then point Gradle at its output:

```bash
# start Docker and pull the pinned image (the build never pulls it)
docker pull --platform linux/arm64 alpine:3.22.2@sha256:4b7ce07002c69e8f3d704a9c5d6fd3053be500b7f1c69fc0d80990c2ad8dd412
export NOVA_SESSION_ROOT="$HOME/build/nearside/android"   # keep build outputs on internal storage
python3 clients/flutter/tool/linux/android/build_runtime.py \
  --session-root "$NOVA_SESSION_ROOT" --ndk "$ANDROID_SDK_ROOT/ndk/<version>"
export NOVA_ANDROID_LINUX_RUNTIME="$NOVA_SESSION_ROOT/android/linux-runtime"
cd clients/flutter && flutter pub get
flutter build apk --release --target-platform android-arm64
```

The script verifies pinned downloads, builds PRoot and the other native helpers from source, and prints the path to set as `NOVA_ANDROID_LINUX_RUNTIME` when done ([details](../../clients/flutter/tool/linux/android/README.md)).

**Tests:** `flutter analyze && flutter test`; for the Android native parts, run `./gradlew :phone-core:test :app:testDebugUnitTest :nova_audio:testDebugUnitTest` in `clients/flutter/android`.
