# Use Nova on iPhone & Android (NovaCore)

The mobile companion app **NovaCore** (`clients/flutter`) supports both **iOS and Android**. You can run it as a **Client** paired to your desktop/headless Host, or create an independent **Standalone Space** on your phone. The interface is available in English and Chinese.

## Two Space modes

- **Client Space (paired to a Host):** Models, personal memory, connectors, and background executors run on your computer (the fixed Space Host). Your phone displays cached state, sends text chat to the Host when it is online, shows tasks and approvals, and queues edits to your own items when offline.
- **Standalone Space (on-device):** Runs directly on the phone without a desktop Host or relay. Data, workspace files, and local memory stay on the device. A standalone Space cannot be converted into a Client Space in place; switching modes requires creating a new Space.

## Pair a Client Space to your desktop Host

1. On the desktop, open **Settings → Devices** (设置 → 设备). Under **Connection**, keep **Tailscale automatic setup** (or choose **Advanced: existing relay** and enter your self-hosted [relay](../../relay/README.md)), then choose **Create Space**.
2. In **Connect your phone**, choose **Create one-time pairing code** to show a QR code.
3. In NovaCore on iOS or Android, create a Space, choose **Connect to a computer**, and scan the code or paste it.
4. Back on the desktop, **A phone wants to connect** appears by itself. Compare the fingerprint with the one on the phone and choose **It matches, connect**.

The first confirmed phone on a fresh Host becomes the Space **owner**. Only the owner can approve Host actions from the phone and manage Host settings, model keys and Feishu sign-in. You can revoke paired devices from the desktop or CLI at any time. For the full flow and network requirements, see [Space / Host / Client setup and deployment](space-host-client.md).

## What each mode offers

| Capability | Client Space | Standalone Space |
|---|---|---|
| Text chat | Yes, answered by the Host; needs the Host online | Yes, on the phone |
| Dictation into the composer (hold to speak, then edit and send) | Yes; the draft is transcribed with the speech recognition set up on the phone and is never sent automatically | Yes |
| Realtime voice | Yes when the Host's relay serves media: the chat shows a call button. Owner only by default, relayed end-to-end encrypted through the Host's relay; dictation is the fallback | Yes |
| Tasks | View Host tasks and execution activity; continue them on the computer | Run on the phone |
| Approvals of executor actions | Yes, owner only: Allow or Deny on the phone | Not applicable (no Host) |
| Timeline, Profile, News, To-dos, Ideas, Goals | Yes, shown from the Host's data and cached for offline viewing | Yes, from local data |
| Scheduled tasks | Run on the Host | Run on the phone |
| Connectors | Feishu status and, for the owner, its settings; authorize Feishu on the computer. A Phone input & permissions page handles manual submissions | Connectors page on the phone |
| Host model keys and settings | Owner only | Not applicable |
| Phone control on a virtual screen | No | Android only |
| Memory | Held by the Host | Local to the Space; ask Nova to remember or forget short facts |

### Phone camera (`camera.capture`)

A Client has no camera feed. The Host can ask the paired phone for one photo, and only when:

- NovaCore is in the foreground and the request has not expired (at most 60 seconds);
- the system camera permission is granted;
- you take the picture yourself in the system camera screen. Cancelling denies the request.

NovaCore returns one JPEG, scaled to at most 640 px and under 64 KiB, with the prompt the Host supplied (up to 500 characters). Nothing is captured in the background, and a repeated request with the same id does not take a second photo. The same channel carries calendar reads (iOS and Android) and reminder creation (iOS only; Android reports it unsupported).

## Talk, type, and manage tasks

- **Text and dictation:** Type in the composer or hold the microphone button, release to transcribe, edit the draft and send. A Client chat message needs the Host online; if it is offline the send fails and nothing is resent automatically.
- **Tasks and approvals:** Background tasks execute on the Host. When an executor needs confirmation, NovaCore shows the operation and the owner can allow or deny it. An approval that expired or was already handled is reported and nothing runs. Disconnecting or closing the app does not cancel a running task on the Host.
- **Standalone local memory:** In a standalone phone Space, you can explicitly ask Nova to remember or forget short facts; these stay local to that Space and are excluded from OS cloud backups.

## Limits

- Client chat requires the Host to be online; messages are not queued silently when the Host is offline.
- Client Space realtime voice needs the Host online and a relay that serves media, and only the owner can call by default. Without the call button, use dictation. See [Space / Host / Client setup and deployment](space-host-client.md#realtime-voice-optional).
- There is no continuous phone camera, screen sharing or background wake word.
- Host loss means Client Space loss (there is no cloud backup or automatic failover).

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
