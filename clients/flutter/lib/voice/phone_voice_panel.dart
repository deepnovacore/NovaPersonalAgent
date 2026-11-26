import 'dart:math' as math;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../agent/phone_run.dart';
import '../ui/theme.dart';
import '../ui/pet_avatar.dart';
import '../ui/pet_clip.dart';
import '../ui/virtual_screen_pip.dart';
import 'phone_voice_session.dart';
import 'voice_companion.dart';

class PhoneVoicePanel extends StatefulWidget {
  const PhoneVoicePanel({
    super.key,
    required this.session,
    required this.petAvatar,
    required this.onSettings,
    required this.onStart,
    this.language = 'zh',
    this.compact = false,
    this.startupError,
    this.onMinimize,
    this.onExpand,
    this.onEnd,
    this.phoneRun,
  });

  /// While a phone task runs on the virtual screen, its live picture is shown
  /// next to the character.
  final PhoneRunTracker? phoneRun;
  final PhoneVoiceSession session;
  final PetAvatarStore petAvatar;
  final VoidCallback onSettings, onStart;
  final VoidCallback? onMinimize, onExpand, onEnd;
  final String language;
  final String? startupError;
  final bool compact;
  @override
  State<PhoneVoicePanel> createState() => _PhoneVoicePanelState();
}

class _PhoneVoicePanelState extends State<PhoneVoicePanel> {
  bool _ending = false;
  String? _actionError;
  PhoneVoiceSession get session => widget.session;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  String get _status => switch (session.status) {
    'connecting' => t('正在连接', 'Connecting'),
    'thinking' => t('正在思考', 'Thinking'),
    'speaking' => t('正在回应', 'Speaking'),
    'muted' => t('麦克风已静音', 'Microphone muted'),
    'error' => t('通话已停止', 'Call stopped'),
    'listening' =>
      session.muted
          ? t('麦克风已静音', 'Microphone muted')
          : session.isUserSpeaking
          ? t('正在听你说', 'Listening to you')
          : t('我在听', 'Listening'),
    _ => t('准备好聊聊', 'Ready to talk'),
  };
  Future<void> _action(Future<void> Function() action) async {
    if (mounted && _actionError != null) setState(() => _actionError = null);
    try {
      await action();
    } catch (_) {
      if (mounted) {
        setState(
          () => _actionError = t('没成功，再试一次？', 'That didn’t work. Try again?'),
        );
      }
    }
  }

  bool get _nativePip =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.iOS &&
      session.active &&
      session.companion is NativeVoiceCompanion;
  Widget _pipSource(double width, double height) => SizedBox(
    width: width,
    height: height,
    child: const UiKitView(viewType: 'nova/voice_pip_source'),
  );

  Future<void> _end() async {
    if (_ending) return;
    setState(() => _ending = true);
    try {
      final stopping = session.stop();
      widget.onEnd?.call();
      await stopping;
    } catch (_) {
      if (mounted) {
        setState(
          () => _actionError = t(
            '挂断没成功，再点一次。',
            'The call didn’t end. Tap once more.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _ending = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => widget.compact ? _compact() : _full(),
  );

  Widget _compact() => Material(
    key: const ValueKey('voice-compact-bar'),
    color: Nova.sheetCell,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(NovaRadius.bubble),
      side: BorderSide(color: Nova.separator),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: widget.onExpand,
      child: Padding(
        padding: const EdgeInsets.only(left: 16, right: 4),
        child: Row(
          children: [
            if (_nativePip)
              _pipSource(72, 48)
            else
              PetAvatar(store: widget.petAvatar, size: 36),
            const SizedBox(width: 10),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _actionError ?? 'Nova · $_status',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Nova.text, fontSize: 13),
                ),
              ),
            ),
            IconButton(
              tooltip: t('返回通话', 'Return to call'),
              onPressed: widget.onExpand,
              color: Nova.text,
              icon: const Icon(LucideIcons.maximize2),
            ),
            IconButton(
              tooltip: session.muted ? t('取消静音', 'Unmute') : t('静音', 'Mute'),
              onPressed: session.active && !_ending
                  ? () => unawaited(_action(session.toggleMute))
                  : null,
              color: session.muted ? Nova.red : Nova.text,
              icon: Icon(session.muted ? LucideIcons.micOff : LucideIcons.mic),
            ),
            IconButton.filled(
              tooltip: t('结束通话', 'End call'),
              onPressed: _ending ? null : () => unawaited(_end()),
              style: IconButton.styleFrom(
                backgroundColor: Nova.red,
                foregroundColor: Nova.onAccent,
              ),
              icon: const Icon(LucideIcons.phoneOff),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _full() => AnnotatedRegion<SystemUiOverlayStyle>(
    value: (Nova.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark)
        .copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: Nova.page,
          systemNavigationBarIconBrightness: Nova.dark
              ? Brightness.light
              : Brightness.dark,
        ),
    child: _fullSurface(),
  );

  Widget _fullSurface() => Material(
    key: const ValueKey('voice-fullscreen'),
    color: Nova.page,
    child: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                IconButton(
                  tooltip: t('收起通话', 'Minimize call'),
                  onPressed: widget.onMinimize,
                  icon: Icon(LucideIcons.chevronDown, color: Nova.secondary),
                ),
                if ((defaultTargetPlatform == TargetPlatform.android ||
                        session.floatingSupported) &&
                    session.active)
                  IconButton(
                    tooltip: t('悬浮通话', 'Float call'),
                    icon: const Icon(LucideIcons.pictureInPicture2),
                    onPressed: () => _action(() async {
                      final shown = await session.minimizeToFloating();
                      if (!shown && mounted) {
                        setState(
                          () => _actionError = t(
                            defaultTargetPlatform == TargetPlatform.iOS
                                ? '画中画暂不可用，通话仍在继续。请稍后重试。'
                                : '请允许 Nova 显示在其他应用上层，然后返回点击悬浮通话。',
                            defaultTargetPlatform == TargetPlatform.iOS
                                ? 'Picture in Picture is unavailable. Your call continues; try again shortly.'
                                : 'Allow Nova to display over other apps, then return and tap Float call.',
                          ),
                        );
                      }
                    }),
                  ),
                Expanded(
                  child: _nativePip
                      ? Center(child: _pipSource(110, 58))
                      : Text(
                          'Nova',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Nova.text,
                            fontSize: 17,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                ),
                IconButton(
                  tooltip: t('语音设置', 'Voice settings'),
                  onPressed: session.active || session.connecting
                      ? null
                      : widget.onSettings,
                  icon: const Icon(LucideIcons.slidersHorizontal, size: 21),
                ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final short = constraints.maxHeight < 360;
                final wide = constraints.maxWidth >= 560;
                Widget stage(PhoneRun? screen) => Column(
                  children: [
                    SizedBox(
                      height: short
                          ? 112
                          : screen != null && !wide
                          ? 88
                          : (constraints.maxHeight * .43).clamp(190.0, 270.0),
                      width: double.infinity,
                      child: ValueListenableBuilder<double>(
                        valueListenable: session.audioLevel,
                        builder: (context, level, _) => VoicePetVisual(
                          petAvatar: widget.petAvatar,
                          status:
                              widget.startupError != null ||
                                  session.error != null
                              ? 'error'
                              : session.muted
                              ? 'muted'
                              : session.status,
                          inputLevel: session.muted ? 0 : level,
                          isUserSpeaking: session.isUserSpeaking,
                          isPlaying: session.isPlaying,
                        ),
                      ),
                    ),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _status,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Nova.secondary,
                          fontSize: 13,
                          fontWeight: FontWeight.w400,
                          letterSpacing: .6,
                        ),
                      ),
                    ),
                  ],
                );
                Widget visual(PhoneRun? run) {
                  final tracker = widget.phoneRun;
                  if (tracker == null || run == null) return stage(null);
                  final screen = VirtualScreenView(
                    key: const ValueKey('voice-virtual-screen'),
                    tracker: tracker,
                    run: run,
                    language: widget.language,
                    maxWidth: wide ? 180 : 110,
                    maxHeight: wide ? 300 : 120,
                  );
                  return wide
                      ? Row(
                          key: const ValueKey('voice-pet-and-screen-row'),
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(child: stage(run)),
                            const SizedBox(width: 24),
                            screen,
                          ],
                        )
                      : Column(
                          key: const ValueKey('voice-pet-and-screen-column'),
                          children: [
                            stage(run),
                            const SizedBox(height: 8),
                            screen,
                          ],
                        );
                }

                Widget content(PhoneRun? run) => SingleChildScrollView(
                  key: const ValueKey('voice-call-content'),
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(
                    children: [
                      SizedBox(
                        height: short || (run != null && !wide)
                            ? 0
                            : constraints.maxHeight * .10,
                      ),
                      visual(run),
                      const SizedBox(height: 28),
                      SizedBox(
                        key: const ValueKey('voice-captions'),
                        // Beside a narrow phone's virtual screen the captions
                        // give up height so the end of the content stays near.
                        height: short
                            ? 116
                            : (run != null && !wide)
                            ? 96
                            : 164,
                        width: double.infinity,
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Text(
                                session.captionText.isEmpty
                                    ? t('实时字幕', 'Live captions')
                                    : session.captionIsUser
                                    ? t('你', 'You')
                                    : 'Nova',
                                style: TextStyle(
                                  color: Nova.secondary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w400,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                session.captionText.isEmpty
                                    ? t(
                                        '说话后，文字会显示在这里。',
                                        'Your conversation will appear here.',
                                      )
                                    : session.captionText,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w400,
                                  height: 1.65,
                                  color: session.captionText.isEmpty
                                      ? Nova.tertiary
                                      : Nova.text,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (session.error != null ||
                          _actionError != null ||
                          widget.startupError != null)
                        _notice(
                          _actionError ??
                              widget.startupError ??
                              switch (session.error) {
                                'audio_playback_stalled' => t(
                                  '音频播放暂时卡住，请重新开始通话。',
                                  'Audio playback stalled. Please restart the call.',
                                ),
                                'audio_capture_stalled' => t(
                                  '音频采集暂时卡住，请重新开始通话。',
                                  'Audio capture stalled. Please restart the call.',
                                ),
                                'audio_stopped' || 'audio_failed' => t(
                                  '手机音频已中断，请重新开始通话。',
                                  'Device audio was interrupted. Please restart the call.',
                                ),
                                'microphone_denied' => t(
                                  '麦克风没有权限。去系统设置里允许 NovaCore 使用麦克风，再重新开始通话。',
                                  'Microphone permission was denied. Allow NovaCore to use the microphone in system settings.',
                                ),
                                'connection_http_401' => t(
                                  '语音服务不认这把钥匙，去语音设置检查一下密钥。\n详情：HTTP 401',
                                  'The voice service didn’t accept the key. Check it in voice settings.\nDetails: HTTP 401',
                                ),
                                'connection_http_403' => t(
                                  '语音服务拒绝访问（HTTP 403），请检查密钥的权限、服务地区和模型访问权限。',
                                  'Voice access denied (HTTP 403). Check key permissions, service region and model access.',
                                ),
                                'connection_http_404' => t(
                                  '语音服务地址或模型不存在（HTTP 404），请检查语音配置。',
                                  'Voice endpoint or model not found (HTTP 404). Check voice settings.',
                                ),
                                'connection_http_429' => t(
                                  '语音服务限流或额度不足（HTTP 429），请检查额度或稍后重试。',
                                  'Voice rate limit or quota exceeded (HTTP 429). Check quota or retry later.',
                                ),
                                'connection_network_failed' => t(
                                  '连不上语音服务，看看手机网络或代理。\n详情：connection_network_failed',
                                  'I can’t reach the voice service. Check the network or proxy.\nDetails: connection_network_failed',
                                ),
                                'connection_tls_failed' => t(
                                  '和语音服务的安全连接没建立起来，检查一下手机时间或代理。\n详情：connection_tls_failed',
                                  'The secure connection to the voice service failed. Check the phone’s clock or proxy.\nDetails: connection_tls_failed',
                                ),
                                'connection_timeout' || 'setup_timeout' => t(
                                  '连接语音服务超时，请检查网络后重试（${session.error}）。',
                                  'Voice connection timed out. Check your connection and retry (${session.error}).',
                                ),
                                'voice_configuration_invalid' => t(
                                  '语音配置无效，请检查服务地址、模型和密钥（voice_configuration_invalid）。',
                                  'Invalid voice configuration. Check endpoint, model and key (voice_configuration_invalid).',
                                ),
                                'idle_timeout' ||
                                'provider_response_idle_timeout' => t(
                                  '通话因长时间静音已自动结束，可随时重新开始。',
                                  'The call ended after a long silence. Start it again any time.',
                                ),
                                'provider_invalid_value' => t(
                                  '语音服务拒绝了本次请求，请重试或检查模型配置。',
                                  'The voice service rejected this request. Retry or check the model configuration.',
                                ),
                                _ => t(
                                  '电话没接通，看看语音设置后再试。\n详情：${session.error}',
                                  'The call didn’t connect. Check voice settings and try again.\nDetails: ${session.error}',
                                ),
                              },
                        ),
                      if (session.active &&
                          !session.muted &&
                          session.microphoneSilent)
                        _notice(
                          t(
                            '未采集到麦克风声音。请检查屏幕共享、镜像或其他设备占用，关闭后重试。',
                            'No microphone sound detected. Check screen sharing, mirroring, or other device use, then retry.',
                          ),
                        ),
                      if (session.active && !session.supportsVoiceDelegation)
                        _notice(
                          t(
                            '本次通话无法发起任务，可在对话中继续。',
                            'Tasks are unavailable in this call. Continue in chat.',
                          ),
                        ),
                      if (session.delegates != null)
                        ListenableBuilder(
                          listenable: session.delegates!,
                          builder: (context, _) => _task(),
                        ),
                      const SizedBox(height: 12),
                    ],
                  ),
                );

                final tracker = widget.phoneRun;
                return tracker == null
                    ? content(null)
                    : ListenableBuilder(
                        listenable: tracker,
                        builder: (context, _) => content(tracker.activeVirtual),
                      );
              },
            ),
          ),
          _controls(),
        ],
      ),
    ),
  );

  Widget _notice(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(color: Nova.secondary, fontSize: 12, height: 1.4),
    ),
  );

  Widget _control({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
    bool selected = false,
    bool end = false,
    bool start = false,
  }) => Expanded(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filled(
          tooltip: label,
          onPressed: onPressed,
          style: IconButton.styleFrom(
            minimumSize: const Size(50, 50),
            side: end || start || selected
                ? BorderSide.none
                : BorderSide(color: Nova.separator),
            // Starting a call is the one primary action here, so it carries
            // the voice colour; ending carries danger.
            backgroundColor: end
                ? Nova.red
                : start
                ? Nova.voice
                : selected
                ? Nova.wash
                : Nova.sheetCell,
            foregroundColor: end || start
                ? Nova.onAccent
                : selected
                ? Nova.accentInk
                : Nova.text,
            disabledBackgroundColor: Nova.cell,
            disabledForegroundColor: Nova.tertiary,
          ),
          icon: Icon(icon, size: 22),
        ),
        const SizedBox(height: 6),
        Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: Nova.secondary),
        ),
      ],
    ),
  );

  Widget _controls() => Padding(
    padding: const EdgeInsets.fromLTRB(36, 12, 36, 18),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _control(
              label: session.muted ? t('取消静音', 'Unmute') : t('静音', 'Mute'),
              icon: session.muted ? LucideIcons.micOff : LucideIcons.mic,
              selected: session.muted,
              onPressed: session.active
                  ? () => unawaited(_action(session.toggleMute))
                  : null,
            ),
            _control(
              label: session.recordingCompatible
                  ? t('录屏外放', 'Recording speaker')
                  : t('扬声器', 'Speaker'),
              icon: session.speaker ? LucideIcons.volume2 : LucideIcons.ear,
              selected: session.speaker,
              onPressed: session.active && !session.recordingCompatible
                  ? () => unawaited(_action(session.toggleSpeaker))
                  : null,
            ),
            _control(
              label: session.active || session.connecting
                  ? t('结束通话', 'End call')
                  : t('开始通话', 'Start call'),
              icon: session.active || session.connecting
                  ? LucideIcons.phoneOff
                  : LucideIcons.phone,
              end: session.active || session.connecting,
              start: !session.active && !session.connecting,
              onPressed: _ending
                  ? null
                  : session.active || session.connecting
                  ? () => unawaited(_end())
                  : widget.onStart,
            ),
          ],
        ),
        if (session.connecting && !session.active)
          Padding(
            key: const ValueKey('voice-controls-pending'),
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              session.recordingCompatible
                  ? t(
                      '接通后可静音；录屏模式固定外放',
                      'Mute works once connected; recording mode keeps the speaker on',
                    )
                  : t('静音和扬声器在接通后可用', 'Mute and speaker work once connected'),
              style: TextStyle(color: Nova.tertiary, fontSize: 12),
            ),
          ),
        const SizedBox(height: 4),
        TextButton(
          onPressed: session.active && session.isPlaying
              ? () => unawaited(_action(session.interruptPlayback))
              : null,
          child: AnimatedOpacity(
            opacity: session.active && session.isPlaying ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: Text(t('打断播放', 'Interrupt playback')),
          ),
        ),
      ],
    ),
  );

  String _taskLabel(String? tool) => switch (tool) {
    'file_write' || 'file_edit' => t('正在编写文件', 'Writing files'),
    'shell_execute' => t('正在执行命令', 'Running a command'),
    'file_read' => t('正在读取文件', 'Reading files'),
    'web_search' || 'web_fetch' => t('正在查找资料', 'Finding information'),
    final String name when name.startsWith('browser_') => t(
      '正在浏览网页',
      'Browsing the web',
    ),
    'life_create' || 'life_update' => t('正在整理事项', 'Organizing your items'),
    _ => t('任务进行中', 'Task in progress'),
  };
  Widget _task() {
    final delegate = session.delegates!;
    if (!delegate.busy) return const SizedBox.shrink();
    return Material(
      color: Nova.cell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      child: ListTile(
        key: const ValueKey('voice-task'),
        leading: Icon(LucideIcons.sparkles, color: Nova.accent, size: 19),
        title: Text(
          _taskLabel(delegate.activeTool),
          style: const TextStyle(fontSize: 13),
        ),
        trailing: TextButton(
          onPressed: session.cancelDelegate,
          child: Text(t('停止任务', 'Stop task')),
        ),
      ),
    );
  }
}

/// Matches the desktop pet voice stage: selected portrait, semantic state aura.
/// Voice ownership and audio levels remain entirely with the session.
class VoicePetVisual extends StatefulWidget {
  const VoicePetVisual({
    super.key,
    required this.petAvatar,
    required this.status,
    required this.inputLevel,
    required this.isUserSpeaking,
    required this.isPlaying,
  });
  final PetAvatarStore petAvatar;
  final String status;
  final double inputLevel;
  final bool isUserSpeaking, isPlaying;
  @override
  State<VoicePetVisual> createState() => _VoicePetVisualState();
}

class _VoicePetVisualState extends State<VoicePetVisual>
    with TickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this);

  /// Two iris rings closing in on the pet while the call connects.
  late final _rings = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  bool _reduced = false;

  /// True from the moment a call stops connecting until the star clip ends.
  bool _greeting = false;
  bool get _moving =>
      !_reduced &&
      const [
        'connecting',
        'thinking',
        'listening',
        'speaking',
      ].contains(widget.status);
  Duration get _period => Duration(
    milliseconds: switch (widget.status) {
      'connecting' || 'thinking' => 2400,
      'speaking' => 980,
      'listening' => 1700,
      _ => 5200,
    },
  );
  Color get _color => switch (widget.status) {
    'error' => Nova.red,
    'muted' => Nova.tertiary,
    'speaking' => Nova.accent,
    'connecting' || 'thinking' || 'listening' => Nova.voice,
    _ => Nova.separator,
  };
  void _sync() {
    if (_moving) {
      if (!_pulse.isAnimating || _pulse.duration != _period) {
        _pulse.duration = _period;
        _pulse.repeat(reverse: true);
      }
    } else {
      _pulse.stop();
      _pulse.value = 0;
    }
    if (!_reduced && widget.status == 'connecting') {
      if (!_rings.isAnimating) _rings.repeat();
    } else {
      _rings.stop();
      _rings.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (_reduced) _greeting = false;
    _sync();
  }

  static const _live = ['listening', 'speaking', 'thinking'];

  @override
  void didUpdateWidget(covariant VoicePetVisual oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status == 'connecting' && _live.contains(widget.status)) {
      _greeting = !_reduced;
      unawaited(HapticFeedback.lightImpact());
    } else if (!_live.contains(widget.status)) {
      // Hanging up, muting, failing or reconnecting ends the greeting.
      _greeting = false;
    }
    _sync();
  }

  /// The default pet acts out the call: an idle loop while connecting, then
  /// the chest star lights once on connect. A custom photo stays still, and so
  /// does everything under reduced motion.
  Widget _pet(Widget still) {
    if (_reduced || widget.petAvatar.hasCustom) return still;
    final String asset;
    if (widget.status == 'connecting') {
      asset = PetClips.connecting;
    } else if (_greeting) {
      asset = PetClips.connected;
    } else {
      return still;
    }
    final decode = (130 * MediaQuery.devicePixelRatioOf(context)).ceil();
    return ClipOval(
      child: ColoredBox(
        // The default portrait's own cream, so swapping to the clip is seamless.
        color: const Color(0xFFFEFBF1),
        child: SizedBox.square(
          dimension: 148,
          // One clip widget for both assets, so connecting hands over to the
          // star without a gap; only the decoded frames are inset.
          child: PetClip(
            asset: asset,
            loop: asset == PetClips.connecting,
            decodeWidth: decode,
            framePadding: const EdgeInsets.fromLTRB(9, 6, 9, 12),
            placeholder: still,
            onDone: () {
              if (mounted) setState(() => _greeting = false);
            },
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _pulse.dispose();
    _rings.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Center(
    child: FittedBox(
      // The portrait or clip is built once per avatar change; the pulse only
      // repaints the aura and rings around it, and the boundary keeps that
      // repaint off the rest of the call screen.
      child: RepaintBoundary(
        child: ListenableBuilder(
          listenable: widget.petAvatar,
          builder: (context, _) => AnimatedBuilder(
            animation: Listenable.merge([_pulse, _rings]),
            builder: _aura,
            child: _pet(
              PetAvatar(
                store: widget.petAvatar,
                size: 148,
                borderRadius: BorderRadius.circular(74),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  /// The microphone level arrives ten times a second; easing toward it on
  /// every painted frame keeps the aura from stepping.
  double _level = 0;

  Widget _aura(BuildContext context, Widget? shown) {
    final heard = widget.isUserSpeaking && widget.inputLevel.isFinite
        ? widget.inputLevel.clamp(0.0, 1.0)
        : 0.0;
    final level = _level = _reduced ? heard : _level + (heard - _level) * .2;
    final scale = _reduced ? 1.0 : 1 + _pulse.value * .012 + level * .025;
    final pet = Transform.scale(
      scale: scale,
      child: DecoratedBox(
        key: const ValueKey('voice-pet-aura'),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: _color, width: 2),
          boxShadow: [
            BoxShadow(
              color: _color.withValues(
                alpha: widget.status == 'muted' ? 0 : .20,
              ),
              blurRadius: 22 + (_reduced ? 0 : _pulse.value * 6),
            ),
          ],
        ),
        child: Padding(padding: const EdgeInsets.all(3), child: shown),
      ),
    );
    return CustomPaint(
      key: const ValueKey('voice-pet-rings'),
      painter: widget.status == 'connecting'
          ? _ClosingRings(_reduced ? null : _rings.value, Nova.voice)
          : null,
      child: Padding(padding: const EdgeInsets.all(28), child: pet),
    );
  }
}

/// Two thin rings that start wide and close onto the pet, one half a cycle
/// behind the other. A null [t] (reduced motion) draws one still ring.
class _ClosingRings extends CustomPainter {
  _ClosingRings(this.t, this.color);
  final double? t;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final inner = size.shortestSide / 2 - 28 + 6;
    final outer = size.shortestSide / 2 - 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final t = this.t;
    if (t == null) {
      canvas.drawCircle(
        center,
        inner + (outer - inner) * .4,
        paint..color = color.withValues(alpha: .35),
      );
      return;
    }
    for (final phase in [t, (t + .5) % 1]) {
      // Ease in so the ring settles as it reaches the pet.
      final eased = Curves.easeInCubic.transform(phase);
      final radius = outer - (outer - inner) * eased;
      final alpha = math.sin(math.pi * phase) * .55;
      canvas.drawCircle(
        center,
        radius,
        paint..color = color.withValues(alpha: alpha),
      );
    }
  }

  @override
  bool shouldRepaint(_ClosingRings old) => old.t != t || old.color != color;
}
