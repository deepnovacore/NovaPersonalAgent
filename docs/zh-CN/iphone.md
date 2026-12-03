# 在 iPhone 与 Android 上使用 Nova（NovaCore）

移动端应用 **NovaCore**（`clients/flutter`）同时支持 **iOS 与 Android**。模型、记忆、待办、日记和定时任务都在手机上运行，不依赖电脑或服务器。界面支持中文与英文。

想让手机和别的设备（另一部手机或电脑）共用一个空间，见 [多设备](multi-device.md)：在 **设置 › 设备 › 添加设备** 出示二维码，新设备点 **扫码加入**，核对 6 位数字后即可加入。每台设备都保存完整数据，离线照常使用。

## 能做什么

| 能力 | 说明 |
|---|---|
| 文字对话 | 在手机上运行 |
| 听写输入（按住说话，编辑后发送） | 使用手机上配置的语音识别转成草稿，不会自动发送 |
| 实时语音 | 支持 |
| 任务与定时任务 | 在手机上运行；加入多设备空间后，后台工作由一台设备负责（见 [多设备](multi-device.md#后台工作由谁做)） |
| 时间线、个人资料、资讯、待办、想法、目标 | 来自本地数据；多设备空间里各设备同步 |
| 连接器 | 手机上的连接器页面 |
| 虚拟屏幕上的手机操作 | 仅 Android |
| 记忆 | 保存在空间里；可让 Nova 记住或忘记简短事实，也可在记忆页手动添加和修改 |

## 对话、输入与任务

- **文字与听写：** 可直接在输入框打字，也可按住麦克风按钮说话，松开后转为文字，编辑草稿后再发送。
- **本地记忆：** 你可以明确要求 Nova 记住或忘记简短事实；数据已排除出系统云备份。多设备空间里记忆在设备之间加密同步。

## 使用限制

- 暂不支持持续的手机摄像头、屏幕共享与后台语音唤醒词。
- 只有一台设备且没有保存恢复码时，设备丢失即数据丢失。加入多设备空间并保存恢复码可以避免。

## NearSide 技术拆解

下表给出每条 claim 对应的源码位置，路径都相对于 `clients/flutter/`。

| 模块 | iOS | Android / 两端共用 |
|---|---|---|
| 端侧 LLM | `packages/nova_local_ai/ios/…/QwenLoader.swift`、`MiniCPMV/` | `packages/nova_local_ai/android/…/LlmEngine.kt` |
| 模型目录 | `assets/local_models/catalog.json`（13 个模型，按平台标注最低内存） | 共用 |
| 离线通话 | `lib/voice/cascaded/cascaded_voice_provider.dart`、`vad_endpointing.dart` | `packages/nova_local_ai/lib/src/{speech,vad}.dart` |
| Linux | `ios/Runner/NovaWorkspaceBridge.swift`、`ios/Vendor/OpenMinis/` | `android/…/LinuxWorkspaceHost.kt`（PRoot） |
| 浏览器 | `ios/Runner/BrowserWebHost.swift`、`lib/ui/browser_pip.dart` | `android/…/BrowserWebHost.kt` |
| 操控手机 | `ios/Runner/SendToNovaIntent.swift`、`ios/NovaShareExtension/` | `android/…/phone/a11y/`、`calls/NovaInCallService.kt` |
| 记忆 | `lib/memory/local_memory_observer.dart`、`lib/context/` | 共用 |
| 相册 | `ios/Runner/PhotoInsight.swift` | 端侧 VLM |

**代价也说清楚。** iSH 在用户态模拟 x86，没有 JIT，所以 shell 很慢，每一步要按秒算，不是毫秒。MLX 只能在 App 处于前台时运行。端侧模型只负责聊天，不调用工具。
