import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ui/motion.dart';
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

  // The waitlist, opened in place under the code for those who have none.
  final _email = TextEditingController();
  final _emailFocus = FocusNode();
  var _waitlistOpen = false;
  var _joining = false;
  String? _emailError;

  /// The address on the list and whether it was there before; null while
  /// the form shows.
  ({String email, bool again})? _joined;

  /// Which field the shared shake moves: the code or the email.
  var _shakeEmail = false;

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
    _email.addListener(_emailChanged);
  }

  void _emailChanged() {
    if (_emailError != null) setState(() => _emailError = null);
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
    _email.removeListener(_emailChanged);
    _email.dispose();
    _emailFocus.dispose();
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
      _shakeOnce(email: false);
    }
  }

  void _shakeOnce({required bool email}) {
    if (MediaQuery.disableAnimationsOf(context)) return;
    _shakeEmail = email;
    _shake.forward(from: 0);
  }

  Future<void> _join() async {
    if (_joining) return;
    final email = _email.text.trim();
    if (!isWaitlistEmail(email)) {
      setState(() => _emailError = _waitlistError(WaitlistResult.invalidEmail));
      _shakeOnce(email: true);
      return;
    }
    setState(() {
      _joining = true;
      _emailError = null;
    });
    final result = await widget.session.joinWaitlist(
      email,
      locale: widget.language,
    );
    if (!mounted) return;
    final joined =
        result == WaitlistResult.joined ||
        result == WaitlistResult.alreadyJoined;
    setState(() {
      _joining = false;
      if (joined) {
        _joined = (email: email, again: result == WaitlistResult.alreadyJoined);
      } else {
        _emailError = _waitlistError(result);
      }
    });
    if (joined) {
      _emailFocus.unfocus();
    } else {
      _shakeOnce(email: true);
    }
  }

  String _waitlistError(WaitlistResult result) => switch (result) {
    WaitlistResult.invalidEmail => t(
      '邮箱格式好像不对，检查一下 @ 后面',
      'That email doesn\'t look right',
    ),
    WaitlistResult.rateLimited => t(
      '试得太频繁了，过一会儿再来',
      'Too many tries. Try again later',
    ),
    _ => t('暂时连不上，稍后再试', 'Can\'t connect right now. Try again later'),
  };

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
                icon: LucideIcons.check,
                tone: Nova.ok,
                wash: Nova.ok.withValues(alpha: 0.12),
                title: t('体验码已开通', 'Experience code active'),
                detail: t(
                  '这台设备可以免费试用部分云端模型了。',
                  'This device can now try some cloud models for free.',
                ),
                action: t('完成', 'Done'),
                onPressed: () => Navigator.pop(context),
              ),
              _CodeStatus.unavailable => _message(
                icon: LucideIcons.wifiOff,
                tone: Nova.tertiary,
                wash: Nova.cell,
                title: t('暂时无法检查', 'Could not check access'),
                detail: t('请检查网络后重试。', 'Check your connection and try again.'),
                action: t('重试', 'Retry'),
                onPressed: () => setState(() {
                  _status = _check();
                }),
              ),
              _CodeStatus.needsCode => _entry(),
            };
          },
        ),
      ),
    ),
  );

  /// A settled state: icon, title and one line of detail grouped a little
  /// above centre, the one action full width at the bottom within thumb reach.
  Widget _message({
    required IconData icon,
    required Color tone,
    required Color wash,
    required String title,
    required String detail,
    required String action,
    required VoidCallback onPressed,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Spacer(flex: 2),
        Center(
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(color: wash, shape: BoxShape.circle),
            child: Icon(icon, size: 34, color: tone),
          ),
        ),
        const SizedBox(height: 20),
        Text(title, textAlign: TextAlign.center, style: NovaText.title),
        const SizedBox(height: 8),
        Text(
          detail,
          textAlign: TextAlign.center,
          style: TextStyle(color: Nova.secondary, fontSize: 15, height: 1.4),
        ),
        const Spacer(flex: 3),
        SizedBox(
          height: 48,
          child: FilledButton(onPressed: onPressed, child: Text(action)),
        ),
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
            offset: Offset(_shakeEmail ? 0 : _shakeOffset, 0),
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
        const SizedBox(height: 16),
        NovaSwitcher(
          sized: true,
          alignment: Alignment.topCenter,
          child: _waitlistOpen
              ? KeyedSubtree(
                  key: const ValueKey('waitlist.panel'),
                  child: _waitlist(),
                )
              : Center(
                  key: const ValueKey('waitlist.closed'),
                  child: TextButton(
                    key: const ValueKey('waitlist.open'),
                    onPressed: () => setState(() => _waitlistOpen = true),
                    child: Text(
                      t('还没有体验码？加入候补', 'No code yet? Join the waitlist'),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  double get _shakeOffset => math.sin(_shake.value * math.pi * 4) * 8;

  BoxDecoration get _card =>
      BoxDecoration(color: Nova.cell, borderRadius: BorderRadius.circular(16));

  /// The form, or once the address is on the list, a card saying so in its
  /// place; "Change email" opens the form again.
  Widget _waitlist() => NovaSwitcher(
    sized: true,
    alignment: Alignment.topCenter,
    child: switch (_joined) {
      final joined? => _joinedCard(joined.email, again: joined.again),
      null => _waitlistForm(),
    },
  );

  Widget _waitlistForm() {
    final error = _emailError;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: error == null
          ? BorderSide.none
          : BorderSide(color: Nova.red, width: 1.5),
    );
    return Container(
      key: const ValueKey('waitlist.form'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: _card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t('邮箱', 'Email'),
            style: TextStyle(
              color: Nova.secondary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          AnimatedBuilder(
            animation: _shake,
            builder: (context, child) => Transform.translate(
              offset: Offset(_shakeEmail ? _shakeOffset : 0, 0),
              child: child,
            ),
            child: TextField(
              key: const ValueKey('waitlist.email'),
              controller: _email,
              focusNode: _emailFocus,
              enabled: !_joining,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              textInputAction: TextInputAction.done,
              autocorrect: false,
              enableSuggestions: false,
              style: TextStyle(color: Nova.text, fontSize: 17),
              decoration: InputDecoration(
                hintText: 'name@example.com',
                hintStyle: TextStyle(color: Nova.tertiary),
                filled: true,
                fillColor: Nova.page,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                border: border,
                enabledBorder: border,
                focusedBorder: border,
                disabledBorder: border,
              ),
              onSubmitted: (_) => _join(),
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                error,
                key: const ValueKey('waitlist.error'),
                style: TextStyle(color: Nova.red, fontSize: 13),
              ),
            ),
          const SizedBox(height: 14),
          FilledButton(
            key: const ValueKey('waitlist.join'),
            // Pressed while sending does nothing; the button keeps its look
            // and width, only its label turns into a spinner.
            onPressed: _join,
            child: NovaSwitcher(
              duration: NovaMotion.quick,
              style: NovaSwitch.fade,
              child: _joining
                  ? NovaSpinner(
                      key: const ValueKey('waitlist.joining'),
                      color: Nova.onAccent,
                      semanticLabel: t('正在提交', 'Submitting'),
                    )
                  : Text(
                      t('加入候补', 'Join the waitlist'),
                      key: const ValueKey('waitlist.label'),
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            t(
              '名额开放时第一时间发邮件给你。邮箱只用于这件事。',
              'We\'ll email you as soon as a spot opens. Used for nothing else.',
            ),
            style: TextStyle(color: Nova.secondary, fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _joinedCard(String email, {required bool again}) {
    final motion = NovaMotion.of(context);
    return Container(
      key: const ValueKey('waitlist.joined'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      decoration: _card,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: motion.reduced ? Duration.zero : NovaMotion.quick,
            curve: NovaMotion.enter,
            builder: (context, value, child) => Opacity(
              opacity: value,
              child: Transform.scale(
                scale: motion.reduced ? 1 : 0.8 + 0.2 * value,
                child: child,
              ),
            ),
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(color: Nova.ok, shape: BoxShape.circle),
              child: Icon(LucideIcons.check, size: 18, color: Nova.page),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  again
                      ? t(
                          '这个邮箱已经在候补里了',
                          'This email is already on the waitlist',
                        )
                      : t('已加入候补', 'You\'re on the waitlist'),
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  t('开放时会发邮件到 $email。', 'We\'ll email $email.'),
                  style: TextStyle(color: Nova.secondary, fontSize: 15),
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    key: const ValueKey('waitlist.change'),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 44),
                    ),
                    onPressed: () {
                      setState(() => _joined = null);
                      // The email field is built by the next frame.
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _emailFocus.requestFocus();
                      });
                    },
                    child: Text(t('修改邮箱', 'Change email')),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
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
