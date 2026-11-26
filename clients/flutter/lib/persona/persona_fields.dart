import 'package:flutter/material.dart';

import '../ui/theme.dart';
import 'persona.dart';

/// Name and speaking style of the standalone persona. Saving applies both at
/// once; the persona it replaced stays one tap away until the next edit.
class PersonaFields extends StatefulWidget {
  const PersonaFields({super.key, required this.store, this.language = 'zh'});

  final PersonaStore store;
  final String language;

  @override
  State<PersonaFields> createState() => _PersonaFieldsState();
}

class _PersonaFieldsState extends State<PersonaFields> {
  late final _name = TextEditingController(text: widget.store.persona.name);
  late final _style = TextEditingController(text: widget.store.persona.style);
  ({Persona persona, int version})? _undo;
  bool _busy = false;
  bool _failed = false;

  String _t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _name.addListener(_edited);
    _style.addListener(_edited);
  }

  @override
  void dispose() {
    _name.dispose();
    _style.dispose();
    super.dispose();
  }

  void _edited() => setState(() => _failed = false);

  bool get _changed {
    final current = widget.store.persona;
    return _name.text.trim() != current.name ||
        _style.text.trim() != current.style;
  }

  bool get _valid =>
      personaNameValid(_name.text) && !_style.text.contains('<!--');

  /// An undo carries the version its save produced, so it never overwrites
  /// a change made since.
  Future<void> _apply(Persona target, {int? expectedVersion}) async {
    final undoing = expectedVersion != null;
    setState(() => _busy = true);
    try {
      final previous = await widget.store.apply(
        name: target.name,
        style: target.style,
        preset: target.preset,
        expectedVersion: expectedVersion ?? widget.store.persona.version,
      );
      if (!mounted) return;
      _name.text = target.name;
      _style.text = target.style;
      setState(
        () => _undo = undoing
            ? null
            : (persona: previous, version: widget.store.persona.version),
      );
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _save() => _apply(
    Persona(
      name: _name.text.trim(),
      style: _style.text.trim(),
      preset: widget.store.persona.preset,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final undo = _undo;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('persona.name'),
          controller: _name,
          maxLength: personaNameMax,
          decoration: InputDecoration(
            labelText: _t('名字', 'Name'),
            counterText: '',
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('persona.style'),
          controller: _style,
          minLines: 2,
          maxLines: 6,
          maxLength: personaStyleMax,
          decoration: InputDecoration(
            labelText: _t('说话风格', 'Speaking style'),
            hintText: _t(
              '比如：毒舌但心软的猫；像老派绅士一样讲究',
              'For example: a sharp-tongued cat with a soft heart; particular like an old-school gentleman',
            ),
            helperText: _t(
              '只影响语气。时间、金额和结果照常直说。',
              'Only the tone changes. Times, amounts and results stay plain.',
            ),
            helperMaxLines: 2,
          ),
        ),
        if (_failed)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _t('没保存成功，请再试一次。', 'Could not save. Please try again.'),
              style: TextStyle(fontSize: 13, color: Nova.red),
            ),
          ),
        const SizedBox(height: 8),
        FilledButton(
          key: const ValueKey('persona.save'),
          onPressed: !_busy && _changed && _valid ? _save : null,
          child: Text(_t('保存', 'Save')),
        ),
        if (undo != null && !_changed)
          TextButton(
            key: const ValueKey('persona.undo'),
            onPressed: _busy
                ? null
                : () => _apply(undo.persona, expectedVersion: undo.version),
            child: Text(_t('已保存 · 撤销', 'Saved · Undo')),
          ),
      ],
    );
  }
}
