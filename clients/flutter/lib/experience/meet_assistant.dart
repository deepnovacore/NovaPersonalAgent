import '../ui/motion.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../persona/persona.dart';
import '../space/native_scope.dart';
import '../space/space_storage.dart';
import '../ui/pet_avatar.dart';
import '../ui/theme.dart';

/// Each public assistant's colour on the meeting page: the halo behind it,
/// the ring around its avatar and the two stops of the disc it stands in.
({Color halo, Color ring, Color discIn, Color discOut}) _look(String id) =>
    switch (id) {
      'sprig' => (
        halo: const Color(0xffc6ecc9),
        ring: const Color(0xff2e9a4d),
        discIn: const Color(0xffeef5e2),
        discOut: const Color(0xffd3e6c0),
      ),
      'mallow' => (
        halo: const Color(0xffffd6e2),
        ring: const Color(0xffd6577d),
        discIn: const Color(0xffefebf8),
        discOut: const Color(0xffdad2ee),
      ),
      'pip' => (
        halo: const Color(0xffffe7a8),
        ring: const Color(0xffc98a06),
        discIn: const Color(0xfffcf1dc),
        discOut: const Color(0xfff3dcb2),
      ),
      _ => (
        halo: const Color(0xffbcd0ff),
        ring: Nova.accent,
        discIn: const Color(0xffe6ebfa),
        discOut: const Color(0xffcbd5f3),
      ),
    };

/// The matted call loop (transparent surround) drawn inside the disc.
String _cutoutClip(String id) => 'assets/personas/cutout/$id-listening.webp';

/// The short line each assistant introduces itself with.
String _line(String id, String language) {
  final zh = language == 'zh';
  return switch (id) {
    'sprig' => zh ? '不急，一件一件来' : 'No rush, one thing at a time',
    'mallow' => zh ? '今天过得怎么样？' : 'How was your day?',
    'pip' => zh ? '啾！有事直接说' : 'Pip! Just tell me',
    _ => zh ? '我在，随时叫我' : 'I’m here whenever you need me',
  };
}

/// Writes [preset] and [name] as the assistant after [space] was added, and
/// gives [space] (which keeps its own portrait) that preset's picture. The
/// assistant's name and style are shared by every Space on this phone, so
/// [persona] false, or an unchanged choice, leaves them as they are.
/// Never throws: the Space exists either way, and the assistant can still be
/// changed in 「定制你的伙伴」.
Future<void> applyPresetToNewSpace(
  PersonaPreset preset,
  String name,
  String language, {
  SpaceRecord? space,
  bool persona = true,
}) async {
  try {
    await SpaceNativeScope.settled();
  } catch (_) {}
  try {
    final store = PersonaStore.shared;
    await store.load();
    final current = store.persona;
    // The untouched Nova name stays the built-in one, which follows the
    // App language.
    final stored = preset.id == 'nova' && name == presetName(preset, language)
        ? defaultAssistantName
        : name;
    if (persona && (current.preset != preset.id || current.name != stored)) {
      await store.apply(
        name: stored,
        style: language == 'zh' ? preset.styleZh : preset.styleEn,
        preset: preset.id,
      );
    }
    final avatar = PetAvatarStore(space: space);
    try {
      await avatar.load();
      // A new Space has no portrait of its own, unless the person's own one
      // was just moved into it from before Spaces kept their own; that one
      // stays.
      if (avatar.hasCustom) return;
      if (preset.id != 'nova') {
        final data = await rootBundle.load(preset.avatar);
        await avatar.installImage(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
      }
    } finally {
      avatar.dispose();
    }
  } catch (_) {}
}

/// The page that opens the App, and that every new Space on this phone
/// starts from: the chosen assistant large in the middle, its name (which
/// can be edited in place), the four assistants to pick from, and one
/// button. Scanning to join another device's Space is a line under it.
class MeetAssistant extends StatefulWidget {
  const MeetAssistant({
    super.key,
    required this.language,
    required this.onStart,
    required this.onScanToJoin,
    this.firstRun = true,
    this.footnote,
    this.initialPreset,
    this.initialName,
    this.sharedNote,
  });
  final String language;

  /// Makes the Space with the chosen assistant and name.
  final Future<void> Function(PersonaPreset preset, String name) onStart;
  final VoidCallback onScanToJoin;

  /// First run greets ("你好，我是…"); a later Space just names it.
  final bool firstRun;

  /// A short note above the button, such as what a new Space leaves out.
  final String? footnote;

  /// The assistant shown first; on a later Space, the one already in use.
  final String? initialPreset, initialName;

  /// Shown instead of [footnote] once the choice differs from the initial
  /// one, such as that the assistant is shared by every Space.
  final String? sharedNote;

  /// Off in tests, where an animation that never settles would keep
  /// pumpAndSettle waiting.
  @visibleForTesting
  static bool float = true;

  @override
  State<MeetAssistant> createState() => _MeetAssistantState();
}

class _MeetAssistantState extends State<MeetAssistant>
    with SingleTickerProviderStateMixin {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  late var selected = publicPersonaPresets.firstWhere(
    (p) => p.id == widget.initialPreset,
    orElse: () => publicPersonaPresets.first,
  );
  final name = TextEditingController();
  final focus = FocusNode();
  late final bob = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );
  bool editing = false, busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    name.text =
        widget.initialPreset == selected.id && widget.initialName != null
        ? widget.initialName!
        : presetName(selected, widget.language);
    focus.addListener(() {
      if (!focus.hasFocus && editing) _endEdit();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!MeetAssistant.float ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      bob.stop();
    } else if (!bob.isAnimating) {
      unawaited(bob.repeat(reverse: true));
    }
  }

  @override
  void dispose() {
    bob.dispose();
    name.dispose();
    focus.dispose();
    super.dispose();
  }

  String get _name {
    final value = name.text.trim();
    return value.isEmpty ? presetName(selected, widget.language) : value;
  }

  void _pick(PersonaPreset preset) {
    if (busy || preset.id == selected.id) return;
    unawaited(HapticFeedback.selectionClick());
    setState(() {
      selected = preset;
      editing = false;
      name.text = presetName(preset, widget.language);
    });
  }

  /// A name the persona store would refuse, such as one with an emoji
  /// joiner, is caught here instead of failing after the Space exists.
  bool get _nameOk => personaNameValid(_name);

  void _endEdit() {
    if (!_nameOk) {
      setState(
        () => error = t('这个名字用不了，换一个试试', 'That name won’t work; try another'),
      );
      return;
    }
    setState(() {
      editing = false;
      error = null;
      name.text = _name;
    });
  }

  bool get _changed =>
      selected.id != widget.initialPreset ||
      (widget.initialName != null && _name != widget.initialName);

  Future<void> _start() async {
    if (busy) return;
    if (editing) _endEdit();
    if (!_nameOk) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.onStart(selected, _name);
    } catch (_) {
      if (mounted) {
        setState(
          () => error = t(
            '没能创建空间，再试一次。',
            'Could not create the Space. Try again.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _hero(({Color halo, Color ring, Color discIn, Color discOut}) look) {
    final clip = _cutoutClip(selected.id);
    final fallback = selected.callClips?.listening ?? selected.avatar;
    Color tone(Color c) => Nova.dark ? Color.lerp(c, Nova.page, .45)! : c;
    return SizedBox(
      width: 196,
      height: 206,
      child: AnimatedBuilder(
        animation: bob,
        builder: (context, child) {
          final lift = Curves.easeInOut.transform(bob.value);
          return Stack(
            alignment: Alignment.topCenter,
            children: [
              // The shadow shrinks as the assistant rises.
              Positioned(
                bottom: 0,
                child: Transform.scale(
                  scaleX: 1 - .14 * lift,
                  child: Container(
                    width: 120,
                    height: 14,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(99),
                      color: Colors.black.withValues(
                        alpha: (Nova.dark ? .32 : .09) * (1 - .3 * lift),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: Nova.dark ? .2 : .06,
                          ),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Transform.translate(offset: Offset(0, -7 * lift), child: child),
            ],
          );
        },
        child: AnimatedSwitcher(
          duration: NovaMotion.base,
          switchInCurve: NovaMotion.enter,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: ScaleTransition(
              scale: Tween(
                begin: NovaMotion.of(context).settleScale,
                end: 1.0,
              ).animate(animation),
              child: child,
            ),
          ),
          child: Container(
            key: ValueKey('meet.hero.${selected.id}'),
            width: 184,
            height: 184,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                center: const Alignment(0, -.25),
                radius: .85,
                colors: [tone(look.discIn), tone(look.discOut)],
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: Nova.dark ? .3 : .08),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            // The figure stands on the disc's lower edge, a little smaller
            // than the disc so its head has room.
            alignment: Alignment.bottomCenter,
            child: Image.asset(
              clip,
              width: 166,
              height: 166,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => Image.asset(
                fallback,
                width: 184,
                height: 184,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _title() {
    final style = NovaText.title.copyWith(fontSize: 24, height: 1.2);
    if (editing) {
      return SizedBox(
        width: 220,
        child: TextField(
          key: const ValueKey('meet.name.field'),
          controller: name,
          focusNode: focus,
          autofocus: true,
          textAlign: TextAlign.center,
          maxLength: 12,
          style: style,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _endEdit(),
          decoration: InputDecoration(
            counterText: '',
            isDense: true,
            hintText: presetName(selected, widget.language),
          ),
        ),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(width: 34),
        Flexible(
          child: Text(
            widget.firstRun ? t('你好，我是$_name', 'Hi, I’m $_name') : _name,
            key: const ValueKey('meet.name'),
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 6),
        Semantics(
          button: true,
          label: t('编辑名字', 'Edit name'),
          excludeSemantics: true,
          onTap: busy ? null : () => setState(() => editing = true),
          child: Material(
            color: Nova.cell,
            shape: const CircleBorder(),
            child: InkWell(
              key: const ValueKey('meet.edit'),
              customBorder: const CircleBorder(),
              onTap: busy ? null : () => setState(() => editing = true),
              child: SizedBox.square(
                dimension: 28,
                child: Icon(
                  LucideIcons.pencil,
                  size: 14,
                  color: Nova.secondary,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _avatar(PersonaPreset preset) {
    final on = preset.id == selected.id;
    final ring = _look(preset.id).ring;
    return Semantics(
      button: true,
      selected: on,
      label: presetName(preset, widget.language),
      excludeSemantics: true,
      onTap: () => _pick(preset),
      child: GestureDetector(
        key: ValueKey('getstarted.preset.${preset.id}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _pick(preset),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Column(
            children: [
              AnimatedContainer(
                duration: NovaMotion.quick,
                curve: NovaMotion.enter,
                transform: Matrix4.translationValues(
                  0,
                  on && !NovaMotion.of(context).reduced ? -3 : 0,
                  0,
                ),
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: on ? ring : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: ClipOval(
                  child: ColoredBox(
                    color: Nova.cell,
                    child: Image.asset(
                      preset.avatar,
                      width: 48,
                      height: 48,
                      cacheWidth: 144,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) =>
                          const SizedBox.square(dimension: 48),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                presetName(preset, widget.language),
                style: TextStyle(
                  fontSize: 12,
                  color: on ? Nova.text : Nova.tertiary,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final look = _look(selected.id);
    final content = Column(
      children: [
        SizedBox(height: widget.firstRun ? 28 : 8),
        if (widget.firstRun)
          Text(
            t('先认识一下', 'Let’s meet'),
            style: TextStyle(
              fontSize: 13,
              color: Nova.secondary,
              letterSpacing: .3,
            ),
          ),
        const SizedBox(height: 10),
        _hero(look),
        const SizedBox(height: 14),
        _title(),
        const SizedBox(height: 6),
        AnimatedSwitcher(
          duration: NovaMotion.quick,
          child: Text(
            _line(selected.id, widget.language),
            key: ValueKey('meet.line.${selected.id}'),
            style: NovaText.caption.copyWith(fontSize: 13),
          ),
        ),
        const SizedBox(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final p in publicPersonaPresets) Flexible(child: _avatar(p)),
          ],
        ),
        const Spacer(),
        const SizedBox(height: 24),
        if ((widget.sharedNote != null && _changed
                ? widget.sharedNote
                : widget.footnote)
            case final note?)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(note, style: NovaText.caption),
          ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: FilledButton(
            key: const ValueKey('getstarted.choose'),
            style: FilledButton.styleFrom(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              textStyle: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            onPressed: busy ? null : _start,
            child: Text(busy ? t('正在准备…', 'Getting ready…') : t('开始', 'Start')),
          ),
        ),
        const SizedBox(height: 6),
        // Wraps under large text instead of overflowing.
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              widget.firstRun
                  ? t('另一台设备上已经有诺诺？', 'Already have Nova on another device?')
                  : t('也可以', 'Or'),
              style: NovaText.caption,
            ),
            TextButton(
              key: const ValueKey('getstarted.join'),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(44, 44),
              ),
              onPressed: busy ? null : widget.onScanToJoin,
              child: Text(t('扫码加入', 'Scan to join')),
            ),
          ],
        ),
      ],
    );
    return Stack(
      children: [
        // The halo takes the chosen assistant's colour.
        Positioned(
          top: -120,
          left: 0,
          right: 0,
          height: 520,
          child: IgnorePointer(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 500),
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  radius: .62,
                  colors: [
                    look.halo.withValues(alpha: Nova.dark ? .22 : .7),
                    look.halo.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
        ),
        LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight - 16),
              child: IntrinsicHeight(child: content),
            ),
          ),
        ),
      ],
    );
  }
}
