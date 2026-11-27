import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/theme.dart';
import '../voice/speech_player.dart';
import '../voice/tts_failure_copy.dart';
import '../voice/voice_provider_factory.dart';

/// A proactive message the Host also wants spoken. The Host sends only the
/// script and a length estimate; this phone synthesizes it with its own speech
/// service. Anything malformed is ignored and the message shows as plain text.
class SpaceVoice {
  const SpaceVoice(this.script, this.duration);
  final String script;
  final Duration duration;
  static const maxScript = 400;

  static SpaceVoice? parse(Object? raw) {
    if (raw is! Map) return null;
    final script = raw['script'], ms = raw['duration_ms'];
    if (script is! String || ms is! int) return null;
    final trimmed = script.trim();
    if (trimmed.isEmpty || script.length > maxScript || ms < 0) return null;
    return SpaceVoice(trimmed, Duration(milliseconds: ms.clamp(0, 600000)));
  }
}

/// Spoken-message state of the Space screen: whether this phone can speak, and
/// which messages were already heard.
class SpaceVoiceMessages extends ChangeNotifier with WidgetsBindingObserver {
  SpaceVoiceMessages(this.player, {this.maxHeard = 512}) {
    WidgetsBinding.instance.addObserver(this);
    unawaited(refresh());
    _loading = _load();
  }
  final SpeechPlayer player;
  final int maxHeard;
  static const heardKey = 'nova.space.voice.heard.v1';
  bool available = false, loaded = false, _disposed = false;
  final _heard = <String>[];
  late final Future<void> _loading;

  bool isHeard(String id) => _heard.contains(id);

  /// Cheap, offline: reads the saved speech settings and builds the adapter.
  Future<void> refresh() async {
    var next = false;
    try {
      next = voiceTtsAvailable(await player.readConfiguration());
    } catch (_) {}
    if (_disposed || next == available) return;
    available = next;
    notifyListeners();
  }

  Future<void> _load() async {
    try {
      final saved =
          (await SharedPreferences.getInstance()).getStringList(heardKey) ??
          const [];
      // Saved ids are older than anything heard while this was loading.
      _heard.insertAll(0, saved.where((id) => !_heard.contains(id)).toList());
      _trim();
    } catch (_) {}
    loaded = true;
    if (!_disposed) notifyListeners();
  }

  void _trim() {
    if (_heard.length > maxHeard) {
      _heard.removeRange(0, _heard.length - maxHeard);
    }
  }

  Future<void> markHeard(String id) async {
    if (_heard.contains(id)) return;
    _heard.add(id);
    _trim();
    if (!_disposed) notifyListeners();
    // Saving before the list is loaded would drop everything heard earlier.
    await _loading;
    try {
      await (await SharedPreferences.getInstance()).setStringList(
        heardKey,
        List.of(_heard),
      );
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    player.dispose();
    super.dispose();
  }
}

/// Design A: a standalone voice bubble. Tap plays, long press opens the menu;
/// the transcript is hidden until asked for, or shown if playback fails.
class SpaceVoiceBubble extends StatefulWidget {
  const SpaceVoiceBubble({
    super.key,
    required this.messageId,
    required this.voice,
    required this.text,
    required this.messages,
    this.language = 'zh',
  });
  final String messageId, text, language;
  final SpaceVoice voice;
  final SpaceVoiceMessages messages;
  @override
  State<SpaceVoiceBubble> createState() => _SpaceVoiceBubbleState();
}

class _SpaceVoiceBubbleState extends State<SpaceVoiceBubble> {
  bool _expanded = false;
  String? _notice;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  SpeechPlayer get _player => widget.messages.player;
  bool get _mine => _player.tag == widget.messageId;
  SpeechPhase get _phase => _mine ? _player.phase : SpeechPhase.idle;

  @override
  void initState() {
    super.initState();
    _player.addListener(_changed);
    widget.messages.addListener(_changed);
  }

  @override
  void dispose() {
    _player.removeListener(_changed);
    widget.messages.removeListener(_changed);
    // Scrolling a bubble out of view keeps its clip playing: the player is
    // shared and stops when the screen itself goes (SpaceVoiceMessages).
    super.dispose();
  }

  @override
  void didUpdateWidget(SpaceVoiceBubble old) {
    super.didUpdateWidget(old);
    if (old.messages != widget.messages) {
      old.messages.removeListener(_changed);
      old.messages.player.removeListener(_changed);
      widget.messages.addListener(_changed);
      _player.addListener(_changed);
    }
    // Another message in this slot starts folded, without the old notice.
    if (old.messageId != widget.messageId) {
      _expanded = false;
      _notice = null;
    }
  }

  void _changed() {
    if (!mounted) return;
    // Marked once audio really starts, so a failed tap never clears the dot.
    if (_phase == SpeechPhase.playing) {
      unawaited(widget.messages.markHeard(widget.messageId));
    }
    setState(() {});
  }

  int get _seconds =>
      (widget.voice.duration.inMilliseconds / 1000).round().clamp(1, 600);

  Future<void> _toggle() async {
    if (_phase != SpeechPhase.idle) {
      await _player.stop();
      return;
    }
    setState(() => _notice = null);
    final result = await _player.speak(
      widget.messageId,
      widget.voice.script,
      id: widget.messageId,
    );
    if (!mounted) return;
    switch (result.outcome) {
      case SpeechOutcome.completed:
        break;
      case SpeechOutcome.stopped:
        break;
      case SpeechOutcome.inUse:
        setState(
          () => _notice = t(
            '正在通话或语音输入，暂时无法播放',
            'Audio is in use by a call or dictation',
          ),
        );
      case SpeechOutcome.unavailable:
        setState(() {
          _expanded = true;
          _notice = t(
            '未配置可用的语音合成，已显示文字',
            'Speech synthesis is not set up; showing the text',
          );
        });
      case SpeechOutcome.failed:
        setState(() {
          _expanded = true;
          _notice =
              ttsFailureText(result.code, t) ??
              t('语音合成失败，已显示文字', 'Speech synthesis failed; showing the text');
        });
    }
  }

  String get _transcript {
    final script = widget.voice.script, original = widget.text.trim();
    return [
      script,
      if (original.isNotEmpty && original != script) original,
    ].join('\n\n');
  }

  /// Reading the text counts as having heard the message.
  void _toggleText() {
    setState(() => _expanded = !_expanded);
    if (_expanded) unawaited(widget.messages.markHeard(widget.messageId));
  }

  Future<void> _menu() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const ValueKey('voice.menu.transcript'),
              leading: Icon(
                _expanded ? LucideIcons.chevronUp : LucideIcons.textAlignStart,
              ),
              title: Text(
                _expanded ? t('收起文本', 'Hide text') : t('转文本', 'Show text'),
              ),
              onTap: () => Navigator.pop(context, 'toggle'),
            ),
            ListTile(
              key: const ValueKey('voice.menu.copy'),
              leading: const Icon(LucideIcons.copy),
              title: Text(t('复制文本', 'Copy text')),
              onTap: () => Navigator.pop(context, 'copy'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'toggle') {
      _toggleText();
    } else if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: widget.voice.script));
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(t('已复制', 'Copied')),
            duration: const Duration(milliseconds: 1200),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final phase = _phase;
    final heard = widget.messages.isHeard(widget.messageId);
    final unheard = widget.messages.loaded && !heard;
    final label = [
      t('语音消息', 'Voice message'),
      t('约$_seconds秒', 'about $_seconds seconds'),
      if (unheard) t('未听', 'unheard'),
    ].join(widget.language == 'zh' ? '，' : ', ');
    final active = phase != SpeechPhase.idle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          container: true,
          button: true,
          label: label,
          value: switch (phase) {
            SpeechPhase.idle => t('点按播放', 'Tap to play'),
            SpeechPhase.loading => t('正在合成', 'Preparing'),
            SpeechPhase.playing => t('正在播放，点按停止', 'Playing, tap to stop'),
          },
          onTap: () => unawaited(_toggle()),
          onLongPress: () => unawaited(_menu()),
          customSemanticsActions: {
            CustomSemanticsAction(
              label: _expanded ? t('收起文本', 'Hide text') : t('转文本', 'Show text'),
            ): _toggleText,
          },
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Material(
                    color: Nova.wash,
                    borderRadius: BorderRadius.circular(NovaRadius.bubble),
                    child: InkWell(
                      key: const ValueKey('voice.bubble'),
                      borderRadius: BorderRadius.circular(NovaRadius.bubble),
                      onTap: () => unawaited(_toggle()),
                      onLongPress: () => unawaited(_menu()),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 180,
                          maxWidth: 280,
                          minHeight: 48,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 32,
                                height: 32,
                                child: phase == SpeechPhase.loading
                                    ? RepaintBoundary(
                                        child: Padding(
                                          padding: const EdgeInsets.all(6),
                                          child: CircularProgressIndicator(
                                            key: const ValueKey(
                                              'voice.loading',
                                            ),
                                            strokeWidth: 2,
                                            color: Nova.accent,
                                          ),
                                        ),
                                      )
                                    : Icon(
                                        active
                                            ? LucideIcons.square
                                            : LucideIcons.play,
                                        key: ValueKey(
                                          active ? 'voice.stop' : 'voice.play',
                                        ),
                                        size: 20,
                                        color: Nova.accent,
                                      ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _Waveform(
                                  seed: widget.messageId,
                                  active: phase == SpeechPhase.playing,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                t('约 $_seconds″', '~${_seconds}s'),
                                style: TextStyle(
                                  color: Nova.secondary,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (unheard) ...[
                  const SizedBox(width: 6),
                  Container(
                    key: const ValueKey('voice.unheard'),
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: Nova.red,
                      shape: BoxShape.circle,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_notice != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Semantics(
              liveRegion: true,
              child: Text(
                _notice!,
                key: const ValueKey('voice.notice'),
                style: TextStyle(color: Nova.amber, fontSize: 13, height: 1.4),
              ),
            ),
          ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SelectableText(
              _transcript,
              key: const ValueKey('voice.transcript'),
              style: TextStyle(color: Nova.text, fontSize: 16, height: 1.6),
            ),
          ),
      ],
    );
  }
}

/// A decorative placeholder: bar heights come from the message id, because the
/// clip does not exist until it is synthesized.
class _Waveform extends StatelessWidget {
  const _Waveform({required this.seed, required this.active});
  final String seed;
  final bool active;
  @override
  Widget build(BuildContext context) {
    var h = 17;
    for (final unit in seed.codeUnits) {
      h = (h * 31 + unit) & 0x7fffffff;
    }
    final bars = <double>[];
    for (var i = 0; i < 18; i++) {
      h = (h * 1103515245 + 12345) & 0x7fffffff;
      bars.add(6 + (h >> 8) % 17);
    }
    return SizedBox(
      height: 24,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final bar in bars)
            Container(
              width: 3,
              height: bar,
              decoration: BoxDecoration(
                color: active
                    ? Nova.accent
                    : Nova.accent.withValues(alpha: .45),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
        ],
      ),
    );
  }
}
