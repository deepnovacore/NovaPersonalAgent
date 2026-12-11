import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ui/glass.dart';
import '../ui/motion.dart';
import '../ui/theme.dart';
import 'phone_dictation.dart';

enum DictationHint { none, hold, tooShort }

/// Whether a composer shows its text field or the hold-to-talk pad, plus the
/// state of the touch on that pad. Shared by every composer that dictates.
class DictationMode extends ChangeNotifier {
  DictationMode(this._text) : _last = _text.text {
    _text.addListener(_textChanged);
  }
  final TextEditingController _text;
  String _last;
  bool _pad = false, _holding = false, _armed = false, _resume = false;
  DictationHint _hint = DictationHint.none;

  /// The pad replaces the text field.
  bool get pad => _pad;

  /// A finger is recording on the pad.
  bool get holding => _holding;

  /// The finger is in the cancel zone: releasing discards the recording.
  bool get armed => _armed;
  DictationHint get hint => _hint;
  set hint(DictationHint value) {
    if (_hint == value) return;
    _hint = value;
    notifyListeners();
  }

  /// A draft that arrives while the pad is up must be seen before it is sent.
  void _textChanged() {
    if (_text.text == _last) return;
    _last = _text.text;
    if (_pad && _last.isNotEmpty) _show(false);
  }

  void _show(bool pad) {
    _pad = pad;
    _holding = _armed = false;
    _hint = DictationHint.none;
    notifyListeners();
  }

  void open() {
    _resume = false;
    _show(true);
  }

  void close() {
    _resume = false;
    _show(false);
  }

  /// Back to text for another conversation.
  void reset() => close();

  /// The draft about to appear was spoken, so sending it returns to the pad.
  void transcribed() => _resume = true;

  void sent() {
    if (!_resume) return;
    _show(true);
  }

  void _press(bool holding, {bool armed = false}) {
    if (_disposed) return;
    if (_holding == holding && _armed == armed) return;
    _holding = holding;
    _armed = armed;
    notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _text.removeListener(_textChanged);
    super.dispose();
  }
}

String _t(String language, String zh, String en) => language == 'zh' ? zh : en;

/// Trailing composer key: microphone while typing, keyboard on the pad, and
/// cancel while a recording nobody is holding runs or is being recognized.
class DictationToggle extends StatelessWidget {
  const DictationToggle({
    super.key,
    required this.dictation,
    required this.mode,
    required this.language,
    required this.focus,
    this.enabled = true,
    this.onChoose,
  });
  final PhoneDictation dictation;
  final DictationMode mode;
  final String language;

  /// The user picked voice (true) or the keyboard (false) with this key.
  final ValueChanged<bool>? onChoose;

  /// The text field's focus, taken when the keyboard comes back.
  final FocusNode focus;

  /// Whether the pad may be opened; leaving it is always possible.
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final busy = dictation.busy;
    final (icon, label) = busy
        ? (LucideIcons.x, _t(language, '取消', 'Cancel'))
        : mode.pad
        ? (LucideIcons.keyboard, _t(language, '键盘输入', 'Keyboard'))
        : (null, _t(language, '语音输入', 'Voice input'));
    return DictationCollapse(
      collapsed: mode.holding,
      child: IconButton(
        tooltip: label,
        onPressed: busy
            ? () => unawaited(dictation.cancel())
            : mode.pad
            ? () {
                mode.close();
                onChoose?.call(false);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (context.mounted) focus.requestFocus();
                });
              }
            : !enabled
            ? null
            : () {
                FocusManager.instance.primaryFocus?.unfocus();
                dictation.notice = '';
                mode.open();
                onChoose?.call(true);
              },
        icon: icon == null
            ? Icon(
                LucideIcons.audioLines,
                key: const ValueKey('composer.voiceWaves'),
                size: 22,
                color: Nova.secondary,
              )
            : Icon(icon, size: 22, color: Nova.secondary),
      ),
    );
  }
}

/// Folds a composer key away sideways so the held pad fills the row.
class DictationCollapse extends StatelessWidget {
  const DictationCollapse({
    super.key,
    required this.collapsed,
    required this.child,
  });
  final bool collapsed;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: collapsed,
    child: ExcludeSemantics(
      excluding: collapsed,
      child: ClipRect(
        child: AnimatedAlign(
          alignment: Alignment.center,
          widthFactor: collapsed ? 0 : 1,
          heightFactor: 1,
          duration: _motion(context, NovaMotion.quick),
          curve: NovaMotion.standard,
          child: child,
        ),
      ),
    ),
  );
}

Duration _motion(BuildContext context, Duration d) =>
    NovaMotion.of(context).reduced ? Duration.zero : d;

/// Press-and-hold surface in place of the text field. Release transcribes,
/// sliding up off it first discards. Screen readers activate it to start and
/// again to end.
class DictationPad extends StatefulWidget {
  const DictationPad({
    super.key,
    required this.dictation,
    required this.mode,
    required this.language,
    required this.enabled,
    required this.hasDraft,
    required this.onBegin,
  });
  final PhoneDictation dictation;
  final DictationMode mode;
  final String language;
  final bool enabled;
  final bool hasDraft;
  final VoidCallback onBegin;

  static const height = 48.0;

  /// The composer's glass colour while the pad is live: voice while it
  /// records, red once releasing would discard; none otherwise. On glass the
  /// pill itself takes the colour, so the pad draws no panel of its own.
  static Color? glassTint(PhoneDictation dictation, DictationMode mode) {
    if (!novaGlassAvailable) return null;
    final live = dictation.recording || (mode.holding && dictation.starting);
    if (!live) return null;
    return mode.armed ? Nova.red : Nova.voice;
  }

  static const _cancelDistance = 48.0;
  static const _shortest = Duration(milliseconds: 300);

  @override
  State<DictationPad> createState() => _DictationPadState();
}

class _DictationPadState extends State<DictationPad> {
  bool _wasRecording = false;

  /// This touch started the microphone on contact, before it became a hold.
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _wasRecording = widget.dictation.recording;
    widget.dictation.addListener(_dictationChanged);
  }

  @override
  void didUpdateWidget(DictationPad old) {
    super.didUpdateWidget(old);
    if (old.dictation != widget.dictation) {
      old.dictation.removeListener(_dictationChanged);
      widget.dictation.addListener(_dictationChanged);
    }
  }

  @override
  void dispose() {
    final dictation = widget.dictation, mode = widget.mode;
    dictation.removeListener(_dictationChanged);
    // Nothing is left to release, so capture must not outlive the pad. The
    // tree is locked here; listeners rebuild after the frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mode.holding) mode._press(false);
      if (dictation.starting || dictation.recording) {
        unawaited(dictation.cancel());
      }
    });
    super.dispose();
  }

  void _dictationChanged() {
    final recording = widget.dictation.recording;
    if (recording && !_wasRecording) unawaited(HapticFeedback.mediumImpact());
    _wasRecording = recording;
    // The limit or a failure can end capture while the finger is still down.
    if (!recording && !widget.dictation.starting) widget.mode._press(false);
  }

  void _begin() {
    widget.mode.hint = DictationHint.none;
    widget.onBegin();
  }

  /// The microphone starts on contact: it takes a moment to deliver sound,
  /// and waiting for the hold to register first cut off the first words.
  void _down(PointerDownEvent _) {
    if (!widget.enabled || widget.dictation.busy) return;
    _pressed = true;
    _begin();
  }

  /// A touch that never became a hold (a tap, a scroll) lets go of the
  /// microphone it started; a hold ends in [_end].
  void _up(PointerEvent _) {
    final dictation = widget.dictation;
    if (_pressed &&
        !widget.mode.holding &&
        (dictation.starting || dictation.recording)) {
      unawaited(dictation.cancel());
    }
    _pressed = false;
  }

  void _start(LongPressStartDetails _) {
    if (!_pressed) {
      if (!widget.enabled || widget.dictation.busy) return;
      _begin();
    }
    if (widget.dictation.busy) widget.mode._press(true);
  }

  void _move(LongPressMoveUpdateDetails details) {
    final mode = widget.mode;
    if (!mode.holding) return;
    final armed = details.localPosition.dy < -DictationPad._cancelDistance;
    if (armed == mode.armed) return;
    unawaited(HapticFeedback.selectionClick());
    mode._press(true, armed: armed);
  }

  void _end() {
    final mode = widget.mode, dictation = widget.dictation;
    if (!mode.holding) return;
    final armed = mode.armed;
    mode._press(false);
    if (armed) {
      unawaited(dictation.cancel());
    } else if (dictation.starting || dictation.recording) {
      _finish();
    }
  }

  void _finish() {
    final dictation = widget.dictation;
    if (dictation.starting ||
        dictation.meter.captured < DictationPad._shortest) {
      unawaited(dictation.cancel());
      widget.mode.hint = DictationHint.tooShort;
    } else {
      unawaited(dictation.finish());
    }
  }

  void _touchLost() {
    if (!widget.mode.holding) return;
    widget.mode._press(false);
    unawaited(widget.dictation.cancel());
  }

  void _activate() {
    final dictation = widget.dictation;
    if (dictation.starting || dictation.recording) {
      _finish();
    } else if (widget.enabled && !dictation.busy) {
      _begin();
    }
  }

  /// At rest the pad is a faint wash of the text colour, so the glass
  /// composer shows through instead of a solid patch; off glass, the inset
  /// grey of other wells.
  Color get _idleFill =>
      novaGlassAvailable ? Nova.text.withValues(alpha: .07) : Nova.inset;

  @override
  Widget build(BuildContext context) {
    final dictation = widget.dictation, mode = widget.mode;
    final recording = dictation.recording;
    // Lit only once sound arrives, so nobody starts talking into a microphone
    // that is still starting.
    final live = recording;
    final label = dictation.transcribing
        ? _t(widget.language, '正在识别…', 'Transcribing…')
        : widget.hasDraft
        ? _t(widget.language, '按住继续说', 'Hold to add')
        : _t(widget.language, '按住说话', 'Hold to speak');
    return Semantics(
      container: true,
      button: true,
      enabled: widget.enabled || dictation.busy,
      label: live ? _t(widget.language, '结束录音', 'End recording') : label,
      onTap: widget.enabled || live ? _activate : null,
      excludeSemantics: true,
      child: Listener(
        onPointerDown: _down,
        onPointerUp: _up,
        onPointerCancel: _up,
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          gestures: {
            LongPressGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  LongPressGestureRecognizer
                >(
                  () => LongPressGestureRecognizer(
                    duration: const Duration(milliseconds: 120),
                  ),
                  (recognizer) => recognizer
                    ..onLongPressStart = _start
                    ..onLongPressMoveUpdate = _move
                    ..onLongPressEnd = ((_) => _end())
                    ..onLongPressCancel = _touchLost,
                ),
            TapGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  TapGestureRecognizer.new,
                  (recognizer) => recognizer.onTap = () {
                    if (widget.enabled && !dictation.busy) {
                      mode.hint = DictationHint.hold;
                    }
                  },
                ),
          },
          child: AnimatedContainer(
            duration: _motion(context, NovaMotion.press),
            curve: NovaMotion.standard,
            height: DictationPad.height,
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(horizontal: live ? 14 : 6),
            decoration: BoxDecoration(
              color: live && novaGlassAvailable
                  ? Colors.transparent
                  : live
                  ? (mode.armed ? Nova.red : Nova.voice)
                  : dictation.transcribing
                  ? _idleFill.withValues(alpha: 0)
                  : _idleFill,
              // Concentric with the composer pill: 26 less its 6 padding.
              borderRadius: BorderRadius.circular(20),
            ),
            child: live
                ? ListenableBuilder(
                    listenable: dictation.meter,
                    builder: (_, _) => CustomPaint(
                      size: const Size(double.infinity, 28),
                      painter: _WavePainter(
                        List.of(dictation.meter.levels),
                        Nova.onAccent,
                      ),
                    ),
                  )
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        color: dictation.transcribing
                            ? Nova.secondary
                            : widget.enabled
                            ? Nova.text
                            : Nova.tertiary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// Rounded bars around the middle line, newest on the right. Narrow pads show
/// fewer bars rather than thinner ones.
class _WavePainter extends CustomPainter {
  _WavePainter(this.levels, this.color);
  final List<double> levels;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const bar = 3.0, step = 6.0;
    final count = (size.width / step).floor().clamp(0, levels.length);
    final paint = Paint()
      ..color = color
      ..strokeWidth = bar
      ..strokeCap = StrokeCap.round;
    final left = (size.width - (count - 1) * step) / 2;
    for (var i = 0; i < count; i++) {
      final level = levels[levels.length - count + i];
      final half = (level * (size.height - bar)).clamp(1.0, size.height) / 2;
      final x = left + i * step;
      canvas.drawLine(
        Offset(x, size.height / 2 - half),
        Offset(x, size.height / 2 + half),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => true;
}

/// Line above the pad: what releasing does, how long is left, or why speech
/// did not become text. Empty while typing.
class DictationStatus extends StatelessWidget {
  const DictationStatus({
    super.key,
    required this.dictation,
    required this.mode,
    required this.language,
    required this.onSettings,
    this.sends = false,
  });
  final PhoneDictation dictation;
  final DictationMode mode;
  final String language;
  final VoidCallback onSettings;

  /// Releasing sends the words instead of leaving them as a draft.
  final bool sends;

  String t(String zh, String en) => _t(language, zh, en);

  String get _notice => switch (dictation.notice) {
    'microphone_denied' => t(
      '请在系统设置中允许麦克风访问',
      'Allow microphone access in Settings',
    ),
    'dictation_settings_required' => t(
      '请先配置语音识别服务',
      'Configure a speech recognition service first',
    ),
    'dictation_empty' => t(
      '没有识别到内容，草稿已保留',
      'No speech recognized. Draft preserved.',
    ),
    'experience_quota_exhausted' => t(
      '今天的体验听写时长用完了，明天恢复；也可以在语音设置里填自己的服务。',
      'Today’s trial dictation time is used up. It comes back tomorrow, or add your own service in voice settings.',
    ),
    'experience_busy' => t(
      '体验听写现在有点忙，过一会儿再试。草稿给你留着。',
      'Trial dictation is busy right now. Try again in a moment. Your draft is kept.',
    ),
    'experience_inactive' => t(
      '体验码已失效，听写用不了了。可以在语音设置里填自己的服务。',
      'The trial code is no longer active, so dictation is off. You can add your own service in voice settings.',
    ),
    'audio_in_use' => t(
      '麦克风正被其他功能使用',
      'The microphone is in use by another feature',
    ),
    _ => t('刚才没听清，草稿给你留着。', 'I didn’t catch that. Your draft is kept.'),
  };

  String _clock(Duration captured) {
    final left = PhoneDictation.limit - captured;
    if (left <= const Duration(seconds: 10)) {
      return t('还剩 ${left.inSeconds} 秒', '${left.inSeconds} s left');
    }
    final seconds = captured.inSeconds;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  /// What the line says now; null when it has nothing to say.
  Widget? _content() {
    if (!mode.pad) return null;
    final style = TextStyle(color: Nova.secondary, fontSize: 13, height: 1.35);
    final Widget content;
    if (dictation.starting || dictation.recording) {
      content = Wrap(
        alignment: WrapAlignment.center,
        spacing: 10,
        children: [
          Text(
            mode.armed
                ? t('松手取消', 'Release to cancel')
                : mode.holding
                ? sends
                      ? t('松开发送 · 上滑取消', 'Release to send · slide up to cancel')
                      : t(
                          '松开转文字 · 上滑取消',
                          'Release for text · slide up to cancel',
                        )
                : t('正在录音', 'Recording'),
            textAlign: TextAlign.center,
            style: mode.armed ? style.copyWith(color: Nova.red) : style,
          ),
          ListenableBuilder(
            listenable: dictation.meter,
            builder: (_, _) => ExcludeSemantics(
              child: Text(
                _clock(dictation.meter.captured),
                style: style.copyWith(
                  color: Nova.text,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ],
      );
    } else if (dictation.transcribing) {
      if (dictation.partial.isEmpty) return null;
      content = Text(
        dictation.partial,
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: style,
      );
    } else if (dictation.notice.isNotEmpty) {
      final message = Text(_notice, textAlign: TextAlign.center, style: style);
      content = dictation.notice == 'dictation_settings_required'
          ? Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(child: message),
                TextButton(
                  onPressed: onSettings,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(48, 44),
                  ),
                  child: Text(
                    t('设置', 'Settings'),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            )
          : message;
    } else if (mode.hint != DictationHint.none) {
      content = Text(
        mode.hint == DictationHint.tooShort
            ? t('说话时间太短', 'Too short to transcribe')
            : sends
            ? t('按住说话，松开发送', 'Hold to speak, release to send')
            : t('按住说话，松开转文字', 'Hold to speak, release to transcribe'),
        textAlign: TextAlign.center,
        style: style,
      );
    } else {
      return null;
    }
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
        child: content,
      ),
    );
  }

  /// The line opens above the composer when it has something to say and
  /// closes when it is done, rather than pushing the list in one frame.
  @override
  Widget build(BuildContext context) {
    final content = _content();
    return NovaPresence(
      visible: content != null,
      axisAlignment: 1,
      child: content ?? const SizedBox.shrink(),
    );
  }
}
