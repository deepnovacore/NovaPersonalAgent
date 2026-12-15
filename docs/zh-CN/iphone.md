# 在手机上使用 NearSide

移动端应用 **NearSide**（`clients/flutter`）同时支持 **iOS 与 Android**。模型、记忆、待办、日记和定时任务都在手机上运行，不依赖电脑或服务器。界面支持中文与英文。

想让手机和别的设备（另一部手机或电脑）共用一个空间，见 [多设备](multi-device.md)：在 **设置 › 设备 › 添加设备** 出示二维码，新设备扫码或粘贴邀请链接，核对 6 位数字后即可加入。每台设备都保存完整数据，离线照常使用。

## 能做什么

| 能力 | 说明 |
|---|---|
| 文字对话 | 在手机上运行；删除立即生效，几秒内可以撤销，不再弹确认框；需要批准的操作直接在消息里批 |
| 听写输入（按住说话，编辑后发送） | 使用手机上配置的语音识别转成草稿，不会自动发送 |
| 实时语音 | 支持；没有自己的语音服务时，可以用体验码借用网关的语音，见 [体验码](experience-code.md) |
| 数字人视频通话 | 体验码用户可用，见 [体验码](experience-code.md) |
| 任务与定时任务 | 在手机上运行；加入多设备空间后，可以选在哪台设备做，后台工作由一台设备负责（见 [多设备](multi-device.md#后台工作由谁做)） |
| 提醒 | "提醒我…"会变成带提醒时间的待办，到点在每台设备上响，App 关着也响，见 [提醒](reminders.md) |
| 朝暮与小组件 | 「朝暮」页按天排列时间线和待办；iOS 与 Android 都有桌面小组件，见 [朝暮与小组件](days-and-widgets.md) |
| 主动消息 | NearSide 挑时段主动告诉你值得注意的事，需要多设备空间里有电脑负责后台工作，见 [主动消息](proactive-messages.md) |
| 时间线、个人资料、资讯、待办、想法、目标 | 来自本地数据；多设备空间里各设备同步 |
| 连接器 | 手机上的连接器页面；iOS 另有 Apple 地图、Apple 音乐与闹钟，连接后才能用 |
| 技能 | **设置 › 技能** 里可以添加自定义技能；不常用的工具按需以技能加载 |
| 本地网页服务 | iOS：NearSide 可以在本机 Linux 里启动一个网页服务并用内置浏览器打开，最多保持 30 分钟 |
| 虚拟屏幕上的手机操作 | 仅 Android |
| 记忆 | 保存在空间里；可让 NearSide 记住或忘记简短事实，也可在记忆页手动添加和修改 |

## 对话、输入与任务

- **文字与听写：** 可直接在输入框打字，也可按住麦克风按钮说话，松开后转为文字，编辑草稿后再发送。没发出去的消息会留在对话里，可以重发或复制。
- **本地记忆：** 你可以明确要求 NearSide 记住或忘记简短事实；数据已排除出系统云备份。多设备空间里记忆在设备之间加密同步。

## 使用限制

- 暂不支持持续的手机摄像头、屏幕共享与后台语音唤醒词。
- 只有一台设备且没有保存恢复码时，设备丢失即数据丢失。加入多设备空间并保存恢复码可以避免。
- 单独使用一部手机时不会发主动消息。

## NearSide 技术拆解

下表给出每条 claim 对应的源码位置，路径都相对于 `clients/flutter/`。

| 模块 | iOS | Android / 两端共用 |
|---|---|---|
| 端侧 LLM | `packages/nova_local_ai/ios/…/QwenLoader.swift` | `packages/nova_local_ai/android/…/LlmEngine.kt` |
| 模型目录 | `assets/local_models/catalog.json`（11 个模型：6 个对话模型、3 个语音识别、2 个语音合成，按平台标注最低内存） | 共用 |
| 离线通话 | `lib/voice/cascaded/cascaded_voice_provider.dart`、`vad_endpointing.dart` | `packages/nova_local_ai/lib/src/{speech,vad}.dart` |
| Linux | `ios/Runner/NovaWorkspaceBridge.swift`、`ios/Vendor/OpenMinis/` | `android/…/LinuxWorkspaceHost.kt`（PRoot） |
| 浏览器 | `ios/Runner/BrowserWebHost.swift`、`lib/ui/browser_pip.dart` | `android/…/BrowserWebHost.kt` |
| 操控手机 | `ios/Runner/SendToNovaIntent.swift`、`ios/NovaShareExtension/` | `android/…/phone/a11y/`、`calls/NovaInCallService.kt` |
| 记忆 | `lib/memory/local_memory_observer.dart`、`lib/context/` | 共用 |
| 相册 | `ios/Runner/PhotoInsight.swift`（Apple Vision 在本机打标签） | 暂不支持 |

**代价也说清楚。** iSH 在用户态模拟 x86，没有 JIT，所以 shell 很慢，每一步要按秒算，不是毫秒。MLX 只能在 App 处于前台时运行。端侧模型以聊天和读图为主：能不能调用工具、执行任务因模型而异（见模型目录里的 `capabilities`），iOS 上的 MLX 模型不调用工具。

## 从源码构建

**iOS（17+ 真机）：**

```bash
git clone https://github.com/deepnovacore/NovaPersonalAgent.git
cd NovaPersonalAgent
xcodebuild -downloadComponent MetalToolchain        # MLX 需要 Metal 工具链
# 运行时里的离线 Python/文档环境在 Docker 里烘焙：先启动 Docker，再预拉固定镜像（构建不会自动拉取）
docker pull --platform linux/arm64 alpine:3.21.0@sha256:21dc6063fd678b478f57c0e13f47560d0ea4eeba26dfc947b2a4f81f686b9f45
export NOVA_LINUX_ROOT="$HOME/build/nearside/ios"   # 构建产物放在本机内置存储
python3 clients/flutter/tool/linux/ios/build_runtime.py --output-root "$NOVA_LINUX_ROOT" --sdk iphoneos
cd clients/flutter && flutter pub get
open ios/Runner.xcworkspace                         # 选你的 team，传入 NOVA_LINUX_ROOT，装到真机
```

编译 iSH 运行时需要预先准备 Docker（守护进程在运行，存储在本机内置磁盘）、上面的固定镜像，以及 Meson、Ninja、`ld.lld` 与 libarchive；Docker 不在 PATH 上时加 `--docker /绝对路径/docker`（[详情](../../clients/flutter/tool/linux/ios/README.md)、[文档环境](../../clients/flutter/tool/linux/documents/README.md)）。TestFlight 发布归档脚本位于 `clients/flutter/tool/ios/archive_testflight.sh`。

**Android（arm64）：**

安装包必须带上 Linux 运行时（PRoot + Alpine），否则打包会失败。先在仓库根目录编译运行时，再把输出目录告诉 Gradle：

```bash
# 启动 Docker，预拉固定镜像（构建不会自动拉取）
docker pull --platform linux/arm64 alpine:3.22.2@sha256:4b7ce07002c69e8f3d704a9c5d6fd3053be500b7f1c69fc0d80990c2ad8dd412
export NOVA_SESSION_ROOT="$HOME/build/nearside/android"   # 构建产物放在本机内置存储
python3 clients/flutter/tool/linux/android/build_runtime.py \
  --session-root "$NOVA_SESSION_ROOT" --ndk "$ANDROID_SDK_ROOT/ndk/<版本>"
export NOVA_ANDROID_LINUX_RUNTIME="$NOVA_SESSION_ROOT/android/linux-runtime"
cd clients/flutter && flutter pub get
flutter build apk --release --target-platform android-arm64
```

脚本会校验固定哈希的下载、从源码编译 PRoot 等原生程序，并在结尾打印 `NOVA_ANDROID_LINUX_RUNTIME` 应设的路径（[详情](../../clients/flutter/tool/linux/android/README.md)）。

**测试：** `flutter analyze && flutter test`；Android 原生部分在 `clients/flutter/android` 下运行 `./gradlew :phone-core:test :app:testDebugUnitTest :nova_audio:testDebugUnitTest`。
