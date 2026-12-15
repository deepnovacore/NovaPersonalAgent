import '../../context/source_store.dart';
import 'api.dart';
import 'auth.dart';

class FeishuChatDiscovery {
  FeishuChatDiscovery(
    this.chats,
    this.identity,
    this.generation, [
    this.authorizationEpoch,
  ]);
  final List<Map<String, dynamic>> chats;
  final String? identity;
  final int generation;
  final int? authorizationEpoch;
}

class FeishuIngest {
  FeishuIngest(this.auth, this.sources, {DateTime Function()? now, this.window})
    : now = now ?? DateTime.now;
  final FeishuAuth auth;
  final SourceStore sources;
  final DateTime Function() now;

  /// Where the Space's window starts at a given instant.
  final DateTime Function(DateTime now)? window;

  /// Board feishu-scope-1213: where a newly taken chat starts reading, the
  /// Space's window (`feishu.sync`); 14 days unless told otherwise.
  DateTime historyFrom() =>
      window?.call(now()) ?? now().subtract(const Duration(days: 14));
  bool _busy = false;
  void _check(int generation, String? identity, int authorizationEpoch) {
    if (!auth.authorized ||
        auth.generation != generation ||
        auth.authorizationEpoch != authorizationEpoch ||
        auth.identityKey != identity ||
        sources.identity != identity ||
        sources.generation != generation) {
      throw const FeishuFailure('authorization_changed');
    }
  }

  Future<Map<String, dynamic>> chats({String? pageToken}) async {
    final generation = auth.generation,
        identity = auth.identityKey,
        authorizationEpoch = auth.authorizationEpoch;
    final token = await auth.accessToken();
    _check(generation, identity, authorizationEpoch);
    final page = await auth.api.get(
      auth.brand,
      '/open-apis/im/v1/chats',
      token,
      query: {
        'page_size': '50',
        'types': 'p2p,group',
        'user_id_type': 'open_id',
        'page_token': ?pageToken,
      },
    );
    _check(generation, identity, authorizationEpoch);
    return page;
  }

  /// Discover every accessible page, preserving removals and explicit pauses.
  /// No message bodies are read until discovery completes successfully.
  Future<FeishuChatDiscovery> discoverAll({bool Function()? stopped}) async {
    final generation = auth.generation,
        identity = auth.identityKey,
        authorizationEpoch = auth.authorizationEpoch;
    final result = <String, Map<String, dynamic>>{};
    final seen = <String>{};
    String? cursor;
    do {
      if (stopped?.call() == true) {
        throw const FeishuFailure('collection_stopped');
      }
      _check(generation, identity, authorizationEpoch);
      final response = await chats(pageToken: cursor);
      _check(generation, identity, authorizationEpoch);
      if (response['items'] is! List || response['has_more'] is! bool) {
        throw const FeishuFailure('invalid_page');
      }
      for (final item in response['items'] as List) {
        if (item is! Map ||
            item['chat_id'] is! String ||
            (item['chat_id'] as String).isEmpty) {
          throw const FeishuFailure('invalid_page');
        }
        result[item['chat_id']] = Map<String, dynamic>.from(item);
      }
      cursor = response['has_more'] == true
          ? response['page_token'] as String?
          : null;
      if (response['has_more'] == true &&
          (cursor == null || cursor.isEmpty || !seen.add(cursor))) {
        throw const FeishuFailure('invalid_page');
      }
    } while (cursor != null);
    return FeishuChatDiscovery(
      result.values.toList(),
      identity,
      generation,
      authorizationEpoch,
    );
  }

  Future<void> selectAccessible(FeishuChatDiscovery discovery) async {
    final generation = discovery.generation, identity = discovery.identity;
    final authorizationEpoch =
        discovery.authorizationEpoch ?? auth.authorizationEpoch;
    _check(generation, identity, authorizationEpoch);
    if (!sources.allAccessible) {
      throw const FeishuFailure('collection_stopped');
    }
    // Chats already chosen whole, or removed, need nothing: re-confirming
    // each of them rewrote the whole store once per chat on every read.
    final fresh = [
      for (final chat in discovery.chats)
        if (!sources.isSelectedAll(chat['chat_id'] as String))
          chat['chat_id'] as String,
    ];
    if (fresh.isEmpty) return;
    await sources.selectMany(
      fresh,
      historyFrom(),
      expectedIdentity: identity,
      expectedGeneration: generation,
      authorize: () => _check(generation, identity, authorizationEpoch),
    );
    _check(generation, identity, authorizationEpoch);
  }

  Future<bool> page(String id, {bool head = false}) async {
    if (_busy) throw const FeishuFailure('collection_busy');
    _busy = true;
    try {
      final generation = auth.generation,
          identity = auth.identityKey,
          authorizationEpoch = auth.authorizationEpoch;
      _check(generation, identity, authorizationEpoch);
      await sources.prepareWindow(
        id,
        now().toUtc(),
        head: head,
        authorize: () => _check(generation, identity, authorizationEpoch),
      );
      _check(generation, identity, authorizationEpoch);
      final fence = sources.fence(id, head: head);
      final selected = sources.checkpoint(id);
      final checkpoint = fence['metadata'] == true
          ? selected['metadata'] as Map
          : head
          ? selected['head'] as Map
          : selected;
      final end = DateTime.parse(checkpoint['window_end']);
      final from = DateTime.parse(checkpoint['from']);
      final token = await auth.accessToken();
      _check(generation, identity, authorizationEpoch);
      final request = sources.nextRequest();
      final page = await auth.api.get(
        auth.brand,
        '/open-apis/im/v1/messages',
        token,
        query: {
          'container_id_type': 'chat',
          'container_id': id,
          'page_size': '50',
          'sort_type': checkpoint['order'] == 'desc'
              ? 'ByCreateTimeDesc'
              : 'ByCreateTimeAsc',
          'start_time': '${from.millisecondsSinceEpoch ~/ 1000}',
          'end_time': '${end.millisecondsSinceEpoch ~/ 1000}',
          if (checkpoint['page_token'] != null)
            'page_token': checkpoint['page_token'],
        },
      );
      _check(generation, identity, authorizationEpoch);
      if (page['items'] is! List ||
          page['has_more'] is! bool ||
          (page['has_more'] == true &&
              (page['page_token'] is! String ||
                  (page['page_token'] as String).isEmpty))) {
        throw const FeishuFailure('invalid_page');
      }
      await sources.ingestPage(
        fence,
        page['items'] as List,
        nextPage: page['has_more'] == true
            ? page['page_token'] as String
            : null,
        windowEnd: end,
        request: request,
        authorize: () => _check(generation, identity, authorizationEpoch),
      );
      _check(generation, identity, authorizationEpoch);
      // Finish the requested head/history cursor after the one-time repair.
      return fence['metadata'] == true || page['has_more'] as bool;
    } finally {
      _busy = false;
    }
  }

  /// One page of [id]'s messages in [since]..[before] for an on-demand read
  /// (12-12), stored without moving the collection's cursors, only while the
  /// chat's [scope] revision still holds. Returns the
  /// next page token, or null after the last page.
  Future<String?> windowPage(
    String id,
    DateTime since,
    DateTime before, {
    required int scope,
    String? pageToken,
  }) async {
    final generation = auth.generation,
        identity = auth.identityKey,
        authorizationEpoch = auth.authorizationEpoch;
    _check(generation, identity, authorizationEpoch);
    final token = await auth.accessToken();
    _check(generation, identity, authorizationEpoch);
    final request = sources.nextRequest();
    final page = await auth.api.get(
      auth.brand,
      '/open-apis/im/v1/messages',
      token,
      query: {
        'container_id_type': 'chat',
        'container_id': id,
        'page_size': '50',
        'sort_type': 'ByCreateTimeAsc',
        'start_time': '${since.millisecondsSinceEpoch ~/ 1000}',
        // Whole seconds: round the end up so the window's last instant is in.
        'end_time': '${(before.millisecondsSinceEpoch + 999) ~/ 1000}',
        'page_token': ?pageToken,
      },
    );
    _check(generation, identity, authorizationEpoch);
    final next = page['has_more'] == true ? page['page_token'] : null;
    if (page['items'] is! List ||
        page['has_more'] is! bool ||
        (page['has_more'] == true &&
            (next is! String || next.isEmpty || next == pageToken))) {
      throw const FeishuFailure('invalid_page');
    }
    await sources.ingestWindow(
      id,
      page['items'] as List,
      expectedIdentity: identity,
      expectedGeneration: generation,
      expectedScopeRevision: scope,
      request: request,
      authorize: () => _check(generation, identity, authorizationEpoch),
    );
    return next as String?;
  }
}
