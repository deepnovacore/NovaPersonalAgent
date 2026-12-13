import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../personal/local_diary.dart' show DiaryModel;
import '../ui/components.dart';
import '../ui/motion.dart' show NovaMotion, NovaPressable, novaRoute;
import '../ui/pet_avatar.dart';
import '../ui/nova_notice.dart';
import '../ui/theme.dart';
import 'persona.dart';
import 'persona_draft.dart';
import 'persona_file.dart';

/// Opens 「定制你的伙伴」: the one place the assistant's portrait, name and
/// personality are changed. Without [persona] (a connected or sample Space)
/// only the portrait is this device's to change.
Future<void> openPersonaPage(
  BuildContext context, {
  required PetAvatarStore avatar,
  PersonaStore? persona,
  String name = defaultAssistantName,
  DiaryModel? model,
  VoidCallback? onModelServices,
  void Function(BuildContext page)? onSamples,
  String language = 'zh',
}) => Navigator.of(context).push<void>(
  novaRoute(
    (_) => PersonaPage(
      avatar: avatar,
      persona: persona,
      name: name,
      model: model,
      onModelServices: onModelServices,
      onSamples: onSamples,
      language: language,
    ),
  ),
);

/// Which file picker reads a `.nova-persona`; replaced in tests.
@visibleForTesting
Future<Uint8List?> Function() pickPersonaFile = () async {
  final file = await FilePicker.pickFile(type: FileType.any);
  final path = file?.path;
  if (path == null) return null;
  final handle = File(path);
  if (await handle.length() > personaFileMaxBytes) {
    throw const FormatException('persona_file_too_large');
  }
  return handle.readAsBytes();
};

class PersonaPage extends StatefulWidget {
  /// Importing a persona file is hidden for now; its code and tests stay so
  /// it can come back by flipping this.
  @visibleForTesting
  static bool showImport = false;

  const PersonaPage({
    super.key,
    required this.avatar,
    this.persona,
    this.name = defaultAssistantName,
    this.model,
    this.onModelServices,
    this.onSamples,
    this.language = 'zh',
  });

  final PetAvatarStore avatar;
  final PersonaStore? persona;

  /// Shown when there is no [persona] to read the name from.
  final String name;

  /// The cloud model that writes a personality from one line.
  final DiaryModel? model;
  final VoidCallback? onModelServices;

  /// Opens the sample people; null hides the card.
  final void Function(BuildContext page)? onSamples;
  final String language;

  @override
  State<PersonaPage> createState() => _PersonaPageState();
}

/// What the one-line idea has produced so far.
sealed class _Idea {}

class _Drafting extends _Idea {}

class _Drafted extends _Idea {
  _Drafted(this.hint, this.draft);
  final String hint;
  final PersonaDraft draft;
}

/// No cloud model: the line itself can still become the personality.
class _Plain extends _Idea {
  _Plain(this.hint);
  final String hint;
}

class _Failed extends _Idea {
  _Failed(this.message);
  final String message;
}

/// A shared persona read from a file, waiting to be used or dropped.
typedef _Import = ({PersonaFile file, String? summary, String? sample});

class _PersonaPageState extends State<PersonaPage> {
  final _hint = TextEditingController();
  final _cancel = Completer<void>();

  /// The import being read; its sample line is asked for with this token, and
  /// [_importRun] tells a finished older read from the current one.
  Completer<void>? _importCancel;
  var _importRun = 0;
  _Idea? _idea;
  _Import? _import;
  String? _importError;
  bool _reading = false;

  /// A change is being written; every way of starting another is held.
  bool _applying = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _hint.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    if (!_cancel.isCompleted) _cancel.complete();
    _cancelImport();
    _hint.dispose();
    super.dispose();
  }

  Persona? get _current => widget.persona?.persona;
  String get _name => _current?.name ?? widget.name;

  /// Shows [text]; with [undo], a 撤销 that stays usable after this page
  /// closes (its strings are read now). [closed] runs once it can no longer
  /// be tapped.
  void _say(
    String text, {
    Future<void> Function()? undo,
    VoidCallback? closed,
    NovaNoticeTone? tone,
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    final undoLabel = t('撤销', 'Undo');
    final failed = t('没能撤销，它刚刚又被改过。', 'Couldn’t undo; it changed again since.');
    NovaFloatingNotice.showIn(
      overlay,
      title: text,
      tone:
          tone ??
          (undo == null ? NovaNoticeTone.error : NovaNoticeTone.success),
      duration: Duration(seconds: undo == null ? 4 : 6),
      actionLabel: undo == null ? null : undoLabel,
      onAction: undo == null
          ? null
          : () => unawaited(
              undo().catchError((Object _) {
                // The page may be long gone by the time undo is refused.
                if (overlay.mounted) {
                  NovaFloatingNotice.showIn(
                    overlay,
                    title: failed,
                    tone: NovaNoticeTone.error,
                  );
                }
              }),
            ),
      onClosed: closed,
    );
  }

  /// One change at a time: a second tap while the first is being written is
  /// ignored, never raced against it.
  Future<bool> _apply(
    Persona next, {
    required String done,
    Uint8List? image,
    bool defaultPortrait = false,
  }) async {
    if (_applying) return false;
    setState(() => _applying = true);
    try {
      return await _applyWhole(
        next,
        done: done,
        image: image,
        defaultPortrait: defaultPortrait,
      );
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// Every change goes in whole and can be taken back from the same bar.
  Future<bool> _applyWhole(
    Persona next, {
    required String done,
    Uint8List? image,
    bool defaultPortrait = false,
  }) async {
    final store = widget.persona;
    if (store == null) return false;
    final avatar = widget.avatar;
    void unusable() {
      if (mounted) {
        _say(
          t('这张形象用不了，人设没有换。', 'That portrait can’t be used; nothing changed.'),
        );
      }
    }

    // A picked image goes in first (it covers the old preset at once); going
    // back to a preset's own portrait waits for the persona, so the old
    // preset never flashes in between.
    var portrait = image != null ? await avatar.installImage(image) : null;
    if (image != null && portrait == null) {
      unusable();
      return false;
    }
    try {
      final previous = await store.apply(
        name: next.name,
        style: next.style,
        summary: next.summary,
        preset: next.preset,
        expectedVersion: store.persona.version,
      );
      final version = store.persona.version;
      if (defaultPortrait) {
        portrait = await avatar.installDefault();
        if (portrait == null) {
          // Whole or not at all: the persona goes back.
          await store.apply(
            name: previous.name,
            style: previous.style,
            summary: previous.summary,
            preset: previous.preset,
            expectedVersion: version,
          );
          unusable();
          return false;
        }
      }
      final kept = portrait;
      if (!mounted) {
        if (kept != null) await avatar.discard(kept);
        return true;
      }
      var undoing = false;
      _say(
        done,
        // Whole or not at all: the persona goes back first (refused if it
        // changed since), then the portrait; a portrait that won't go back
        // puts the persona forward again.
        undo: () async {
          undoing = true;
          try {
            await store.apply(
              name: previous.name,
              style: previous.style,
              summary: previous.summary,
              preset: previous.preset,
              expectedVersion: version,
            );
            if (kept != null && !await avatar.restore(kept)) {
              await store.apply(
                name: next.name,
                style: next.style,
                summary: next.summary,
                preset: next.preset,
                expectedVersion: version + 1,
              );
              throw StateError('stale');
            }
          } finally {
            if (kept != null) await avatar.discard(kept);
          }
        },
        // Tapping 撤销 also closes the bar; only an untouched bar discards.
        closed: kept == null
            ? null
            : () {
                if (!undoing) unawaited(avatar.discard(kept));
              },
      );
      return true;
    } catch (_) {
      if (portrait != null) await avatar.restore(portrait);
      if (mounted) _say(t('没保存成功，请再试一次。', 'Couldn’t save. Please try again.'));
      return false;
    }
  }

  /// A pick of the person's own is being read and checked; an import's
  /// portrait shows its progress in the import row instead.
  bool _picking = false;

  Future<void> _changePortrait() async {
    final avatar = widget.avatar;
    final choice = await showNovaActions(
      context,
      language: widget.language,
      actions: [
        (
          value: 'pick',
          label: t('从相册选图片或待机视频', 'Choose an image or idle video (MP4)'),
          destructive: false,
        ),
        if (avatar.hasCustom)
          (
            value: 'reset',
            label: t('用默认形象', 'Use the default'),
            destructive: false,
          ),
      ],
    );
    if (choice == 'pick') {
      setState(() => _picking = true);
      try {
        await avatar.pickCustomImage();
      } finally {
        if (mounted) setState(() => _picking = false);
      }
    }
    if (choice == 'reset') await avatar.resetToDefault();
  }

  Future<void> _editName() async {
    if (_applying) return;
    final current = _current!;
    // The default reads 诺诺 / Nova, never the stored NearSide.
    final shown = assistantNameIn(current.name, widget.language);
    final value = await editTextSheet(
      context,
      language: widget.language,
      title: t('名字', 'Name'),
      value: shown,
      limit: personaNameMax,
    );
    if (value == null || value == shown || !mounted) return;
    if (!personaNameValid(value)) {
      _say(t('这个名字用不了，换一个试试。', 'That name can’t be used. Try another.'));
      return;
    }
    // Back to the default's own name is the default (Nova the store reads
    // as it already).
    final name = value.trim() == defaultAssistantNameZh
        ? defaultAssistantName
        : value;
    if (name == current.name) return;
    await _apply(
      Persona(
        name: name,
        style: current.style,
        summary: current.summary,
        preset: current.preset,
      ),
      done: t('已改名', 'Name changed'),
    );
  }

  Future<void> _editStyle() async {
    if (_applying) return;
    final current = _current!;
    final value = await editTextSheet(
      context,
      language: widget.language,
      title: t('性格', 'Personality'),
      value: current.style,
      hint: t(
        '比如：毒舌但心软的猫；像老派绅士一样讲究',
        'For example: a sharp-tongued cat with a soft heart',
      ),
      limit: personaStyleMax,
      lines: 4,
    );
    if (value == null || value == current.style || !mounted) return;
    if (value.contains('<!--')) {
      _say(t('这段性格里有用不了的字符。', 'That text has characters that can’t be used.'));
      return;
    }
    // A hand-written style has no written gist; it is read off the text.
    await _apply(
      Persona(name: current.name, style: value, preset: current.preset),
      done: t('已换成新性格', 'New personality in place'),
    );
  }

  Future<void> _draft({String? previous}) async {
    final hint = _hint.text.trim();
    if (hint.isEmpty || _idea is _Drafting) return;
    FocusScope.of(context).unfocus();
    final model = widget.model;
    if (model == null) {
      setState(() => _idea = _Plain(hint));
      return;
    }
    setState(() => _idea = _Drafting());
    _Idea result;
    try {
      result = _Drafted(
        hint,
        await draftPersona(
          model,
          language: widget.language,
          assistantName: _name,
          hint: hint,
          previous: previous,
          cancelled: _cancel.future,
        ),
      );
    } on StateError catch (error) {
      if (!mounted) return;
      result = error.message == 'no_model'
          ? _Plain(hint)
          : _Failed(t('没生成出来，再试一次。', 'Nothing came back. Try again.'));
    } on ArgumentError {
      if (!mounted) return;
      result = _Failed(
        t('这句话里没有能用的描述。', 'There’s nothing usable in that line.'),
      );
    } catch (_) {
      if (!mounted) return;
      result = _Failed(t('没生成出来，再试一次。', 'Nothing came back. Try again.'));
    }
    if (mounted) setState(() => _idea = result);
  }

  Future<void> _use(String style, String? summary) async {
    final current = _current!;
    final applied = await _apply(
      Persona(
        name: current.name,
        style: clipUtf16(style, personaStyleMax),
        summary: summary,
        // A new personality keeps the character it is on, like a new name.
        preset: current.preset,
      ),
      done: t('已换成新性格', 'New personality in place'),
    );
    if (applied && mounted) {
      _hint.clear();
      setState(() => _idea = null);
    }
  }

  Future<void> _readFile() async {
    if (_reading) return;
    final run = ++_importRun;
    final cancel = _importCancel = Completer<void>();
    // False once the page is gone or this import was dropped or used.
    bool live() => mounted && run == _importRun;
    setState(() {
      _reading = true;
      _importError = null;
      _import = null;
    });
    try {
      final bytes = await pickPersonaFile();
      if (bytes == null) return;
      final file = parsePersonaFile(bytes, widget.language);
      if (!live()) return;
      setState(() => _import = (file: file, summary: null, sample: null));
      final model = widget.model;
      if (model == null || file.style.isEmpty) return;
      try {
        final draft = await draftPersona(
          model,
          language: widget.language,
          assistantName: file.name,
          style: file.style,
          cancelled: cancel.future,
        );
        if (live() && _import?.file == file) {
          setState(
            () => _import = (
              file: file,
              summary: draft.summary,
              sample: draft.sample,
            ),
          );
        }
      } catch (_) {
        // The preview line is a nicety; the file is usable without it.
      }
    } on FormatException catch (error) {
      if (live()) {
        setState(
          () => _importError = error.message == 'persona_file_too_large'
              ? t('这个人设文件太大了。', 'That persona file is too large.')
              : t('这不是一个能用的人设文件。', 'That isn’t a usable persona file.'),
        );
      }
    } catch (_) {
      if (live()) {
        setState(() => _importError = t('这个文件打不开。', 'That file won’t open.'));
      }
    } finally {
      if (live()) setState(() => _reading = false);
    }
  }

  /// Drops the import in flight: its sample line is no longer asked for, and
  /// what it still brings back is ignored. Call inside setState.
  void _cancelImport() {
    _importRun++;
    if (_importCancel case final cancel? when !cancel.isCompleted) {
      cancel.complete();
    }
    _importCancel = null;
    _reading = false;
  }

  Future<void> _useImport(_Import preview) async {
    if (_applying) return;
    // The card is being acted on; its sample line no longer matters.
    setState(_cancelImport);
    final applied = await _apply(
      Persona(
        name: preview.file.name,
        style: preview.file.style,
        summary: preview.summary,
      ),
      image: preview.file.avatar,
      done: t('已换成${preview.file.name}', 'Switched to ${preview.file.name}'),
    );
    // Only its own card goes: another file may have been read meanwhile.
    if (applied && mounted && _import?.file == preview.file) {
      setState(() => _import = null);
    }
  }

  String _avatarError(String code) => switch (code) {
    'image_too_large' => t(
      '图片超过 8 MB，请选择更小的图片。',
      'The image is larger than 8 MB. Choose a smaller one.',
    ),
    'image_decode_failed' || 'image_encode_failed' => t(
      '无法读取这张图片，请换一张。',
      'Could not read this image. Try another one.',
    ),
    'video_too_large' => t(
      '视频超过 8 MB，请选小一点的。',
      'The video is larger than 8 MB. Choose a smaller one.',
    ),
    'video_too_long' => t(
      '待机视频最长 15 秒，请剪短一点再选。',
      'Idle videos can be up to 15 seconds. Trim it and try again.',
    ),
    'video_too_small' => t(
      '视频太小，短边至少 256 像素。',
      'The video is too small. Its short side needs at least 256 pixels.',
    ),
    'video_decode_failed' => t(
      '无法播放这段视频，请换一段。',
      'Could not play this video. Try another one.',
    ),
    _ => t('未能保存形象，请重试。', 'Could not save the portrait. Please retry.'),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.avatar, ?widget.persona]),
    builder: (context, _) => NovaPage(
      title: t('编辑人设', 'Edit persona'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          0,
          8,
          0,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          _portrait(),
          const SizedBox(height: 12),
          if (_current case final persona?) ...[
            if (publicPersonaPresets.length >= 2) _presets(persona),
            NovaSection(
              surface: Nova.sheetCell,
              children: [
                _field(
                  'persona.name',
                  t('名字', 'Name'),
                  assistantNameIn(persona.name, widget.language),
                  _editName,
                ),
                _field(
                  'persona.style',
                  t('性格', 'Personality'),
                  personaSummary(persona, widget.language),
                  _editStyle,
                ),
              ],
            ),
            _strength(persona),
            _ideaField(),
            ..._ideaResult(),
            if (PersonaPage.showImport) ...[_importRow(), ..._importResult()],
          ] else
            NovaSection(
              surface: Nova.sheetCell,
              children: [_field('persona.name', t('名字', 'Name'), _name, null)],
            ),
          if (widget.onSamples case final open?) _samples(open),
        ],
      ),
    ),
  );

  Future<void> _setStrength(PersonaStrength? value) async {
    final store = widget.persona;
    if (value == null || store == null || _applying) return;
    setState(() => _applying = true);
    try {
      await store.updateStrength(strength: value);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  /// The one reply a level would give, so the setting shows what it does.
  String _strengthLine(Persona persona) {
    switch (persona.strength) {
      case PersonaStrength.off:
        return t(
          '明天上午 10 点提醒你交报销。',
          'I’ll remind you to file your expenses at 10 am tomorrow.',
        );
      case PersonaStrength.light:
        return t(
          '明天上午 10 点提醒你交报销，记下了。',
          'I’ll remind you to file your expenses at 10 am tomorrow. Noted.',
        );
      case PersonaStrength.standard:
        final id =
            persona.preset ??
            (persona.name.trim() == defaultAssistantName ? 'nova' : null);
        final line = switch (id) {
          'nova' => t(
            '好的，明天上午 10 点提醒你交报销，到时候我叫你。',
            'Got it. I’ll remind you at 10 am tomorrow to file your expenses.',
          ),
          'sprig' => t(
            '记下了，明天上午 10 点提醒你交报销，先把票据理一理就好。',
            'Noted. I’ll remind you at 10 am tomorrow; just sort the receipts first.',
          ),
          'mallow' => t(
            '好哒，明天上午 10 点提醒你交报销，别担心，我记着呢。',
            'Okie, I’ll remind you at 10 am tomorrow to file your expenses. No worries, I’ve got it.',
          ),
          'pip' => t(
            '收到！明天上午 10 点提醒你交报销，票据别忘了带。',
            'Got it! Reminder set for 10 am tomorrow to file your expenses. Bring the receipts.',
          ),
          _ => null,
        };
        return line ??
            t(
              '明天上午 10 点提醒你交报销，记下了。会按你设的性格来说。',
              'I’ll remind you to file your expenses at 10 am tomorrow, in the personality you set.',
            );
    }
  }

  Widget _strength(Persona persona) => NovaSection(
    header: t('个性浓度', 'How much personality'),
    surface: Nova.sheetCell,
    children: [
      Container(
        color: Nova.sheetCell,
        padding: const EdgeInsets.all(10),
        child: CupertinoSlidingSegmentedControl<PersonaStrength>(
          key: const ValueKey('persona.strength'),
          groupValue: persona.strength,
          children: {
            PersonaStrength.off: Text(t('不加', 'None')),
            PersonaStrength.light: Text(t('一点点', 'A little')),
            PersonaStrength.standard: Text(t('满满', 'Full')),
          },
          onValueChanged: _setStrength,
        ),
      ),
      Container(
        key: const ValueKey('persona.strength.example'),
        color: Nova.sheetCell,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
        child: Text(
          _strengthLine(persona),
          style: TextStyle(color: Nova.text, fontSize: 15, height: 1.4),
        ),
      ),
    ],
  );

  // Board 12-09: a blue ✎ on the portrait's lower trailing edge, as on the
  // assistant's home; the portrait itself opens the same sheet. 16 more than
  // the portrait leaves room for the badge's 44 pt tap area.
  Widget _portrait() {
    final error = widget.avatar.error;
    final change = widget.avatar.busy ? null : _changePortrait;
    final label = t('换形象', 'Change portrait');
    return Column(
      children: [
        SizedBox.square(
          dimension: 112,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              GestureDetector(
                onTap: change,
                // Board 12-09: while a pick is read and checked, the old
                // portrait fades and a thin ring turns around it.
                child: AnimatedOpacity(
                  opacity: _picking && widget.avatar.busy ? .55 : 1,
                  // Loading over the content: a fade only, kept under
                  // Reduce Motion.
                  duration: NovaMotion.base,
                  curve: NovaMotion.standard,
                  child: PetAvatar(
                    store: widget.avatar,
                    size: 96,
                    borderRadius: BorderRadius.circular(48),
                  ),
                ),
              ),
              if (_picking && widget.avatar.busy)
                SizedBox.square(
                  key: const ValueKey('persona.portrait.busy'),
                  dimension: 100,
                  child: CircularProgressIndicator(
                    strokeWidth: 3,
                    color: Nova.accent,
                    backgroundColor: Nova.accent.withValues(alpha: .18),
                  ),
                ),
              PositionedDirectional(
                end: 0,
                bottom: 0,
                child: NovaPressable(
                  key: const ValueKey('persona.portrait'),
                  onTap: change,
                  enabled: change != null,
                  semanticLabel: label,
                  child: SizedBox.square(
                    dimension: 44,
                    child: Center(
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: Nova.accent,
                          shape: BoxShape.circle,
                          // A ring of the page lifts it off the portrait.
                          border: Border.all(color: Nova.page, width: 3),
                          boxShadow: [
                            BoxShadow(
                              color: Nova.accent.withValues(
                                alpha: Nova.dark ? .35 : .28,
                              ),
                              blurRadius: 10,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Icon(
                          LucideIcons.pencil,
                          size: 14,
                          color: Nova.onAccent,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (error != null) NovaNotice(_avatarError(error)),
      ],
    );
  }

  Future<void> _applyPreset(PersonaPreset preset) async {
    final name = presetName(preset, widget.language);
    // NearSide stays stored as the default, so it reads NearSide or NearSide by language.
    final stored = preset.id == 'nova' ? defaultAssistantName : name;
    // A preset's portrait is the built-in one, never a copy: clearing the
    // Space's own portrait shows it, and it follows a later change of
    // assistant made in another Space.
    if (!mounted) return;
    await _apply(
      Persona(
        name: stored,
        style: widget.language == 'zh' ? preset.styleZh : preset.styleEn,
        preset: preset.id,
      ),
      done: t(named('已换成 NearSide', name), 'Switched to $name'),
      defaultPortrait: true,
    );
  }

  Widget _presets(Persona persona) => SizedBox(
    height: 52,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      children: [
        for (final preset in publicPersonaPresets)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              avatar: ClipOval(
                child: TickerMode(
                  enabled: false,
                  child: Image.asset(preset.avatar, cacheWidth: 72),
                ),
              ),
              label: Text(presetName(preset, widget.language)),
              selected: persona.preset == preset.id,
              onSelected: _applying ? null : (_) => _applyPreset(preset),
            ),
          ),
      ],
    ),
  );

  Widget _field(String key, String label, String value, VoidCallback? onTap) =>
      CupertinoListTile(
        key: ValueKey(key),
        backgroundColor: Nova.sheetCell,
        backgroundColorActivated: Nova.cellPressed,
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 14, 12),
        leading: Text(
          label,
          style: TextStyle(color: Nova.secondary, fontSize: 15),
        ),
        leadingSize: 56,
        leadingToTitle: 8,
        title: Text(
          value,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: Nova.text, fontSize: 15, height: 1.35),
        ),
        trailing: onTap == null ? null : const CupertinoListTileChevron(),
        onTap: onTap,
      );

  Widget _box({required Widget child, Color? border}) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Nova.sheetCell,
        borderRadius: BorderRadius.circular(NovaRadius.panel + 2),
        border: border == null ? null : Border.all(color: border, width: 2),
      ),
      child: child,
    ),
  );

  Widget _ideaField() {
    final drafting = _idea is _Drafting;
    final ready = _hint.text.trim().isNotEmpty && !drafting;
    return _box(
      border: _idea is _Drafted ? Nova.voice : null,
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 14),
            child: Icon(LucideIcons.sparkles, size: 18, color: Nova.voice),
          ),
          Expanded(
            child: TextField(
              key: const ValueKey('persona.idea'),
              controller: _hint,
              maxLength: personaHintMax,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _draft(),
              style: const TextStyle(fontSize: 15, height: 1.4),
              decoration: InputDecoration(
                hintText: t('用一句话描述它…', 'Describe it in one line…'),
                counterText: '',
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.fromLTRB(10, 13, 6, 13),
              ),
            ),
          ),
          if (drafting)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (ready)
            IconButton(
              key: const ValueKey('persona.idea.go'),
              tooltip: t('生成', 'Write it'),
              icon: Icon(LucideIcons.arrowUp, size: 20, color: Nova.accent),
              onPressed: _draft,
            ),
        ],
      ),
    );
  }

  Widget _buttons({
    required String primary,
    required VoidCallback? onPrimary,
    String? secondary,
    VoidCallback? onSecondary,
    String keyPrefix = 'persona.idea',
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Row(
      children: [
        Expanded(
          child: FilledButton(
            key: ValueKey('$keyPrefix.use'),
            onPressed: onPrimary,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(44),
              shape: const StadiumBorder(),
            ),
            child: Text(primary),
          ),
        ),
        if (secondary != null) ...[
          const SizedBox(width: 10),
          TextButton(
            key: ValueKey('$keyPrefix.other'),
            onPressed: onSecondary,
            style: TextButton.styleFrom(
              minimumSize: const Size(96, 44),
              backgroundColor: Nova.inset,
              foregroundColor: Nova.text,
              shape: const StadiumBorder(),
            ),
            child: Text(secondary),
          ),
        ],
      ],
    ),
  );

  Widget _preview(List<Widget> children) => _box(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    ),
  );

  List<Widget> _ideaResult() => switch (_idea) {
    _Drafted(:final hint, :final draft) => [
      _preview([
        Text(
          t('它会这样跟你说话', 'It would talk to you like this'),
          style: NovaText.caption,
        ),
        const SizedBox(height: 8),
        Text(
          t('「${draft.sample}」', '“${draft.sample}”'),
          style: TextStyle(color: Nova.text, fontSize: 16, height: 1.55),
        ),
        const SizedBox(height: 8),
        Text(
          t('性格：${draft.summary}', 'Personality: ${draft.summary}'),
          style: NovaText.caption,
        ),
        _buttons(
          primary: t('就用这个', 'Use this'),
          onPrimary: _applying ? null : () => _use(draft.style, draft.summary),
          secondary: t('换一个', 'Another'),
          onSecondary: () {
            if (_hint.text.trim().isEmpty) _hint.text = hint;
            unawaited(_draft(previous: draft.style));
          },
        ),
      ]),
    ],
    _Plain(:final hint) => [
      _preview([
        Text(
          t(
            '没有配置云端模型，写不了示范台词。可以先把这句话直接当性格用。',
            'No cloud model is set up, so there’s no sample line. You can use the line itself as the personality.',
          ),
          style: NovaText.caption,
        ),
        _buttons(
          primary: t('就用这句', 'Use this line'),
          onPrimary: _applying ? null : () => _use(hint, null),
          secondary: widget.onModelServices == null
              ? null
              : t('配置模型', 'Set up a model'),
          onSecondary: widget.onModelServices,
        ),
      ]),
    ],
    _Failed(:final message) => [NovaNotice(message)],
    _ => const [],
  };

  Widget _importRow() => _box(
    child: CupertinoListTile(
      key: const ValueKey('persona.import'),
      backgroundColor: Colors.transparent,
      backgroundColorActivated: Nova.cellPressed,
      padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 12),
      leading: Icon(LucideIcons.upload, size: 18, color: Nova.text),
      leadingSize: 18,
      leadingToTitle: 10,
      title: Text(
        t('导入人设文件', 'Import a persona file'),
        style: TextStyle(color: Nova.text, fontSize: 15),
      ),
      trailing: _reading
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : null,
      onTap: _reading || _applying ? null : _readFile,
    ),
  );

  List<Widget> _importResult() {
    if (_importError case final error?) return [NovaNotice(error)];
    final preview = _import;
    if (preview == null) return const [];
    final file = preview.file;
    return [
      _preview([
        Row(
          children: [
            if (file.avatar case final image?) ...[
              ClipOval(
                child: Image(
                  // Untrusted bytes: decoded no larger than they are shown,
                  // on both axes.
                  image: ResizeImage(
                    MemoryImage(image),
                    width: (44 * MediaQuery.devicePixelRatioOf(context)).ceil(),
                    height: (44 * MediaQuery.devicePixelRatioOf(context))
                        .ceil(),
                    policy: ResizeImagePolicy.fit,
                  ),
                  width: 44,
                  height: 44,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) =>
                      const SizedBox.square(dimension: 44),
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(child: Text(file.name, style: NovaText.heading)),
          ],
        ),
        if (preview.sample case final sample?) ...[
          const SizedBox(height: 10),
          Text(
            t('「$sample」', '“$sample”'),
            style: TextStyle(color: Nova.text, fontSize: 16, height: 1.55),
          ),
        ],
        if (file.style.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            t(
              '性格：${preview.summary ?? personaSummary(Persona(style: file.style), widget.language)}',
              'Personality: ${preview.summary ?? personaSummary(Persona(style: file.style), widget.language)}',
            ),
            style: NovaText.caption,
          ),
        ],
        _buttons(
          keyPrefix: 'persona.import',
          primary: t('就用这个', 'Use this'),
          onPrimary: _applying ? null : () => _useImport(preview),
          secondary: t('不用了', 'Not now'),
          onSecondary: () => setState(() {
            _cancelImport();
            _import = null;
          }),
        ),
      ]),
    ];
  }

  Widget _samples(void Function(BuildContext) open) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
    child: Material(
      color: Nova.sheetCell,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: Nova.separator),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('persona.samples'),
        onTap: () => open(context),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Nova.voice.withValues(alpha: Nova.dark ? .2 : .12),
                  shape: BoxShape.circle,
                ),
                child: SizedBox.square(
                  dimension: 40,
                  child: Icon(
                    LucideIcons.usersRound,
                    size: 19,
                    color: Nova.voice,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t('换个示例人物看看', 'Try a sample person'),
                      style: TextStyle(
                        color: Nova.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      t(
                        '在体验空间里，不动你的数据',
                        'In a sample Space; your data stays as is',
                      ),
                      style: TextStyle(color: Nova.secondary, fontSize: 12),
                    ),
                  ],
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 16, color: Nova.tertiary),
            ],
          ),
        ),
      ),
    ),
  );
}
