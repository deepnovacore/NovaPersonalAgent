import 'dart:async';
import 'package:nova_mobile/browser/browser_port.dart';

/// In-memory [BrowserPort] for tests and demos: sites, scripted navigation
/// results and a frame stream the caller feeds with [emit].
class FakeBrowserPort implements BrowserPort {
  FakeBrowserPort({Iterable<String> sites = const [], this.pages = const {}})
    : _sites = {...sites};

  final Set<String> _sites;

  /// `navigate(url)` results by URL; anything else loads as an empty page.
  final Map<String, Map<String, dynamic>> pages;

  /// Every call, in order, as `name` or `name:argument`.
  final calls = <String>[];
  final _frames = StreamController<BrowserFrame>.broadcast();
  final _history = <String>[];
  bool opened = false, takeover = false;

  void emit(BrowserFrame frame) => _frames.add(frame);

  @override
  Future<void> open({required String pageScript}) async {
    calls.add('open');
    opened = true;
  }

  @override
  Future<void> close() async {
    calls.add('close');
    opened = false;
  }

  Map<String, dynamic> _load(String url) {
    final result = pages[url] ?? {'url': url, 'title': '', 'loaded': true};
    if (result['loaded'] == true) {
      _history.add(result['url'] as String? ?? url);
      final host = Uri.tryParse(url)?.host ?? '';
      if (host.isNotEmpty) _sites.add(host);
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>> navigate(String url) async {
    calls.add('navigate:$url');
    return _load(url);
  }

  @override
  Future<Map<String, dynamic>> back() async {
    calls.add('back');
    if (_history.length < 2) {
      return {
        'url': _history.lastOrNull ?? '',
        'title': '',
        'loaded': false,
        'error': 'no_history',
      };
    }
    _history.removeLast();
    final url = _history.removeLast();
    return _load(url);
  }

  @override
  Future<Map<String, dynamic>> state() async => {
    'url': _history.lastOrNull ?? '',
    'title': pages[_history.lastOrNull]?['title'] ?? '',
    'loading': false,
    'can_go_back': _history.length > 1,
  };

  @override
  Future<Object?> page(String function, [List<Object?> args = const []]) async {
    calls.add('page:$function');
    return null;
  }

  @override
  Future<void> tap(double x, double y) async => calls.add('tap:$x,$y');

  @override
  Future<void> insertText(String text) async => calls.add('insertText');

  @override
  Future<void> key(String name) async => calls.add('key:$name');

  @override
  Future<void> scroll(double x, double y, double dx, double dy) async =>
      calls.add('scroll:$dx,$dy');

  @override
  Future<void> cancelInput() async => calls.add('cancelInput');

  @override
  Stream<BrowserFrame> get frames => _frames.stream;

  @override
  Future<void> setTakeover(bool active) async {
    calls.add('setTakeover:$active');
    takeover = active;
  }

  @override
  Future<List<String>> sites() async => [..._sites]..sort();

  @override
  Future<void> clearSite(String? host) async {
    calls.add('clearSite:${host ?? '*'}');
    host == null ? _sites.clear() : _sites.remove(host);
  }

  Future<void> dispose() => _frames.close();
}
