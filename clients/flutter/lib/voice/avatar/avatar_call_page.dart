// Full-screen avatar call. Reads everything from [AvatarCallState]; never
// touches sockets or providers.
import '../../ui/motion.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'avatar_contract.dart';
import 'avatar_decoded_layer.dart';

// The outer rim of the server's composed scene, so the video has no visible edge.
const _kScreen = Color(0xFF0E171A);

/// How much an enlarged avatar video is scaled past the screen width.
const kAvatarZoom = 1.3;
const _kFg = Color(0xFFEDEFF3);
const _kDim = Color(0xFFA3ADBA);
const _kGlass = Color(0x940A0F16);
const _kLine = Color(0x24FFFFFF);
const _kDanger = Color(0xFFE5484D);

class AvatarCallPage extends StatefulWidget {
  const AvatarCallPage({
    super.key,
    required this.state,
    this.onBack,
    this.minimizable = true,
    this.onRetry,
    this.onHangUp,
    this.failureReason,
    this.voiceFallbackLabel,
    this.onLook,
    this.zoom,
    this.language = 'zh',
  });

  final AvatarCallState state;

  /// True enlarges the live video by [kAvatarZoom]; absent or false shows it
  /// whole. Changes apply in place, without reconnecting.
  final ValueListenable<bool>? zoom;

  /// Opens the look sheet; the same button as on the voice call screen.
  final VoidCallback? onLook;
  final String language;

  /// Back arrow action. Defaults to popping the current route; an embedding
  /// that shows the page as an overlay passes its own (e.g. minimise).
  final VoidCallback? onBack;

  /// False where the call cannot go on behind the app (a TRTC call has no
  /// call bar): no back button; hanging up is the way out.
  final bool minimizable;
  final VoidCallback? onRetry, onHangUp;
  final String? failureReason;
  final String? voiceFallbackLabel;

  @override
  State<AvatarCallPage> createState() => _AvatarCallPageState();
}

class _AvatarCallPageState extends State<AvatarCallPage> {
  void _leave() {
    if (widget.onBack != null) {
      widget.onBack!();
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return _Lang(
      zh: widget.language == 'zh',
      child: Scaffold(
        backgroundColor: _kScreen,
        body: DefaultTextStyle.merge(
          style: const TextStyle(color: _kFg),
          child: ValueListenableBuilder<AvatarCallPhase>(
            valueListenable: state.phase,
            builder: (context, phase, _) => ValueListenableBuilder<bool>(
              valueListenable: state.novaVideoOn,
              builder: (context, videoOn, _) {
                final voice =
                    phase == AvatarCallPhase.voiceOnly ||
                    (!videoOn && phase == AvatarCallPhase.live);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    _Backdrop(
                      state: state,
                      zoom: widget.zoom,
                      showFrames:
                          (phase == AvatarCallPhase.live ||
                              phase == AvatarCallPhase.recovering) &&
                          videoOn,
                    ),
                    if (phase == AvatarCallPhase.connecting)
                      const ColoredBox(color: Color(0x8C04070B)),
                    SafeArea(
                      child: Column(
                        children: [
                          _TopBar(
                            state: state,
                            phase: phase,
                            onBack: _leave,
                            showBack: widget.minimizable,
                            onLook: widget.onLook,
                          ),
                          Expanded(
                            child: _Middle(
                              state: state,
                              phase: phase,
                              voice: voice,
                              videoOn: videoOn,
                              onRetry: widget.onRetry,
                              failureReason: widget.failureReason,
                              voiceFallbackLabel: widget.voiceFallbackLabel,
                            ),
                          ),
                          _Controls(
                            state: state,
                            ended: phase == AvatarCallPhase.ended,
                            onHangUp: widget.onHangUp,
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Lang extends InheritedWidget {
  const _Lang({required this.zh, required super.child});
  final bool zh;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Lang>()?.zh ?? true;

  @override
  bool updateShouldNotify(_Lang old) => old.zh != zh;
}

String _t(BuildContext context, String zh, String en) =>
    _Lang.of(context) ? zh : en;

/// Wallpaper, portrait and video.
///
/// The avatar worker renders the central square of the portrait at full width
/// (resize_and_centercrop to 512x512). The video is therefore laid over exactly
/// that part of the portrait, at the portrait's own scale. Stretching the frame
/// over the screen would enlarge it far beyond the portrait, which reads as a
/// zoom-in. When the speech ends the video fades back to the portrait.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.state, required this.showFrames, this.zoom});
  final AvatarCallState state;
  final bool showFrames;
  final ValueListenable<bool>? zoom;

  @override
  Widget build(BuildContext context) {
    final look = state.look;
    final accent = Color(look.accentArgb);
    return Stack(
      fit: StackFit.expand,
      children: [
        look.wallpaper != null
            ? Image(image: look.wallpaper!, fit: BoxFit.cover)
            : DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color.lerp(accent, _kScreen, .6)!,
                      Color.lerp(accent, _kScreen, .88)!,
                      _kScreen,
                    ],
                  ),
                ),
              ),
        if (state case final AvatarVideoSurface surface)
          // The native view exists from the start (its id arrives on
          // creation); the portrait covers it until the bot's video plays.
          ValueListenableBuilder<bool>(
            valueListenable: surface.videoReady,
            builder: (context, ready, figure) => Stack(
              fit: StackFit.expand,
              children: [
                Opacity(
                  key: const ValueKey('avatar-native-video'),
                  opacity: ready && showFrames ? 1 : 0,
                  child: ColoredBox(
                    color: _kScreen,
                    child: _FramedVideo(
                      zoom: zoom,
                      child: surface.buildVideo(),
                    ),
                  ),
                ),
                if (!ready || !showFrames) figure!,
              ],
            ),
            child: _Figure(
              portrait: look.portrait,
              accent: accent,
              frame: state.frame,
              showFrames: showFrames,
            ),
          )
        else
          _Figure(
            portrait: look.portrait,
            accent: accent,
            frame: state.frame,
            showFrames: showFrames,
          ),
      ],
    );
  }
}

final _wholeVideo = ValueNotifier<bool>(false);

/// The square bot video, whole at the screen width or enlarged past it and
/// cropped at the sides. The view is sized rather than transformed, so the
/// native surface keeps its square and is never cropped by the SDK. One tree
/// shape for both framings: toggling only moves the view, never recreates it.
class _FramedVideo extends StatelessWidget {
  const _FramedVideo({required this.zoom, required this.child});
  final ValueListenable<bool>? zoom;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: zoom ?? _wholeVideo,
    builder: (context, zoomed, video) => LayoutBuilder(
      builder: (context, c) {
        final side = math.min(
          c.maxWidth * (zoomed ? kAvatarZoom : 1),
          c.maxHeight,
        );
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            AnimatedPositioned(
              key: const ValueKey('avatar-framed-video'),
              duration: NovaMotion.of(context).reduced
                  ? Duration.zero
                  : NovaMotion.base,
              curve: NovaMotion.standard,
              left: (c.maxWidth - side) / 2,
              // Slightly above centre, leaving the lower part for captions.
              top: math.max(0, (c.maxHeight - side) * .38),
              width: side,
              height: side,
              child: video!,
            ),
          ],
        );
      },
    ),
    child: child,
  );
}

class _Figure extends StatefulWidget {
  const _Figure({
    required this.portrait,
    required this.accent,
    required this.frame,
    required this.showFrames,
  });
  final ImageProvider? portrait;
  final Color accent;
  final ValueListenable<AvatarFrame?> frame;
  final bool showFrames;

  @override
  State<_Figure> createState() => _FigureState();
}

class _FigureState extends State<_Figure> {
  static const _idleAfter = Duration(milliseconds: 800);
  double? _aspect;
  ImageStream? _stream;
  late final ImageStreamListener _listener = ImageStreamListener((info, _) {
    final a = info.image.width / info.image.height;
    if (mounted && a != _aspect) setState(() => _aspect = a);
  }, onError: (_, _) {});
  AvatarFrame? _last, _decoded;
  Timer? _idle;
  bool _speaking = false;

  @override
  void initState() {
    super.initState();
    widget.frame.addListener(_onFrame);
    _onFrame();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _Figure old) {
    super.didUpdateWidget(old);
    if (old.frame != widget.frame) {
      old.frame.removeListener(_onFrame);
      widget.frame.addListener(_onFrame);
    }
    if (old.portrait != widget.portrait) _resolve();
  }

  void _resolve() {
    _stream?.removeListener(_listener);
    _stream = widget.portrait?.resolve(createLocalImageConfiguration(context))
      ?..addListener(_listener);
  }

  void _onFrame() {
    final frame = widget.frame.value;
    if (frame == null) {
      _idle?.cancel();
      // Keep the last completed image while an interrupted epoch is replaced.
      if (mounted) {
        setState(() {
          if (_last?.mediaMs == null && _last?.nativeTextureId == null) {
            _speaking = false;
          }
        });
      }
      return;
    }
    _last = frame;
    _idle?.cancel();
    if (frame.mediaMs == null && frame.nativeTextureId == null) {
      _idle = Timer(_idleAfter, () {
        if (mounted) setState(() => _speaking = false);
      });
    }
    if (!_speaking && mounted) setState(() => _speaking = true);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.frame.removeListener(_onFrame);
    _stream?.removeListener(_listener);
    _idle?.cancel();
    super.dispose();
  }

  Widget _video(double side, {double? height}) {
    final frame = _last;
    return Center(
      child: SizedBox(
        width: side,
        height: height ?? side,
        child: AnimatedOpacity(
          key: const ValueKey('avatar-video-fade'),
          duration: NovaMotion.base,
          opacity: widget.showFrames && _speaking ? 1 : 0,
          child: frame == null
              ? null
              : frame.nativeTextureId != null
              ? Texture(textureId: frame.nativeTextureId!)
              : AvatarDecodedLayer(
                  frame: widget.frame.value,
                  onDecoded: (frame) {
                    if (mounted) setState(() => _decoded = frame);
                  },
                ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final portrait = widget.portrait;
    final continuous = _decoded ?? _last;
    if (widget.showFrames &&
        (continuous?.mediaMs != null || continuous?.nativeTextureId != null)) {
      // AvatarForcing supplies the complete crop; register no static body behind it.
      return ColoredBox(
        key: const ValueKey('avatar-continuous-stage'),
        color: _decoded?.alphaPng == null ? _kScreen : Colors.transparent,
        child: LayoutBuilder(
          builder: (context, c) {
            final aspect = continuous!.width / continuous.height;
            final width = math.min(c.maxWidth, c.maxHeight * aspect);
            return _video(width, height: width / aspect);
          },
        ),
      );
    }
    if (portrait == null) {
      // No portrait to register against: show the placeholder, and the video at
      // its natural square, never stretched over the screen.
      return LayoutBuilder(
        builder: (context, c) => Stack(
          fit: StackFit.expand,
          children: [
            KeyedSubtree(
              key: const ValueKey('avatar-portrait'),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: FractionallySizedBox(
                  widthFactor: .8,
                  child: FittedBox(
                    fit: BoxFit.contain,
                    alignment: Alignment.bottomCenter,
                    child: Icon(
                      Icons.person,
                      size: 600,
                      color: widget.accent.withValues(alpha: .22),
                    ),
                  ),
                ),
              ),
            ),
            if (_last != null) _video(math.min(c.maxWidth, c.maxHeight)),
          ],
        ),
      );
    }
    final aspect = _aspect;
    if (aspect == null) return const SizedBox.expand();
    return Center(
      child: AspectRatio(
        aspectRatio: aspect,
        child: LayoutBuilder(
          builder: (context, c) => Stack(
            fit: StackFit.expand,
            children: [
              Image(
                key: const ValueKey('avatar-portrait'),
                image: portrait,
                fit: BoxFit.fill,
                gaplessPlayback: true,
              ),
              if (_last != null) _video(math.min(c.maxWidth, c.maxHeight)),
            ],
          ),
        ),
      ),
    );
  }
}

String _mmss(Duration d) {
  final s = d.inSeconds;
  return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.state,
    required this.phase,
    this.onBack,
    this.showBack = true,
    this.onLook,
  });
  final AvatarCallState state;
  final AvatarCallPhase phase;
  final VoidCallback? onBack, onLook;
  final bool showBack;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
      child: Row(
        children: [
          if (showBack)
            _GlassIconButton(
              icon: Icons.arrow_back_ios_new,
              label: _t(context, '返回', 'Back'),
              onPressed: onBack ?? () => Navigator.of(context).maybePop(),
            )
          else
            const SizedBox(width: 12),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              state.look.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
            ),
          ),
          const SizedBox(width: 8),
          ValueListenableBuilder<Duration>(
            valueListenable: state.elapsed,
            builder: (context, d, _) => Text(
              phase == AvatarCallPhase.connecting
                  ? _t(context, '呼叫中', 'Calling')
                  : _mmss(d),
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: _kDim,
              ),
            ),
          ),
          const SizedBox(width: 4),
          if (onLook != null)
            _GlassIconButton(
              key: const ValueKey('avatar-look-button'),
              icon: Icons.portrait_outlined,
              label: _t(context, '形象', 'Look'),
              onPressed: onLook,
            ),
        ],
      ),
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: Tooltip(
      message: label,
      child: IconButton(
        onPressed: onPressed,
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        icon: Icon(icon, size: 20, color: _kFg),
      ),
    ),
  );
}

class _Middle extends StatelessWidget {
  const _Middle({
    required this.state,
    required this.phase,
    required this.voice,
    required this.videoOn,
    required this.onRetry,
    required this.failureReason,
    required this.voiceFallbackLabel,
  });
  final AvatarCallState state;
  final AvatarCallPhase phase;
  final bool voice, videoOn;
  final VoidCallback? onRetry;
  final String? failureReason;
  final String? voiceFallbackLabel;

  @override
  Widget build(BuildContext context) {
    final voiceOnly = _t(context, '仅语音', 'Voice only');
    final status = switch (phase) {
      AvatarCallPhase.connecting =>
        videoOn
            ? _t(context, '数字人准备中…', 'Preparing avatar…')
            : _t(context, '正在接通', 'Connecting'),
      AvatarCallPhase.ended => _t(context, '通话已结束', 'Call ended'),
      AvatarCallPhase.recovering => _t(
        context,
        '视频正在重新连接 · 语音继续',
        'Video reconnecting · voice continues',
      ),
      AvatarCallPhase.failed =>
        failureReason ?? _t(context, '通话连接已断开', 'Call disconnected'),
      AvatarCallPhase.voiceOnly when videoOn => voiceFallbackLabel ?? voiceOnly,
      _ => voice ? voiceOnly : null,
    };
    return Stack(
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (status != null) _Pill(status),
                if (phase == AvatarCallPhase.failed && onRetry != null)
                  TextButton.icon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh),
                    label: Text(_t(context, '重新连接', 'Reconnect')),
                  ),
              ],
            ),
          ),
        ),
        if (voice && phase == AvatarCallPhase.voiceOnly ||
            (voice && phase == AvatarCallPhase.live))
          Align(
            alignment: const Alignment(0, -.15),
            child: _Waveform(color: Color(state.look.accentArgb)),
          ),
        Align(
          alignment: Alignment.bottomCenter,
          child: _Captions(state: state),
        ),
      ],
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
    decoration: BoxDecoration(
      color: _kGlass,
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: _kLine),
    ),
    child: Text(text, style: const TextStyle(fontSize: 11, color: _kFg)),
  );
}

class _Waveform extends StatefulWidget {
  const _Waveform({required this.color});
  final Color color;

  @override
  State<_Waveform> createState() => _WaveformState();
}

class _WaveformState extends State<_Waveform>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: NovaMotion.loopBusy,
  );
  bool _reduce = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.disableAnimationsOf(context);
    _c.loop(context);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: AnimatedBuilder(
      animation: _c,
      builder: (context, _) => SizedBox(
        height: 48,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < 9; i++)
              Container(
                width: 5,
                height:
                    10 +
                    30 *
                        (_reduce
                            ? .4
                            : (.5 +
                                  .5 *
                                      math.sin(
                                        _c.value * 2 * math.pi + i * .8,
                                      ))),
                margin: const EdgeInsets.symmetric(horizontal: 2.5),
                decoration: BoxDecoration(
                  color: widget.color,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

class _BlinkingCaret extends StatefulWidget {
  const _BlinkingCaret();

  @override
  State<_BlinkingCaret> createState() => _BlinkingCaretState();
}

class _BlinkingCaretState extends State<_BlinkingCaret>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    // Each blink is half of a busy cycle: on, then off.
    duration: NovaMotion.loopBusy ~/ 2,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.stop();
      _c.value = 1;
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _c,
    child: Container(
      width: 2,
      height: 14,
      margin: const EdgeInsets.only(left: 2),
      color: _kFg,
    ),
  );
}

class _Captions extends StatelessWidget {
  const _Captions({required this.state});
  final AvatarCallState state;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<AvatarTurn>>(
      valueListenable: state.turns,
      builder: (context, turns, _) {
        final shown = turns.length > 2
            ? turns.sublist(turns.length - 2)
            : turns;
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onVerticalDragEnd: (d) {
            if ((d.primaryVelocity ?? 0) < -150) _openHistory(context);
          },
          child: Semantics(
            hint: _t(context, '上滑查看完整记录', 'Swipe up for the full transcript'),
            onTap: () => _openHistory(context),
            child: SingleChildScrollView(
              reverse: true,
              physics: const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < shown.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: AnimatedOpacity(
                            duration: NovaMotion.base,
                            opacity: i == shown.length - 1 ? 1 : .55,
                            child: _Bubble(turn: shown[i]),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _openHistory(BuildContext context) {
    final zh = _Lang.of(context);
    showNovaSheet<void>(
      context,
      backgroundColor: const Color(0xFF0F151D),
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .7,
      ),
      builder: (_) => _Lang(
        zh: zh,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  zh ? '通话记录' : 'Transcript',
                  style: const TextStyle(
                    color: _kFg,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Flexible(
                child: ValueListenableBuilder<List<AvatarTurn>>(
                  valueListenable: state.turns,
                  builder: (context, turns, _) => ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: turns.length,
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _Bubble(turn: turns[i], solid: true),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.turn, this.solid = false});
  final AvatarTurn turn;
  final bool solid;

  @override
  Widget build(BuildContext context) {
    final nova = turn.role == AvatarTurnRole.nova;
    final spoken = turn.interrupted
        ? (turn.spokenChars ?? turn.text.length).clamp(0, turn.text.length)
        : turn.text.length;
    const base = TextStyle(fontSize: 14, height: 1.4, color: _kFg);
    final span = TextSpan(
      style: base,
      children: [
        TextSpan(text: turn.text.substring(0, spoken)),
        if (spoken < turn.text.length)
          TextSpan(
            text: turn.text.substring(spoken),
            style: const TextStyle(
              decoration: TextDecoration.lineThrough,
              color: _kDim,
            ),
          ),
        if (!turn.isFinal)
          const WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _BlinkingCaret(),
          ),
      ],
    );
    return Align(
      alignment: nova ? Alignment.centerLeft : Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * .82,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: solid ? const Color(0xFF1B2531) : _kGlass,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _kLine),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    nova ? 'NOVA' : _t(context, '你', 'YOU'),
                    style: TextStyle(
                      fontSize: 10,
                      letterSpacing: .8,
                      fontWeight: FontWeight.w500,
                      color: nova ? const Color(0xFFFFB35C) : _kDim,
                    ),
                  ),
                  if (turn.interrupted) ...[
                    const SizedBox(width: 6),
                    Text(
                      _t(context, '已打断', 'Interrupted'),
                      style: const TextStyle(
                        fontSize: 10,
                        color: Color(0xFFF0A85A),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Text.rich(span),
            ],
          ),
        ),
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({required this.state, required this.ended, this.onHangUp});
  final AvatarCallState state;
  final bool ended;
  final VoidCallback? onHangUp;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      child: Row(
        children: [
          Expanded(
            child: ValueListenableBuilder<bool>(
              valueListenable: state.micMuted,
              builder: (context, muted, _) => _RoundButton(
                icon: muted ? Icons.mic_off : Icons.mic,
                label: muted
                    ? _t(context, '已静音', 'Muted')
                    : _t(context, '静音', 'Mute'),
                inverted: muted,
                onPressed: ended ? null : () => state.setMicMuted(!muted),
              ),
            ),
          ),
          Expanded(
            child: ValueListenableBuilder<bool>(
              valueListenable: state.novaVideoOn,
              builder: (context, on, _) => _RoundButton(
                icon: on ? Icons.videocam : Icons.videocam_off,
                label: _t(context, '数字人视频', 'Avatar video'),
                inverted: on,
                onPressed: ended ? null : () => state.setNovaVideo(!on),
              ),
            ),
          ),
          Expanded(
            child: _RoundButton(
              icon: Icons.call_end,
              label: _t(context, '挂断', 'End'),
              danger: true,
              onPressed: ended
                  ? null
                  : () async {
                      final stopping = state.hangUp();
                      onHangUp?.call();
                      await stopping;
                    },
            ),
          ),
        ],
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.inverted = false,
    this.danger = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool inverted, danger;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final bg = danger ? _kDanger : (inverted ? _kFg : const Color(0x33FFFFFF));
    final fg = inverted && !danger ? _kScreen : Colors.white;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: Opacity(
            opacity: enabled ? 1 : .4,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Material(
                  color: bg,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onPressed,
                    child: SizedBox(
                      width: 60,
                      height: 60,
                      child: Icon(icon, color: fg, size: 26),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: _kDim),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
