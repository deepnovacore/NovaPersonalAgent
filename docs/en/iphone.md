# Use Nova on iPhone & Android (NovaCore)

The mobile app **NovaCore** (`clients/flutter`) supports both **iOS and Android**. Models, memory, to-dos, the diary and scheduled tasks run on the phone, with no computer or server needed. The interface is available in English and Chinese.

To share one Space between the phone and other devices (another phone or a computer), see [Multiple devices](multi-device.md): show a QR code under **Settings › Devices › Add device**, tap **Scan to join** on the new device, and compare the six digits. Every device keeps the whole Space and works offline.

## What it offers

| Capability | Notes |
|---|---|
| Text chat | Runs on the phone |
| Dictation into the composer (hold to speak, then edit and send) | Transcribed with the speech recognition set up on the phone; never sent automatically |
| Realtime voice | Yes |
| Tasks and scheduled tasks | Run on the phone; in a multi-device Space one device handles background work (see [Multiple devices](multi-device.md#who-does-background-work)) |
| Timeline, Profile, News, To-dos, Ideas, Goals | From local data; synced between devices in a multi-device Space |
| Connectors | Connectors page on the phone |
| Phone control on a virtual screen | Android only |
| Memory | Kept in the Space; ask Nova to remember or forget short facts, or add and edit them on the memory page |

## Talk, type, and manage tasks

- **Text and dictation:** Type in the composer or hold the microphone button, release to transcribe, edit the draft and send.
- **Local memory:** You can explicitly ask Nova to remember or forget short facts; this data is excluded from OS cloud backups. In a multi-device Space, memory syncs between devices encrypted.

## Limits

- There is no continuous phone camera, screen sharing or background wake word.
- With a single device and no saved recovery code, losing the device loses the data. Joining a multi-device Space and saving the recovery code avoids that.

## NearSide under the hood

The table below maps each claim to the code that implements it. Paths are under `clients/flutter/`.

| Piece | iOS | Android / shared |
|---|---|---|
| On-device LLM | `packages/nova_local_ai/ios/…/QwenLoader.swift`, `MiniCPMV/` | `packages/nova_local_ai/android/…/LlmEngine.kt` |
| Model catalog | `assets/local_models/catalog.json` (13 models, RAM floors per platform) | shared |
| Offline call | `lib/voice/cascaded/cascaded_voice_provider.dart`, `vad_endpointing.dart` | `packages/nova_local_ai/lib/src/{speech,vad}.dart` |
| Linux | `ios/Runner/NovaWorkspaceBridge.swift`, `ios/Vendor/OpenMinis/` | `android/…/LinuxWorkspaceHost.kt` (PRoot) |
| Browser | `ios/Runner/BrowserWebHost.swift`, `lib/ui/browser_pip.dart` | `android/…/BrowserWebHost.kt` |
| Drive the phone | `ios/Runner/SendToNovaIntent.swift`, `ios/NovaShareExtension/` | `android/…/phone/a11y/`, `calls/NovaInCallService.kt` |
| Memory | `lib/memory/local_memory_observer.dart`, `lib/context/` | shared |
| Photos | `ios/Runner/PhotoInsight.swift` | on-device VLM |

**The trade-offs, honestly.** iSH emulates x86 in user space without JIT, so the shell is slow. Expect seconds per step, not milliseconds. MLX runs only while the app is in the foreground. The on-device models chat but do not call tools.
