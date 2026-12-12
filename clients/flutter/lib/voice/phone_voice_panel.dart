import '../ui/motion.dart';
import 'dart:math' as math;
import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_audio/channel_audio.dart';
import '../agent/phone_run.dart';
import '../persona/persona.dart'
    show CallClips, activeAssistantName, assistantNameIn, named;
import '../ui/home_header.dart' show OnDeviceDot;
import '../ui/theme.dart';
import '../ui/pet_avatar.dart';
import '../ui/virtual_screen_pip.dart';
import 'audio_owner.dart' show OwnedAudioPort;
import 'phone_voice_session.dart';
import 'tts_failure_copy.dart';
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
    this.callClips,
    this.onDevice = false,
    this.experience = false,
    this.onLook,
    this.lookDot = false,
    this.topic,
    this.topicChanges,
  });

  /// Opens the call look sheet; null hides the button (no avatar on offer).
  final VoidCallback? onLook;

  /// The one-time dot on the look button.
  final bool lookDot;

  /// The task this call is about, when it was started in a task: the full
  /// panel shows it at the top and the compact bar names it instead of NearSide.
  /// Read again whenever [topicChanges] fires, since a new task takes its
  /// name from the first thing said in the call.
  final String? Function()? topic;
  final Listenable? topicChanges;

  /// Resolves the character's call loops; asked again when the portrait
  /// changes. Null plays the portrait alone.
  final Future<CallClips?> Function()? callClips;

  /// Recognition and speech both run on the phone: a mint dot by the name.
  final bool onDevice;

  /// The call uses the experience gateway: no key of the user's to check.
  final bool experience;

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

const _callHangUp = Color(0xffe5484d);

/// The call screen's room, lit from above: a soft blue morning in the light
/// theme, a night in the dark one. Everything else on the screen takes its
/// colour from here, so the two never mix.
@immutable
class CallPalette {
  const CallPalette._({
    required this.dark,
    required this.top,
    required this.mid,
    required this.bottom,
    required this.ink,
    required this.key,
    required this.wave,
    required this.glow,
  });

  /// Whether the room is dark, for the status bar's icons.
  final bool dark;
  final Color top, mid, bottom;

  /// Text and icons.
  final Color ink;

  /// A key at rest; a key that is on swaps [key] and [ink].
  final Color key;

  /// The rings and waves around the pet, and NearSide's glow.
  final Color wave, glow;

  static const light = CallPalette._(
    dark: false,
    top: Color(0xffdce6ff),
    mid: Color(0xffeef2fa),
    bottom: Color(0xfff7f8fb),
    ink: Color(0xff1b2027),
    key: Color(0x121b2027),
    wave: Color(0xff2f62de),
    glow: Color(0xff2f62de),
  );

  static const night = CallPalette._(
    dark: true,
    top: Color(0xff23366e),
    mid: Color(0xff121a2b),
    bottom: Color(0xff0b1018),
    ink: Colors.white,
    key: Color(0x29ffffff),
    wave: Color(0xffa9c4ff),
    glow: Color(0xff6b9cff),
  );

  static CallPalette of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? night : light;

  /// [ink] at [alpha], for quieter text.
  Color soft(double alpha) => ink.withValues(alpha: alpha);
}

/// A sentence: text up to its closing marks, which keep any closing quote
/// that follows them. A full stop only ends a sentence before a space or the
/// end, so "v1.2" and "15.30" stay whole.
final _sentence = RegExp(r'(?:[^。！？!?.…\n]|\.(?=\S))+[。！？!?.…]*[”’"』」）)]*');
final _wordy = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// The last sentence of [text], so the caption shows what was just said.
@visibleForTesting
String lastSentence(String text) {
  final parts = _sentence
      .allMatches(text)
      .map((m) => m[0]!.trim())
      .where(_wordy.hasMatch)
      .toList();
  return parts.isEmpty ? text.trim() : parts.last;
}

class _PhoneVoicePanelState extends State<PhoneVoicePanel>
    with WidgetsBindingObserver {
  bool _ending = false;
  String? _actionError;

  Timer? _ticker;
  DateTime? get _since => session.liveSince;

  /// The caption's key: it changes when a new sentence starts, not while
  /// the same sentence grows, so streaming text updates in place.
  int _captionTurn = 0;
  String _captionLine = '';
  PhoneVoiceSession get session => widget.session;

  CallClips? _clips;
  int _clipsRead = 0;

  Future<void> _readClips() async {
    final read = ++_clipsRead;
    CallClips? clips;
    try {
      clips = await widget.callClips?.call();
    } catch (_) {}
    if (mounted && read == _clipsRead) setState(() => _clips = clips);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    session.addListener(_syncClock);
    widget.petAvatar.addListener(_readClips);
    _syncClock();
    unawaited(_readClips());
  }

  /// The iOS microphone mode of the live call (standard, voiceIsolation,
  /// wideSpectrum); null hides the chip.
  String? _micMode;
  bool _micRead = false;

  ChannelAudio? get _channel {
    final port = session.audio;
    final audio = port is OwnedAudioPort ? port.native : port;
    return !kIsWeb && Platform.isIOS && audio is ChannelAudio ? audio : null;
  }

  Future<void> _readMicMode() async {
    final channel = _channel;
    if (channel == null) return;
    String? mode;
    try {
      mode = await channel.microphoneMode();
    } catch (_) {}
    if (mounted && mode != _micMode) setState(() => _micMode = mode);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The picker is a system sheet; the choice shows when the app is back.
    if (state == AppLifecycleState.resumed && session.active) {
      unawaited(_readMicMode());
    }
  }

  @override
  void didUpdateWidget(covariant PhoneVoicePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != session) {
      oldWidget.session.removeListener(_syncClock);
      session.addListener(_syncClock);
    }
    if (oldWidget.petAvatar != widget.petAvatar) {
      oldWidget.petAvatar.removeListener(_readClips);
      widget.petAvatar.addListener(_readClips);
      unawaited(_readClips());
    }
    _syncClock();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.petAvatar.removeListener(_readClips);
    session.removeListener(_syncClock);
    _ticker?.cancel();
    super.dispose();
  }

  /// Starts the call timer when the call connects and clears it when the
  /// call ends; the compact bar has no timer, so it never ticks there.
  void _syncClock() {
    final live = session.active && session.status != 'connecting';
    if (live && !_micRead) {
      _micRead = true;
      unawaited(_readMicMode());
    } else if (!session.active) {
      _micRead = false;
    }
    if (live) {
      session.liveSince ??= DateTime.now();
    } else if (!session.active) {
      session.liveSince = null;
    }
    final ticking = _since != null && !widget.compact;
    if (ticking && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else if (!ticking) {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  String get _clock {
    final since = _since;
    if (since == null) return '';
    final d = DateTime.now().difference(since);
    String two(int v) => v.toString().padLeft(2, '0');
    final m = two(d.inMinutes % 60), s = two(d.inSeconds % 60);
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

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
  Widget build(BuildContext context) {
    // The floating call window wears the same palette as this screen.
    final dark = CallPalette.of(context).dark;
    if (session.presentationDark != dark) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) session.presentationDark = dark;
      });
    }
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => widget.compact ? _compact() : _full(),
    );
  }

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
                child: _withTopic(
                  (topic) => Text(
                    _actionError ?? '${topic ?? named('NearSide')} · $_status',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Nova.text, fontSize: 13),
                  ),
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
              icon: NovaSwitcher.icon(
                child: Icon(
                  session.muted ? LucideIcons.micOff : LucideIcons.mic,
                  key: ValueKey(session.muted),
                ),
              ),
            ),
            IconButton.filled(
              tooltip: t('挂断', 'End'),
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

  CallPalette get _palette => CallPalette.of(context);

  Widget _full() {
    final palette = _palette;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value:
          (palette.dark
                  ? SystemUiOverlayStyle.light
                  : SystemUiOverlayStyle.dark)
              .copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: palette.bottom,
                systemNavigationBarIconBrightness: palette.dark
                    ? Brightness.light
                    : Brightness.dark,
              ),
      child: _fullSurface(),
    );
  }

  bool get _reduced => MediaQuery.disableAnimationsOf(context);

  Widget _round({
    Key? key,
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) => IconButton(
    key: key,
    tooltip: tooltip,
    onPressed: onPressed,
    style: IconButton.styleFrom(
      fixedSize: const Size(44, 44),
      backgroundColor: _palette.key,
      foregroundColor: _palette.ink,
    ),
    icon: Icon(icon, size: 22),
  );

  Widget _fullSurface() {
    final live = _since != null && session.error == null;
    final palette = _palette;
    return Material(
      key: const ValueKey('voice-fullscreen'),
      color: palette.bottom,
      child: Stack(
        children: [
          // The room lights up once the call connects, and dims while
          // NearSide can't hear you.
          Positioned.fill(
            child: AnimatedOpacity(
              opacity: live && !session.muted ? 1 : .5,
              // A fade, so it stays under Reduce Motion.
              duration: NovaMotion.base,
              curve: NovaMotion.standard,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0, -.45),
                    radius: 1.1,
                    colors: [palette.top, palette.mid, palette.bottom],
                    stops: const [0, .6, 1],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(child: _fullContent()),
        ],
      ),
    );
  }

  /// [build] with the current topic, rebuilt only when it may have changed.
  Widget _withTopic(Widget Function(String? topic) build) {
    final changes = widget.topicChanges;
    if (changes == null) return build(widget.topic?.call());
    return ListenableBuilder(
      listenable: changes,
      builder: (context, _) => build(widget.topic?.call()),
    );
  }

  /// The task this call is about, one line; it does nothing when tapped.
  Widget _topicChip(String topic) => Container(
    key: const ValueKey('call-topic'),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
    decoration: BoxDecoration(
      color: Nova.page.withValues(alpha: .72),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(LucideIcons.listTodo, size: 14, color: Nova.secondary),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            topic,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Nova.secondary,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _fullContent() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
        child: Stack(
          alignment: Alignment.center,
          children: [
            _topRow(),
            // Centred on the screen, clear of two keys on either side
            // whichever side holds them.
            _withTopic(
              (topic) => topic == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 100),
                      child: _topicChip(topic),
                    ),
            ),
          ],
        ),
      ),
      ..._fullRest(),
    ],
  );

  Widget _topRow() => Row(
    children: [
      _round(
        tooltip: t('收起通话', 'Minimize call'),
        icon: LucideIcons.chevronDown,
        onPressed: widget.onMinimize,
      ),
      if ((defaultTargetPlatform == TargetPlatform.android ||
              session.floatingSupported) &&
          session.active) ...[
        const SizedBox(width: 8),
        _round(
          tooltip: t('悬浮通话', 'Float call'),
          icon: LucideIcons.pictureInPicture2,
          onPressed: () => _action(() async {
            final shown = await session.minimizeToFloating();
            if (!shown && mounted) {
              setState(
                () => _actionError = named(
                  t(
                    defaultTargetPlatform == TargetPlatform.iOS
                        ? '画中画暂不可用，通话仍在继续。请稍后重试。'
                        : '请允许 NearSide 显示在其他应用上层，然后返回点击悬浮通话。',
                    defaultTargetPlatform == TargetPlatform.iOS
                        ? 'Picture in Picture is unavailable. Your call continues; try again shortly.'
                        : 'Allow NearSide to display over other apps, then return and tap Float call.',
                  ),
                ),
              );
            }
          }),
        ),
      ],
      const Expanded(child: SizedBox(height: 44)),
      if (widget.onLook != null) ...[
        Stack(
          clipBehavior: Clip.none,
          children: [
            _round(
              key: const ValueKey('call-look-button'),
              tooltip: t('形象', 'Look'),
              icon: LucideIcons.squareUser,
              onPressed: widget.onLook,
            ),
            if (widget.lookDot)
              Positioned(
                key: const ValueKey('call-look-dot'),
                top: 2,
                right: 2,
                child: IgnorePointer(
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: _callHangUp,
                      shape: BoxShape.circle,
                      border: Border.all(color: _palette.mid, width: 1.5),
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (!session.active && !session.connecting) const SizedBox(width: 8),
      ],
      // Voice settings cannot change a running call, so they only show
      // between calls.
      if (!session.active && !session.connecting)
        _round(
          tooltip: t('语音设置', 'Voice settings'),
          icon: LucideIcons.slidersHorizontal,
          onPressed: widget.onSettings,
        )
      else if (widget.onLook == null)
        const SizedBox(width: 44),
    ],
  );

  List<Widget> _fullRest() => [
    Expanded(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final short = constraints.maxHeight < 360;
          final wide = constraints.maxWidth >= 560;
          Widget stage(PhoneRun? screen) {
            final tight = short || (screen != null && !wide);
            return Column(
              children: [
                SizedBox(
                  height: short
                      ? 112
                      : screen != null && !wide
                      ? 88
                      // Tall enough that the 208pt portrait and its aura
                      // paint at full size on a 6.1-inch phone.
                      : (constraints.maxHeight * .52).clamp(190.0, 300.0),
                  width: double.infinity,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // iOS needs a visible source view to float the call
                      // from; a small one hides under the portrait.
                      if (_nativePip) _pipSource(24, 24),
                      ValueListenableBuilder<double>(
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
                          clips: _clips,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(height: tight ? 4 : 14),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Balances the dot, so the name stays centred.
                    if (widget.onDevice) const SizedBox(width: 14),
                    // A long name ends in an ellipsis rather than pushing
                    // the row past a narrow phone.
                    Flexible(
                      child: Text(
                        assistantNameIn(activeAssistantName, widget.language),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: _palette.ink,
                          fontSize: tight ? 20 : 26,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (widget.onDevice) ...[
                      const SizedBox(width: 4),
                      OnDeviceDot(language: widget.language),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                DefaultTextStyle.merge(
                  style: TextStyle(
                    color: _palette.soft(_palette.dark ? .72 : .74),
                    fontSize: 15,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Only the status is announced; the clock is read
                      // when the user moves to it, not every second.
                      if (_since != null)
                        Text('$_clock · ', key: const ValueKey('voice-clock')),
                      Flexible(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            _status,
                            key: const ValueKey('voice-status'),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (session.active && _micMode != null && !widget.compact)
                  _micChip(_micMode!),
              ],
            );
          }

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
                    children: [stage(run), const SizedBox(height: 8), screen],
                  );
          }

          Widget content(PhoneRun? run) {
            final line = lastSentence(session.captionText);
            if (line.isNotEmpty &&
                (_captionLine.isEmpty || !line.startsWith(_captionLine))) {
              _captionTurn++;
            }
            _captionLine = line;
            return SingleChildScrollView(
              key: const ValueKey('voice-call-content'),
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                children: [
                  SizedBox(
                    height: short || (run != null && !wide)
                        ? 0
                        : constraints.maxHeight * .06,
                  ),
                  visual(run),
                  SizedBox(height: short || run != null ? 12 : 28),
                  // Only the latest sentence, no label: who is speaking is
                  // already shown by the rings or the glow.
                  SizedBox(
                    key: const ValueKey('voice-captions'),
                    height: short
                        ? 80
                        : (run != null && !wide)
                        ? 72
                        : 112,
                    width: double.infinity,
                    child: AnimatedSwitcher(
                      duration: NovaMotion.base,
                      reverseDuration: NovaMotion.exit(NovaMotion.base),
                      switchInCurve: NovaMotion.enter,
                      switchOutCurve: NovaMotion.leave,
                      // Under Reduce Motion a line only fades.
                      transitionBuilder: (child, animation) => FadeTransition(
                        opacity: animation,
                        child: _reduced
                            ? child
                            : SlideTransition(
                                position: Tween(
                                  begin: const Offset(0, .08),
                                  end: Offset.zero,
                                ).animate(animation),
                                child: child,
                              ),
                      ),
                      layoutBuilder: (current, previous) => Stack(
                        alignment: Alignment.topCenter,
                        children: [...previous, ?current],
                      ),
                      child: line.isEmpty
                          ? const SizedBox.shrink()
                          : Text(
                              line,
                              key: ValueKey(_captionTurn),
                              textAlign: TextAlign.center,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 18,
                                height: 1.5,
                                color: _palette.soft(.92),
                              ),
                            ),
                    ),
                  ),
                  if (session.error != null ||
                      _actionError != null ||
                      widget.startupError != null)
                    _notice(_actionError ?? widget.startupError ?? _errorText),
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
          }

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
  ];

  String get _errorText => switch (session.error) {
    'provider_experience_quota_exhausted' => t(
      '今天的体验通话时长用完了，明天恢复；也可以在语音设置里填自己的服务。',
      'Today’s trial call time is used up. It comes back tomorrow, or add your own service in voice settings.',
    ),
    'provider_experience_busy' => t(
      '体验通话现在有点忙，过一会儿再打。',
      'Trial calls are busy right now. Try again in a moment.',
    ),
    'provider_experience_replaced' => t(
      '体验通话在别处重新接起了，这一通已结束。',
      'A newer trial call took over, so this one ended.',
    ),
    'provider_experience_revoked' => t(
      '体验码已停用；可以在语音设置里填自己的服务。',
      'This experience code is no longer active. You can add your own service in voice settings.',
    ),
    'provider_experience_upstream_unavailable' ||
    'provider_experience_invalid_request' => t(
      '体验通话暂时用不了，请稍后再试。',
      'Trial calls are unavailable right now. Try again later.',
    ),
    final code
        when widget.experience &&
            code != null &&
            code.startsWith('connection_http_') =>
      t(
        '体验通话没接通，请稍后再试；也可以在语音设置里填自己的服务。',
        'The trial call didn’t connect. Try again later, or add your own service in voice settings.',
      ),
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
      '麦克风没有权限。去系统设置里允许 NearSide 使用麦克风，再重新开始通话。',
      'Microphone permission was denied. Allow NearSide to use the microphone in system settings.',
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
    'idle_timeout' || 'provider_response_idle_timeout' => t(
      '通话因长时间静音已自动结束，可随时重新开始。',
      'The call ended after a long silence. Start it again any time.',
    ),
    'provider_invalid_value' => t(
      '语音服务拒绝了本次请求，请重试或检查模型配置。',
      'The voice service rejected this request. Retry or check the model configuration.',
    ),
    final code when ttsFailureText(code, t) != null => ttsFailureText(code, t)!,
    _ => t(
      '电话没接通，看看语音设置后再试。\n详情：${session.error}',
      'The call didn’t connect. Check voice settings and try again.\nDetails: ${session.error}',
    ),
  };

  /// The call's microphone mode; a tap opens the system picker.
  Widget _micChip(String mode) {
    final label = switch (mode) {
      'voiceIsolation' => t('人声突显', 'Voice Isolation'),
      'wideSpectrum' => t('宽谱', 'Wide Spectrum'),
      _ => t('标准', 'Standard'),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: TextButton.icon(
        key: const ValueKey('voice-mic-mode'),
        onPressed: () => unawaited(_channel?.showMicrophoneModes()),
        style: TextButton.styleFrom(
          foregroundColor: _palette.soft(.8),
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          shape: const StadiumBorder(),
          side: BorderSide(color: _palette.soft(.2)),
        ),
        icon: const Icon(LucideIcons.mic, size: 14),
        label: Text(label, style: const TextStyle(fontSize: 13)),
      ),
    );
  }

  Widget _notice(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(color: _palette.soft(.78), fontSize: 13, height: 1.4),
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
            fixedSize: const Size(66, 66),
            // Starting a call is the one primary action here, so it carries
            // the voice colour; ending carries danger. A switch that is on
            // swaps its colours, like a lit key.
            backgroundColor: end
                ? _callHangUp
                : start
                ? Nova.voice
                : selected
                ? _palette.ink
                : _palette.key,
            foregroundColor: end || start
                ? Colors.white
                : selected
                ? _palette.mid
                : _palette.ink,
            disabledBackgroundColor: _palette.soft(.06),
            disabledForegroundColor: _palette.soft(.35),
          ),
          icon: NovaSwitcher.icon(
            child: Icon(icon, key: ValueKey(icon), size: 26),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: _palette.soft(.8)),
        ),
      ],
    ),
  );

  Widget _controls() {
    final calling = session.active || session.connecting;
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 16),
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
                label: calling ? t('挂断', 'End') : t('开始通话', 'Start call'),
                icon: calling ? LucideIcons.phoneOff : LucideIcons.phone,
                end: calling,
                start: !calling,
                onPressed: _ending
                    ? null
                    : calling
                    ? () => unawaited(_end())
                    : widget.onStart,
              ),
              _control(
                label: session.recordingCompatible
                    ? t('录屏外放', 'Recording speaker')
                    : t('扬声器', 'Speaker'),
                icon: LucideIcons.volume2,
                selected: session.speaker,
                onPressed: session.active && !session.recordingCompatible
                    ? () => unawaited(_action(session.toggleSpeaker))
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _taskLabel(String? tool) => switch (tool) {
    'file_write' || 'file_edit' => t('正在编写文件', 'Writing files'),
    'shell_execute' || 'shell_jobs' => t('正在执行命令', 'Running a command'),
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
    final palette = _palette;
    return Material(
      color: palette.soft(palette.dark ? .10 : .06),
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      child: ListTile(
        key: const ValueKey('voice-task'),
        leading: Icon(LucideIcons.sparkles, color: palette.wave, size: 19),
        title: Text(
          _taskLabel(delegate.activeTool),
          style: TextStyle(fontSize: 13, color: palette.ink),
        ),
        trailing: TextButton(
          onPressed: session.cancelDelegate,
          style: TextButton.styleFrom(foregroundColor: palette.ink),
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
    this.clips,
  });
  final PetAvatarStore petAvatar;
  final String status;
  final double inputLevel;
  final bool isUserSpeaking, isPlaying;

  /// Played while the user speaks and while the character does; the
  /// portrait loops in between.
  final CallClips? clips;
  @override
  State<VoicePetVisual> createState() => _VoicePetVisualState();
}

class _VoicePetVisualState extends State<VoicePetVisual>
    with TickerProviderStateMixin {
  /// Breathing: the glow while NearSide talks, a slow sway otherwise.
  late final _pulse = AnimationController(vsync: this);

  /// Two iris rings closing in on the pet while the call connects.
  late final _rings = AnimationController(
    vsync: this,
    duration: NovaMotion.loopCalm,
  );

  /// Sound waves leaving the pet while you speak; how far they travel
  /// follows the microphone level.
  late final _waves = AnimationController(
    vsync: this,
    duration: NovaMotion.loopCalm,
  );
  bool _reduced = false;

  bool get _moving => const [
    'connecting',
    'thinking',
    'listening',
    'speaking',
  ].contains(widget.status);
  bool get _talking => widget.status == 'speaking' || widget.isPlaying;
  bool get _hearing =>
      widget.status == 'listening' && widget.isUserSpeaking && !_talking;
  Duration get _period => switch (widget.status) {
    'speaking' => NovaMotion.loopBusy,
    _ => NovaMotion.loopCalm,
  };
  Color get _color => switch (widget.status) {
    'error' => Nova.red,
    'muted' => Nova.tertiary,
    'speaking' => Nova.accent,
    'connecting' || 'thinking' || 'listening' => Nova.voice,
    _ => Nova.separator,
  };

  /// Each loop runs through [NovaLoop.loop], which holds it still at rest
  /// under Reduce Motion.
  void _sync() {
    if (_moving) {
      // A new pace restarts the loop at it.
      if (_pulse.duration != _period) {
        _pulse.stop();
        _pulse.duration = _period;
      }
      _pulse.loop(context, reverse: true);
    } else {
      _pulse.stop();
      _pulse.value = 0;
    }
    if (widget.status == 'connecting') {
      _rings.loop(context);
    } else {
      _rings.stop();
      _rings.value = 0;
    }
    if (_hearing) {
      _waves.loop(context);
    } else {
      _waves.stop();
      _waves.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    _sync();
  }

  static const _live = ['listening', 'speaking', 'thinking'];

  @override
  void didUpdateWidget(covariant VoicePetVisual oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.status == 'connecting' && _live.contains(widget.status)) {
      unawaited(HapticFeedback.lightImpact());
    }
    _sync();
  }

  @override
  void dispose() {
    _pulse.dispose();
    _rings.dispose();
    _waves.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Center(
    child: FittedBox(
      // Connecting holds the pet a little back; it steps forward on connect.
      child: AnimatedScale(
        scale: widget.status == 'connecting' ? .88 : 1,
        duration: _reduced ? Duration.zero : NovaMotion.page,
        curve: NovaMotion.enter,
        // The portrait or clip is built once per avatar change; the pulse
        // only repaints the aura around it, and the boundary keeps that
        // repaint off the rest of the call screen.
        child: RepaintBoundary(
          child: ListenableBuilder(
            listenable: widget.petAvatar,
            builder: (context, _) => AnimatedBuilder(
              animation: Listenable.merge([_pulse, _rings, _waves]),
              builder: _aura,
              // The portrait loops by itself; reduced motion holds it still.
              child: _portrait(context),
            ),
          ),
        ),
      ),
    ),
  );

  static const _size = 208.0;

  /// The portrait, or the clip for who is speaking, crossfaded. Reduced
  /// motion keeps the still portrait.
  Widget _portrait(BuildContext context) {
    final avatar = PetAvatar(
      store: widget.petAvatar,
      size: _size,
      borderRadius: BorderRadius.circular(_size / 2),
    );
    final clips = widget.clips;
    if (clips == null || _reduced) return avatar;
    final clip = _talking && widget.status != 'muted'
        ? clips.speaking
        : _hearing
        ? clips.listening
        : null;
    return NovaSwitcher(
      duration: NovaMotion.quick,
      style: NovaSwitch.fade,
      child: clip == null
          ? KeyedSubtree(key: const ValueKey('voice-clip-idle'), child: avatar)
          : ClipOval(
              key: ValueKey('voice-clip:$clip'),
              child: Image.asset(
                clip,
                width: _size,
                height: _size,
                fit: BoxFit.cover,
                cacheWidth: (_size * MediaQuery.devicePixelRatioOf(context))
                    .ceil(),
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => avatar,
              ),
            ),
    );
  }

  /// The microphone level arrives ten times a second; easing toward it on
  /// every painted frame keeps the waves from stepping.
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
        ),
        child: Padding(padding: const EdgeInsets.all(3), child: shown),
      ),
    );
    return CustomPaint(
      key: const ValueKey('voice-pet-rings'),
      painter: _CallAura(
        palette: CallPalette.of(context),
        closing: widget.status == 'connecting'
            ? (_reduced ? -1 : _rings.value)
            : null,
        waves: _hearing && !_reduced ? _waves.value : null,
        level: level,
        // Under reduced motion the glow stays, still.
        glow: _talking && widget.status != 'muted'
            ? (_reduced ? .5 : _pulse.value)
            : null,
      ),
      child: Padding(padding: const EdgeInsets.all(_auraRoom), child: pet),
    );
  }
}

/// Room around the pet for the glow and the waves.
const double _auraRoom = 40;

/// What surrounds the pet on the call screen: rings closing in while the call
/// connects, waves going out while you speak, a breathing glow while NearSide
/// talks. Each is null when not shown; a negative [closing] (reduced motion)
/// draws one still ring.
class _CallAura extends CustomPainter {
  _CallAura({
    required this.palette,
    this.closing,
    this.waves,
    this.level = 0,
    this.glow,
  });
  final CallPalette palette;
  final double? closing, waves, glow;
  final double level;

  Color get _wave => palette.wave;
  Color get _glow => palette.glow;

  /// Blue on a light room reads stronger than on a dark one.
  double get _strength => palette.dark ? 1 : .75;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final inner = size.shortestSide / 2 - _auraRoom + 6;
    final outer = size.shortestSide / 2 - 2;
    final glow = this.glow;
    if (glow != null) {
      final radius = inner * (1.12 + .22 * glow);
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: [
              _glow.withValues(alpha: .55 * _strength * (.6 + .4 * glow)),
              _glow.withValues(alpha: 0),
            ],
          ).createShader(Rect.fromCircle(center: center, radius: radius)),
      );
    }
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final waves = this.waves;
    if (waves != null) {
      final reach = (outer - inner) * (.45 + .55 * level);
      for (final phase in [waves, (waves + .5) % 1]) {
        canvas.drawCircle(
          center,
          inner + reach * Curves.easeOut.transform(phase),
          stroke
            ..color = _wave.withValues(alpha: (1 - phase) * (.35 + .5 * level)),
        );
      }
    }
    final closing = this.closing;
    if (closing == null) return;
    stroke.strokeWidth = 1.5;
    if (closing < 0) {
      canvas.drawCircle(
        center,
        inner + (outer - inner) * .4,
        stroke..color = _wave.withValues(alpha: .35),
      );
      return;
    }
    for (final phase in [closing, (closing + .5) % 1]) {
      // Ease in so the ring settles as it reaches the pet.
      final eased = Curves.easeInCubic.transform(phase);
      canvas.drawCircle(
        center,
        outer - (outer - inner) * eased,
        stroke
          ..color = _wave.withValues(alpha: math.sin(math.pi * phase) * .55),
      );
    }
  }

  @override
  bool shouldRepaint(_CallAura old) =>
      old.palette != palette ||
      old.closing != closing ||
      old.waves != waves ||
      old.level != level ||
      old.glow != glow;
}
