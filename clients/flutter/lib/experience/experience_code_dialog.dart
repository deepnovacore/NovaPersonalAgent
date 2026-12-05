import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ui/theme.dart';
import 'experience_session.dart';

enum _CodeStatus { needsCode, active, unavailable }

/// The characters a short code is drawn from: no 0/O, 1/I/L.
const _shortAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
const _shortLength = 6;

/// What is sent for [raw]: spaces and hyphens dropped, and a short code
/// upper-cased. Anything else (an older, longer code) is sent as typed, since
/// those are case-sensitive.
String experienceCodeInput(String raw) {
  final compact = raw.replaceAll(RegExp(r'[\s\-–—]'), '');
  final upper = compact.toUpperCase();
  return _isShort(upper) ? upper : compact;
}

bool _isShort(String code) =>
    code.length <= _shortLength &&
    code.split('').every((c) => _shortAlphabet.contains(c));

/// Opens the experience code page; true once a code was redeemed.
Future<bool> showExperienceCodeDialog(
  BuildContext context, {
  required ExperienceSession session,
  required String language,
}) async =>
    await Navigator.of(context, rootNavigator: true).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            _ExperienceCodePage(session: session, language: language),
      ),
    ) ??
    false;

class _ExperienceCodePage extends StatefulWidget {
  const _ExperienceCodePage({required this.session, required this.language});
  final ExperienceSession session;
  final String language;

  @override
  State<_ExperienceCodePage> createState() => _ExperienceCodePageState();
}

class _ExperienceCodePageState extends State<_ExperienceCodePage>
    with SingleTickerProviderStateMixin {
  final _code = TextEditingController();
  final _focus = FocusNode();
  late final AnimationController _shake;
  late Future<_CodeStatus> _status = _check();
  var _saving = false;
  String? _error;

  /// The last failure was the network or the service, not the code: the same
  /// code can simply be sent again.
  var _retryable = false;
  var _last = '';

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _shake = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
    );
    _code.addListener(_changed);
    _focus.addListener(_focused);
  }

  void _focused() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _code.removeListener(_changed);
    _focus.removeListener(_focused);
    _code.dispose();
    _focus.dispose();
    _shake.dispose();
    super.dispose();
  }

  Future<_CodeStatus> _check() async {
    try {
      return await widget.session.resumeInvite() == null
          ? _CodeStatus.needsCode
          : _CodeStatus.active;
    } catch (_) {
      return _CodeStatus.unavailable;
    }
  }

  String get _input => experienceCodeInput(_code.text);
  bool get _short => _isShort(_input);

  void _changed() {
    final input = _input;
    if (input == _last) return;
    _last = input;
    setState(() {
      _error = null;
      _retryable = false;
    });
    // A short code is complete at its sixth character: no button to press.
    if (_short && input.length == _shortLength) _redeem();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text == null || text.isEmpty || !mounted) return;
    _code.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    // An older, longer code has no length that says it is complete.
    if (!_short) _redeem();
  }

  Future<void> _redeem() async {
    if (_saving) return;
    final input = _input;
    if (input.isEmpty) {
      setState(() => _error = t('请输入体验码。', 'Enter an experience code.'));
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.session.redeem(input);
      if (mounted) Navigator.pop(context, true);
    } catch (failure) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _retryable = switch (failure) {
          ExperienceFailure(
            code: 'invite_expired' ||
                'invalid_invite' ||
                'invalid_request' ||
                'enrollment_inactive',
          ) =>
            false,
          _ => true,
        };
        _error = switch (failure) {
          ExperienceFailure(code: 'invite_expired') => t(
            '这个体验码已经过期。',
            'This code has expired.',
          ),
          ExperienceFailure(code: 'invalid_invite' || 'invalid_request') => t(
            '请核对体验码。',
            'Check the experience code.',
          ),
          ExperienceFailure(code: 'enrollment_inactive') => t(
            '这个体验码已失效，请换一个。',
            'This code is no longer active. Try another one.',
          ),
          ExperienceFailure(code: 'rate_limited') => t(
            '操作太频繁，请稍后再试。',
            'Too many attempts. Try again shortly.',
          ),
          _ => t('暂时无法兑换，请稍后重试。', 'Could not redeem. Try again shortly.'),
        };
      });
      if (!MediaQuery.disableAnimationsOf(context)) {
        _shake.forward(from: 0);
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: Scaffold(
      backgroundColor: Nova.page,
      appBar: AppBar(
        backgroundColor: Nova.page,
        leading: IconButton(
          tooltip: t('关闭', 'Close'),
          icon: const Icon(LucideIcons.x),
          onPressed: _saving ? null : () => Navigator.pop(context),
        ),
        title: Text(t('体验码', 'Experience code')),
      ),
      body: SafeArea(
        child: FutureBuilder<_CodeStatus>(
          future: _status,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            return switch (snapshot.data!) {
              _CodeStatus.active => _message(
                t('已开通，这台设备都能用。', 'Active on this device.'),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(t('完成', 'Done')),
                ),
              ),
              _CodeStatus.unavailable => _message(
                t(
                  '暂时无法检查体验资格，请检查网络后重试。',
                  'Could not check access. Check your connection and try again.',
                ),
                FilledButton(
                  onPressed: () => setState(() {
                    _status = _check();
                  }),
                  child: Text(t('重试', 'Retry')),
                ),
              ),
              _CodeStatus.needsCode => _entry(),
            };
          },
        ),
      ),
    ),
  );

  Widget _message(String text, Widget action) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 48, 24, 24),
    child: Column(
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(color: Nova.text, fontSize: 17),
        ),
        const SizedBox(height: 24),
        action,
      ],
    ),
  );

  Widget _entry() {
    final short = _short;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
      children: [
        Center(
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(color: Nova.wash, shape: BoxShape.circle),
            child: Icon(LucideIcons.gift, size: 32, color: Nova.accent),
          ),
        ),
        const SizedBox(height: 20),
        Text(
          t(
            '填入体验码，可免费试用部分云端模型。',
            'Enter a code to try some cloud models for free.',
          ),
          textAlign: TextAlign.center,
          style: TextStyle(color: Nova.secondary, fontSize: 15),
        ),
        const SizedBox(height: 28),
        AnimatedBuilder(
          animation: _shake,
          builder: (context, child) => Transform.translate(
            offset: Offset(math.sin(_shake.value * math.pi * 4) * 8, 0),
            child: child,
          ),
          child: _field(short),
        ),
        const SizedBox(height: 20),
        if (_saving)
          const Center(child: CircularProgressIndicator())
        else
          Center(
            // A complete short code that failed for want of a connection is
            // sent again as it is: retyping it is not the way to retry.
            child: short && _retryable && _input.length == _shortLength
                ? FilledButton(
                    key: const ValueKey('experienceCode.retry'),
                    onPressed: _redeem,
                    child: Text(t('重试', 'Retry')),
                  )
                : short
                ? FilledButton.tonalIcon(
                    onPressed: _paste,
                    icon: const Icon(LucideIcons.clipboard, size: 16),
                    label: Text(t('粘贴', 'Paste')),
                  )
                : FilledButton(
                    onPressed: _saving ? null : _redeem,
                    child: Text(t('兑换', 'Redeem code')),
                  ),
          ),
        if (_error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              error,
              textAlign: TextAlign.center,
              style: TextStyle(color: Nova.red, fontSize: 15),
            ),
          ),
      ],
    );
  }

  /// One text field throughout, so focus and the keyboard never drop: a short
  /// code shows as six boxes drawn over it, anything longer as the field.
  Widget _field(bool short) {
    final failed = _error != null;
    final field = Semantics(
      label: t('体验码', 'Experience code'),
      textField: true,
      child: TextField(
        controller: _code,
        focusNode: _focus,
        autofocus: true,
        enabled: !_saving,
        autocorrect: false,
        enableSuggestions: false,
        maxLength: 128,
        textCapitalization: TextCapitalization.characters,
        keyboardType: TextInputType.visiblePassword,
        showCursor: !short,
        textAlign: short ? TextAlign.center : TextAlign.start,
        style: TextStyle(
          color: short ? Colors.transparent : Nova.text,
          fontSize: 17,
        ),
        decoration: InputDecoration(
          counterText: '',
          filled: !short,
          fillColor: Nova.cell,
          // Every state: the theme's focus underline would run behind the
          // boxes.
          border: _fieldBorder(short),
          enabledBorder: _fieldBorder(short),
          focusedBorder: _fieldBorder(short),
          disabledBorder: _fieldBorder(short),
        ),
        onSubmitted: (_) => _redeem(),
      ),
    );
    if (!short) return field;
    final chars = _input.split('');
    // Six boxes fit a 320-point phone: they narrow before they overflow.
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 8.0;
        final width = math.min(
          46.0,
          (box.maxWidth - gap * (_shortLength - 1)) / _shortLength,
        );
        return _boxes(field, chars, width, gap, failed);
      },
    );
  }

  Widget _boxes(
    Widget field,
    List<String> chars,
    double width,
    double gap,
    bool failed,
  ) => SizedBox(
    height: 58,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(child: field),
        IgnorePointer(
          child: ExcludeSemantics(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < _shortLength; i++) ...[
                  if (i > 0) SizedBox(width: gap),
                  _box(
                    i < chars.length ? chars[i] : '',
                    width: width,
                    current: i == chars.length && _focus.hasFocus,
                    failed: failed,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    ),
  );

  InputBorder _fieldBorder(bool short) => short
      ? InputBorder.none
      : OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        );

  Widget _box(
    String char, {
    required double width,
    required bool current,
    required bool failed,
  }) => Container(
    width: width,
    height: 58,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: current ? Nova.page : Nova.cell,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(
        color: failed
            ? Nova.red
            : current
            ? Nova.accent
            : Colors.transparent,
        width: 2,
      ),
    ),
    child: Text(
      char,
      style: TextStyle(
        color: Nova.text,
        fontSize: 26,
        fontWeight: FontWeight.w600,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    ),
  );
}
