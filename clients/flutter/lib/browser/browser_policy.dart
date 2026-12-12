import 'dart:io';

import '../agent_core/web_fetch.dart';
import 'snapshot_item.dart';

enum BrowserVerdict { allow, confirm, handToUser, refuse }

/// What the policy says about one action. [code] is a stable reason and
/// [label] the thing to show the user (a host, a URL or a control's name);
/// both are empty for [BrowserVerdict.allow]. [label] may be page text.
class BrowserDecision {
  const BrowserDecision(this.verdict, [this.code = '', this.label = '']);
  static const allowed = BrowserDecision(BrowserVerdict.allow);

  final BrowserVerdict verdict;
  final String code, label;

  bool get isAllowed => verdict == BrowserVerdict.allow;
  @override
  String toString() => 'BrowserDecision(${verdict.name}, $code)';
}

/// What one agent turn has seen so far; decides which sites need no question.
class BrowserTaskContext {
  BrowserTaskContext({
    Set<String>? visitedHosts,
    Set<String>? userUrls,
    Set<String>? seenHrefs,
  }) : visitedHosts = visitedHosts ?? {},
       userUrls = userUrls ?? {},
       seenHrefs = seenHrefs ?? {};

  static const maxSeenHrefs = 5000;
  static final _url = RegExp(
    r'''https?://[^\s<>"'`，。；、）】」》]+''',
    caseSensitive: false,
  );
  static final _domain = RegExp(
    r'(?<![a-z0-9@./-])((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24})(?![a-z0-9-])',
    caseSensitive: false,
  );

  /// Registrable hosts loaded this turn.
  final Set<String> visitedHosts;

  /// URLs found in the user's messages; a bare domain is kept as `https://domain/`.
  final Set<String> userUrls;

  /// Hrefs from snapshots this turn.
  final Set<String> seenHrefs;

  /// Records a URL the browser loaded (after redirects).
  void noteVisited(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    if (host.isNotEmpty) visitedHosts.add(BrowserPolicy.registrableHost(host));
  }

  /// Records the link targets of a snapshot. Bounded: later links of a turn
  /// that saw [maxSeenHrefs] are simply asked about.
  void noteItems(Iterable<SnapshotItem> items) {
    for (final item in items) {
      final href = item.href;
      if (href == null || seenHrefs.length >= maxSeenHrefs) continue;
      seenHrefs.add(BrowserPolicy.normalize(href));
    }
  }

  /// Records URLs and bare domains in something the user wrote.
  void noteUserText(String text) {
    for (final match in _url.allMatches(text)) {
      userUrls.add(BrowserPolicy.normalize(_trim(match[0]!)));
    }
    for (final match in _domain.allMatches(text.replaceAll(_url, ' '))) {
      userUrls.add('https://${match[1]!.toLowerCase()}/');
    }
  }

  // Sentence punctuation after a URL is not part of it.
  static String _trim(String url) =>
      url.replaceFirst(RegExp(r'[.,;:!?)\]}]+$'), '');

  // A link on a page vouches for that exact address only ([_knowsUrl]), never
  // for its whole site: page content must not widen where the agent may go.
  bool _knowsHost(String registrable) =>
      visitedHosts.contains(registrable) ||
      userUrls.any((url) => _hostOf(url) == registrable);

  bool _knowsUrl(String url) =>
      userUrls.contains(url) || seenHrefs.contains(url);

  static String _hostOf(String url) {
    final host = Uri.tryParse(url)?.host ?? '';
    return host.isEmpty ? '' : BrowserPolicy.registrableHost(host);
  }
}

/// Heuristics that decide which browser actions run, need a yes, go to the
/// user or are refused (docs/browser-tools.md, section 3). They reduce
/// accidental and injected actions; they are not a security boundary.
class BrowserPolicy {
  /// [ownPages] is true where the host can open the agent's own pages (workspace files and
  /// servers on this device); elsewhere those addresses are refused like the rest of the
  /// local network.
  const BrowserPolicy({this.ownPages = true});

  final bool ownPages;

  // Common public suffixes of two labels; everything else counts as one.
  static const _suffixes = {
    'co.uk',
    'org.uk',
    'ac.uk',
    'gov.uk',
    'me.uk',
    'com.cn',
    'net.cn',
    'org.cn', //
    'gov.cn', 'edu.cn', 'com.au', 'net.au', 'org.au', 'co.jp', 'ne.jp', 'or.jp',
    'com.hk',
    'com.tw',
    'com.sg',
    'com.my',
    'com.br',
    'com.mx',
    'com.tr',
    'com.ar',
    'co.kr',
    'co.in',
    'co.nz',
    'co.za',
    'co.id',
    'co.th',
    'github.io',
    'gitlab.io',
    'pages.dev', 'vercel.app', 'netlify.app', 'web.app', 'herokuapp.com',
  };

  static const _paymentWords = ['pay', 'pay now', '付款', '支付', '立即支付'];

  // `reorder` is listed on its own: Latin words match whole words only, so
  // `order` covers "Order now" but not "Reorder", "Orders" or "Border".
  static const _irreversibleWords = [
    'submit', 'send', 'post', 'publish', 'delete', 'remove', 'buy', 'order', //
    'reorder',
    'checkout',
    'confirm',
    'book',
    'subscribe',
    'transfer',
    'sign up',
    '提交', '发送', '发布', '发表', '删除', '移除', '购买', '下单', '结算', '确认',
    '预订', '订阅', '转账', '注册',
  ];

  static const _blockPhrases = [
    'unusual traffic',
    'access denied',
    'are you a robot',
    'verify you are human', //
    '访问异常', '访问被拒绝', '请完成验证', '安全验证',
  ];

  static const _challengeHosts = [
    'recaptcha.net',
    'hcaptcha.com',
    'challenges.cloudflare.com',
    'geetest.com', //
    'arkoselabs.com', 'funcaptcha.com',
  ];

  /// `sample` is the first 600 chars of a page; less means that is all of it.
  static const _shortPage = 600;

  static final _payment = _matcher(_paymentWords);
  static final _irreversible = _matcher(_irreversibleWords);

  // Latin words match as whole words (a space also matches `-`, `_` or
  // nothing: "sign-up", "signup"); CJK words match anywhere.
  static RegExp _matcher(List<String> words) => RegExp(
    words
        .map((word) {
          final latin = RegExp(r'^[a-z ]+$').hasMatch(word);
          final body = RegExp.escape(word).replaceAll(' ', r'[\s_-]*');
          return latin ? '(?<![a-z0-9])$body(?![a-z0-9])' : body;
        })
        .join('|'),
    caseSensitive: false,
  );

  /// The site a host belongs to: `www.` stripped and reduced to one label
  /// under its public suffix. Conservative: an unknown suffix counts as one
  /// label, which can only merge hosts under a suffix this list lacks.
  static String registrableHost(String host) {
    var name = host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
    while (name.endsWith('.')) {
      name = name.substring(0, name.length - 1);
    }
    if (InternetAddress.tryParse(name) != null) return name;
    if (name.startsWith('www.')) name = name.substring(4);
    final labels = name.split('.');
    if (labels.length <= 2) return name;
    final two = labels.sublist(labels.length - 2).join('.');
    final keep = _suffixes.contains(two) ? 3 : 2;
    return labels.sublist(labels.length - keep).join('.');
  }

  /// One spelling per URL, so the URL the model passes compares equal to the
  /// href or user text it came from.
  static String normalize(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasAuthority) return url.trim();
    return (uri.path.isEmpty ? uri.replace(path: '/') : uri).toString();
  }

  /// NearSide's own pages: a file in the agent workspace (`nova-file:///workspace/…`)
  /// or a server on this device. The agent built them, so it opens them
  /// without asking; the rest of the local network stays closed.
  static bool own(Uri uri) {
    if (uri.scheme == 'nova-file') {
      return uri.host.isEmpty &&
          uri.userInfo.isEmpty &&
          !uri.hasQuery &&
          (uri.path == '/workspace' || uri.path.startsWith('/workspace/')) &&
          !uri.pathSegments.any((p) => p == '..' || p == '.');
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    if (uri.userInfo.isNotEmpty) return false;
    final host = uri.host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
    if (host == 'localhost') return true;
    final literal = InternetAddress.tryParse(host);
    // Dotted decimal only: other numeric spellings stay refused below.
    return literal != null &&
        literal.isLoopback &&
        (literal.type == InternetAddressType.IPv6 ||
            RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(host));
  }

  bool _unsafe(Uri uri) {
    if (ownPages && own(uri)) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return true;
    var host = uri.host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    if (host.isEmpty || uri.userInfo.isNotEmpty) return true;
    if (host == 'localhost' ||
        host.endsWith('.localhost') ||
        host.endsWith('.local')) {
      return true;
    }
    final literal = InternetAddress.tryParse(host);
    if (literal != null) return !SafeWebFetch.isPublicAddress(literal);
    // A numeric last label is an address in a spelling the parser above does
    // not read (`2130706433`, `0x7f.1`, `127.1`) but a browser does.
    return RegExp(r'^(0x[0-9a-f]*|\d+)$').hasMatch(host.split('.').last);
  }

  static String _decoded(String text) {
    try {
      return Uri.decodeQueryComponent(text);
    } on Object {
      return text;
    }
  }

  // Lengths are counted after decoding, so a non-Latin search term is not
  // penalised for its percent-encoding.
  static bool _longQuery(Uri uri) {
    if (_decoded(uri.query).length + _decoded(uri.fragment).length > 200) {
      return true;
    }
    return uri.query.split('&').any((pair) {
      final at = pair.indexOf('=');
      return _decoded(at < 0 ? pair : pair.substring(at + 1)).length > 120;
    });
  }

  static String _clip(String text, [int max = 80]) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length > max ? '${flat.substring(0, max)}…' : flat;
  }

  BrowserDecision navigation(Uri target, BrowserTaskContext context) {
    if (_unsafe(target)) {
      return BrowserDecision(
        BrowserVerdict.refuse,
        'unsafe_url',
        _clip(target.host),
      );
    }
    if (ownPages && own(target)) return BrowserDecision.allowed;
    // The exact address the user gave or a page linked to needs no asking.
    if (context._knowsUrl(normalize(target.toString()))) {
      return BrowserDecision.allowed;
    }
    final site = registrableHost(target.host);
    if (!context._knowsHost(site)) {
      return BrowserDecision(BrowserVerdict.confirm, 'new_site', site);
    }
    if (_longQuery(target)) {
      return BrowserDecision(
        BrowserVerdict.confirm,
        'long_query',
        _clip('${target.host}${target.path}'),
      );
    }
    return BrowserDecision.allowed;
  }

  static bool _editable(SnapshotItem item) => item.editable;

  // Roles whose activation can commit something; toggles, fields and frames
  // are judged by what is submitted later.
  static bool _commits(SnapshotItem item) => const {
    'button',
    'link',
    'menuitem',
    'option',
    'other',
  }.contains(item.role);

  /// Whether [form] only searches or filters: it shows a search box and no
  /// other text field.
  static bool _searchForm(
    int? form,
    List<SnapshotItem> items, [
    SnapshotItem? self,
  ]) {
    final fields = [
      if (form != null)
        ...items.where((it) => it.form == form && _editable(it)),
      if (form == null && self != null && _editable(self)) self,
    ];
    return fields.isNotEmpty && fields.every((it) => it.role == 'searchbox');
  }

  static final _searchName = RegExp(
    r'\b(search|find|filter)\b|搜索|查找|查询|筛选|检索',
    caseSensitive: false,
  );

  BrowserDecision tap(SnapshotItem item, List<SnapshotItem> items) {
    final name = _clip(item.name);
    if ((item.role == 'button' || item.submit) &&
        _payment.hasMatch(item.name)) {
      return BrowserDecision(BrowserVerdict.handToUser, 'payment', name);
    }
    if (item.submit) {
      // A control that says what it does is believed over the form around it.
      if (_irreversible.hasMatch(item.name)) {
        return BrowserDecision(BrowserVerdict.confirm, 'submit', name);
      }
      return _searchForm(item.form, items)
          ? BrowserDecision.allowed
          : BrowserDecision(BrowserVerdict.confirm, 'submit', name);
    }
    // A link or menu entry named like a payment leads to one; the button
    // that pays is handed over when it is reached.
    if (_commits(item) &&
        (_irreversible.hasMatch(item.name) || _payment.hasMatch(item.name))) {
      return BrowserDecision(BrowserVerdict.confirm, 'submit', name);
    }
    return BrowserDecision.allowed;
  }

  BrowserDecision type(
    SnapshotItem item,
    List<SnapshotItem> items, {
    required bool pressEnter,
  }) {
    if (item.sensitive) {
      return BrowserDecision(
        BrowserVerdict.handToUser,
        'sensitive_field',
        _clip(item.name),
      );
    }
    if (!pressEnter) return BrowserDecision.allowed;
    if (!item.inForm) {
      // Outside a form Enter does whatever the page decides (a chat box sends
      // on it), so only a search box gets it without asking.
      return item.role == 'searchbox' || _searchName.hasMatch(item.name)
          ? BrowserDecision.allowed
          : BrowserDecision(BrowserVerdict.confirm, 'submit', _clip(item.name));
    }
    // Enter submits the form: judge its submit control. When that control is
    // not in the snapshot (off screen, or the form has none) the form's
    // fields decide.
    if (item.form != null) {
      for (final other in items) {
        if (other.submit && other.form == item.form) return tap(other, items);
      }
    }
    return _searchForm(item.form, items, item)
        ? BrowserDecision.allowed
        : BrowserDecision(BrowserVerdict.confirm, 'submit', _clip(item.name));
  }

  // An entry is a host, `host/path` or a full URL.
  static bool _challenge(String frame) {
    var text = frame.trim().toLowerCase();
    final scheme = text.indexOf('://');
    if (scheme >= 0) text = text.substring(scheme + 3);
    final slash = text.indexOf('/');
    final host = (slash < 0 ? text : text.substring(0, slash)).split(':').first;
    final path = slash < 0 ? '' : text.substring(slash);
    bool under(String site) => host == site || host.endsWith('.$site');
    return _challengeHosts.any(under) ||
        (path.startsWith('/recaptcha') &&
            (under('google.com') || under('gstatic.com')));
  }

  /// `captcha`, `access_blocked` or null. [frameHosts] and [sample] come from
  /// the page script's `barrier()`.
  String? barrier({
    int? httpStatus,
    required List<String> frameHosts,
    required String sample,
  }) {
    if (frameHosts.any(_challenge)) return 'captcha';
    final text = sample.toLowerCase();
    if (text.trim().length >= _shortPage) return null;
    if (httpStatus == 403 || httpStatus == 429 || httpStatus == 503) {
      return 'access_blocked';
    }
    return _blockPhrases.any(text.contains) ? 'access_blocked' : null;
  }

  /// Delay before loading another page of a host that already served
  /// [pagesOnHost] pages this turn: none before the first, 2 s before the
  /// second, rising evenly to 6 s once ten were loaded.
  Duration pacing({required int pagesOnHost}) {
    if (pagesOnHost <= 0) return Duration.zero;
    final steps = pagesOnHost > 10 ? 9 : pagesOnHost - 1;
    return Duration(milliseconds: 2000 + (4000 * steps / 9).round());
  }
}
