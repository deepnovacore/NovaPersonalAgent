import 'dart:async';
import 'dart:io';

import '../context/local_publication.dart';
import '../ledger/ledger.dart';
import '../space/space_storage.dart';
import '../context/secure_persistence.dart';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/preferences.dart';
import '../agent/life_tool_bridge.dart';
import 'local_life.dart';
import '../sync/background_owner.dart';
import '../sync/removed_notice.dart';
import '../sync/space_sync.dart';
import 'local_news.dart';
import 'news_ranker.dart';
import 'personal_store.dart';

/// One app-owned writer, independent of the selected page or computer session.
class LifeHost extends ChangeNotifier with WidgetsBindingObserver {
  LifeHost({
    LocalLife? repository,
    LocalNews? newsRepository,
    this.backgroundReader = false,
    BindingStore? syncPrefs,
  }) : _syncPrefs = syncPrefs ?? const KeychainBindingStore(),
       _provided = repository,
       _providedNews = newsRepository;
  final bool backgroundReader;

  /// Where the chosen hub and an unsaved recovery code wait (board
  /// official-hub-1205): the keychain, this device only.
  final BindingStore _syncPrefs;
  final LocalLife? _provided;
  final LocalNews? _providedNews;
  LocalNews? news;

  /// Model scoring for [news], kept here because the news repository is
  /// created later than the model settings may arrive.
  NewsRanker? get newsRanker => _newsRanker;
  set newsRanker(NewsRanker? value) {
    _newsRanker = value;
    news?.ranker = value;
  }

  NewsRanker? _newsRanker;
  final _spaceScope = SpaceStorage.active;
  late final publication = LocalPublicationContext(
    SecureContextPersistence('nova.local.publication.v1'),
    spaceId: _spaceScope?.id,
    permitsPublication: () =>
        _provided != null ||
        (SpaceStorage.allowsLocalRuntime && SpaceStorage.active == _spaceScope),
  );
  bool publicationReady = false;
  LocalLife? repo;

  /// The Space's one ledger (09-ledger-spec.md §7), shared by life, memory
  /// and diary. Null when a repository is injected.
  Ledger? ledger;
  Future<Ledger?>? _ledgerCreating;

  /// The Space's hub link (11, 12); null while it is local only.
  SpaceSync? sync;

  /// Set after another device removed this one (board
  /// space-removed-1205); cleared once dismissed or joined again.
  RemovedNotice? removedNotice;
  Directory? _directory;
  bool Function(BackgroundWork)? _gate;

  /// Life failed to open on an unavailable ledger: reopen once it opens.
  bool _awaitingLedger = false;
  static const ledgerFile = 'ledger-v1.json';
  PersonalStore? store;
  LifeToolBridge? _bridge;
  Future<void>? _opening;
  bool _disposed = false;
  String? error;
  bool get hasConflict => false;
  Listenable get changes => this;

  void _checkActive() {
    if (_disposed) throw StateError('life_host_disposed');
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// A failed open is not cached: the next call tries again.
  Future<void> open() {
    _checkActive();
    final opening = _opening ??= _open();
    opening.catchError((Object _) {
      if (identical(_opening, opening)) _opening = null;
    });
    return opening;
  }

  /// The ledger of the Space stored in [directory], with its legacy files
  /// (§8). [space] null is the unscoped fixture directory.
  static Ledger spaceLedger(
    Directory directory,
    String? space, {
    bool readOnly = false,
  }) => Ledger(
    FileLifePersistence(File('${directory.path}/$ledgerFile')),
    space: space ?? 'local',
    legacy: LedgerLegacy.files(directory),
    readOnly: readOnly,
  );

  /// Opens the Space ledger, created once per host, migrating the legacy
  /// files on the first writable open (§8). Never throws for bad data: check
  /// [Ledger.available]. Null only when a repository is injected; throws
  /// once disposed. A ledger unavailable for a reason other than damaged
  /// data (a competing writer, an unknown identity, a failed read) is opened
  /// again by the next call; its views follow it.
  Future<Ledger?> openLedger() async {
    _checkActive();
    final creating = _ledgerCreating ??= _createLedger();
    final Ledger? ledger;
    try {
      ledger = await creating;
    } catch (_) {
      if (identical(_ledgerCreating, creating)) _ledgerCreating = null;
      rethrow;
    }
    if (ledger == null) return null;
    await ledger.open();
    _checkActive();
    final link = sync;
    if (link != null && link.removed && !backgroundReader) {
      // Removed while away (or a leave cut short): leave before anything
      // syncs or joins again.
      await _leaveRemoved(link);
      return ledger;
    }
    if (link != null &&
        ledger.available &&
        !backgroundReader &&
        !identical(link, _erasing)) {
      // A binding saved by the join flow before this Space's ledger was
      // open: the join finishes here (11 §10.1).
      if (ledger.syncLedger == null) {
        if (!await _startSaved(link, ledger)) return ledger;
        _checkActive();
      } else {
        await _restoreJoinPlan(link, ledger);
      }
      link.attach(ledger);
    }
    return ledger;
  }

  Future<Ledger?> _createLedger() async {
    if (_provided != null) return null;
    final directory = await SpaceStorage.directory(space: _spaceScope);
    // Null means "injected repository" to callers, which then fall back to
    // the private per-file stores; a disposed host must not look like that.
    _checkActive();
    _directory = directory;
    if (!backgroundReader) removedNotice = RemovedNotice.load(directory);
    // S7: in a synced Space only the owner does background work; the
    // headless engine goes by the last decision the app wrote.
    BackgroundGate.allows = _gate = backgroundReader
        ? (work) => SpaceSync.cachedOwns(directory, work) ?? true
        : (work) => sync?.owns(work) ?? true;
    BackgroundGate.shared = backgroundReader
        ? () => SpaceSync.cachedShared(directory)
        : () => sync?.shared ?? SpaceSync.cachedShared(directory);
    // space-source-sync §2.2: the headless engine collects no Feishu.
    if (!backgroundReader) {
      BackgroundGate.feishuElsewhere = () => sync?.feishuElsewhere ?? false;
    }
    if (!backgroundReader && _spaceScope != null) {
      try {
        sync = await SpaceSync.load(
          _spaceScope.id,
          store: const KeychainBindingStore(),
          directory: directory,
        );
        sync?.addListener(_syncChanged);
      } catch (_) {
        // Keys unreadable now (locked device): a synced file stays closed
        // until the next open, never treated as damage.
      }
      _checkActive();
    }
    return ledger =
        spaceLedger(
            directory,
            _spaceScope?.id,
            // The headless engine reads beside the app's writer (§7).
            readOnly: backgroundReader,
          )
          ..syncSetup = sync
          ..addListener(_ledgerChanged);
  }

  /// Once the ledger becomes available (a retried open, an explicit reset)
  /// life opens again in this session; memory and diary views on the same
  /// ledger follow it.
  void _ledgerChanged() {
    if (!_awaitingLedger || _disposed || ledger?.available != true) return;
    _awaitingLedger = false;
    repo?.dispose();
    repo = null;
    error = null;
    _opening = null;
    unawaited(open().catchError((Object _) {}));
  }

  Future<void> _open() async {
    // This open, not a notification during it, retries life.
    _awaitingLedger = false;
    try {
      final LocalLife local;
      if (_provided case final provided?) {
        local = provided;
      } else {
        final ledger = await openLedger();
        if (ledger == null) return;
        local = LocalLife.onLedger(ledger);
      }
      if (_disposed) {
        local.dispose();
        return;
      }
      repo = local;
      if (!local.ready) {
        try {
          await local.open();
        } catch (_) {
          // Reopened once the ledger opens: after a reset, or a retried open.
          _awaitingLedger = ledger?.available == false;
          rethrow;
        }
      }
      _checkActive();
      // Injected Life repositories may omit News (e.g. background/test hosts).
      if (!backgroundReader && (_provided == null || _providedNews != null)) {
        var newsLanguage = WidgetsBinding.instance.platformDispatcher.locale
            .toLanguageTag();
        if (_providedNews == null) {
          try {
            newsLanguage = Preferences(
              await SharedPreferences.getInstance(),
            ).language(newsLanguage);
          } catch (_) {
            /* Use system language when preferences are unavailable. */
          }
        }
        news =
            _providedNews ??
            LocalNews(
              FileLifePersistence(
                File(
                  '${(await SpaceStorage.directory(space: _spaceScope)).path}/local-news-v1.json',
                ),
              ),
              language: newsLanguage,
            );
        news!.ranker ??= _newsRanker;
        await news!.open();
        _checkActive();
      }
      store = PersonalStore(send: (_) => false, local: local, news: news);
      await publication.open();
      publicationReady = true;
      publication.addListener(_notify);
      local.addListener(_changed);
      if (Platform.isIOS && !backgroundReader) {
        _bridge = LifeToolBridge(local)..attach();
      }
      WidgetsBinding.instance.addObserver(this);
      unawaited(
        news?.setForeground(
          WidgetsBinding.instance.lifecycleState == null ||
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed,
        ),
      );
      error = null;
      _notify();
    } catch (_) {
      // Leave nothing half-open behind for the retry.
      store?.dispose();
      store = null;
      if (_provided == null) {
        repo?.removeListener(_changed);
        repo?.dispose();
        repo = null;
      }
      if (_providedNews == null) {
        news?.dispose();
        news = null;
      }
      error = '本机事项暂不可用，请重试。';
      _notify();
      rethrow;
    }
  }

  void _changed() {
    _notify();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    unawaited(news?.setForeground(state == AppLifecycleState.resumed));
    sync?.foreground(state == AppLifecycleState.resumed);
  }

  /// Where the join flow keeps this Space's binding (S2 board A ③).
  String get syncSpaceId => _spaceScope?.id ?? 'local';
  Future<Directory> syncDirectory() =>
      SpaceStorage.directory(space: _spaceScope);

  /// The hub picked under Devices › Advanced before sync is on; null keeps
  /// the build's encrypted server ([configuredHub]).
  String? hubChoice;

  /// The recovery code of a Space this device created, kept until the user
  /// saved it (board official-hub-1205 A④).
  String? pendingRecovery;
  bool syncPrefsRead = false;

  String get _hubKey => 'nova.sync.hub.$syncSpaceId';
  String get _recoveryKey => 'nova.sync.recovery.$syncSpaceId';

  /// The hub a new Space goes to; empty when this build has none and the
  /// user picked none.
  String get chosenHub => hubChoice ?? configuredHub;

  Future<void>? _prefsReading;

  /// Reads them once; later calls wait for the same read.
  Future<void> readSyncPrefs() => _prefsReading ??= _readSyncPrefs();

  Future<void> _readSyncPrefs() async {
    try {
      hubChoice = await _syncPrefs.read(_hubKey);
      pendingRecovery = await _syncPrefs.read(_recoveryKey);
    } catch (_) {
      // Keychain locked for a moment: the defaults stand until next time.
    }
    syncPrefsRead = true;
    _notify();
  }

  /// The Sync server page's last address check, which may still be running
  /// after the page closed; never fails.
  Future<void> hubSaving = Future.value();

  Future<void> chooseHub(String? url) async {
    hubChoice = url;
    await _syncPrefs.write(_hubKey, url);
    _notify();
  }

  /// The user saved the recovery code: this device keeps no copy.
  Future<void> recoverySaved() async {
    pendingRecovery = null;
    await _syncPrefs.write(_recoveryKey, null);
    _notify();
  }

  /// Turns sync on for this Space on [hubUrl] (S2 board A): this device's
  /// data becomes the new Space's genesis. The recovery code waits in the
  /// keychain until the user saved it.
  Future<String> createSyncedSpace(String hubUrl) async {
    final ledger = await openLedger();
    if (ledger == null || !ledger.available) {
      throw StateError('ledger_unavailable');
    }
    final directory = await syncDirectory();
    final (link, code) = await SpaceSync.create(
      localSpace: syncSpaceId,
      hubUrl: hubUrl,
      store: const KeychainBindingStore(),
      directory: directory,
    );
    pendingRecovery = code;
    await _syncPrefs.write(_recoveryKey, code);
    await ledger.startSync(setup: link);
    _adopt(link, ledger);
    return code;
  }

  /// Finishes a join or a recovery (S2 board A): the ledger starts from the
  /// Space read by the join flow and this device's own data goes into it as
  /// the user decided ([saveJoinPlan] in [syncDirectory], 11 §10.1). Throws
  /// `LedgerFailure('join_unresolved')` when no decision was saved.
  Future<void> joinSyncedSpace(SpaceSync link) async {
    final ledger = await openLedger();
    if (ledger == null || !ledger.available) {
      throw StateError('ledger_unavailable');
    }
    // The decision the join page saved beside the binding (11 §10.1), for
    // every join: none means the user never decided, settings included.
    final decided =
        loadJoinPlan(link.directory) ??
        (throw const LedgerFailure('join_unresolved'));
    await ledger.startSync(
      setup: link,
      join: JoinStart(
        plan: decided.plan,
        peeked: decided.peeked,
        planId: decided.id,
      ),
    );
    await clearJoinPlan(link.directory);
    _adopt(link, ledger);
  }

  /// A binding the join flow saved that was never adopted (the ledger was
  /// not ready then): adopts it the way opening does. False when there is
  /// none, so a new Space is not made over a join already done.
  Future<bool> adoptSavedBinding() async {
    final scope = _spaceScope;
    if (sync != null || scope == null) return false;
    final link = await SpaceSync.load(
      scope.id,
      store: const KeychainBindingStore(),
      directory: await syncDirectory(),
    );
    if (link == null) return false;
    final ledger = await openLedger();
    if (ledger == null || !ledger.available) {
      throw StateError('ledger_unavailable');
    }
    if (ledger.syncLedger == null) {
      if (!await _startSaved(link, ledger)) return false;
    } else {
      await _restoreJoinPlan(link, ledger);
    }
    _adopt(link, ledger);
    return true;
  }

  /// Starts sync on a binding saved before [ledger] took it. The creator
  /// stopped between saving the binding and adopting its data as the
  /// genesis: it adopts now, nothing else could have. A joining device joins
  /// only as the user decided (the join plan, 11 §10.1, saved for every join,
  /// empty when nothing differed); a join never decided is dropped like a
  /// cancel, even with an empty ledger: its settings were never compared,
  /// and joining would put the Space's over this device's. This Space stays
  /// local and a later join starts clean. False when dropped.
  Future<bool> _startSaved(SpaceSync link, Ledger ledger) async {
    final creating =
        link.chain.length == 1 && link.chain.creator == link.device;
    if (creating) {
      await ledger.startSync(setup: link);
      return true;
    }
    final decided = loadJoinPlan(link.directory);
    if (decided == null) {
      await SpaceSync.unbind(
        link.localSpace,
        const KeychainBindingStore(),
        directory: link.directory,
      );
      link.removeListener(_syncChanged);
      if (identical(sync, link)) sync = null;
      if (identical(ledger.syncSetup, link)) ledger.syncSetup = null;
      link.dispose();
      _notify();
      return false;
    }
    await ledger.startSync(
      setup: link,
      join: JoinStart(
        plan: decided.plan,
        peeked: decided.peeked,
        planId: decided.id,
      ),
    );
    await clearJoinPlan(link.directory);
    return true;
  }

  /// A joined ledger with the decided plan still saved beside the binding
  /// (11 §10.1): a plan the ledger has pending or marked taken
  /// (`join_plan_done`) is only deleted, never applied again; one it never saw
  /// (an older build saved the file-local values one by one and stopped in
  /// between) goes in as the user decided.
  Future<void> _restoreJoinPlan(SpaceSync link, Ledger ledger) async {
    final decided = loadJoinPlan(link.directory);
    if (decided == null) return;
    await ledger.restoreJoinPlan(decided.plan, decided.id);
    await clearJoinPlan(link.directory);
  }

  void _adopt(SpaceSync link, Ledger ledger) {
    sync?.removeListener(_syncChanged);
    sync = link
      ..attach(ledger)
      ..addListener(_syncChanged);
    final directory = _directory;
    if (removedNotice != null && directory != null) {
      removedNotice = null;
      unawaited(RemovedNotice.clear(directory).catchError((Object _) {}));
    }
    _notify();
  }

  void _syncChanged() {
    final link = sync;
    if (link != null && link.removed && !_disposed) {
      unawaited(_leaveRemoved(link).catchError((Object _) {}));
    }
  }

  Future<void>? _leaving;

  /// Board official-hub-1205: deletes this Space's data from the server and
  /// turns sync off here; the content stays on this device. Only when this
  /// device is the Space's last member. Sync stops (and a round in flight
  /// ends) before the one erase, so nothing uploads after it; the binding
  /// goes only once the server said yes. A failed erase leaves sync as it
  /// was, so the page can offer it again.
  Future<void> eraseSyncedSpace() async {
    final link = sync;
    if (link == null) return;
    // The ledger must be able to go local again before anything is deleted.
    final ledger = await openLedger();
    if (ledger == null || !ledger.available) {
      throw StateError('ledger_unavailable');
    }
    // openLedger() from anywhere else (the agent, the diary) must not
    // re-attach this link while it is being erased.
    _erasing = link;
    try {
      link.detach();
      await link.settle();
      try {
        await link.eraseHub();
      } catch (_) {
        if (identical(sync, link) && !link.removed && !_disposed) {
          link.attach(ledger);
        }
        rethrow;
      }
      final directory = link.directory;
      await ledger.leaveSync();
      await SpaceSync.unbind(link.localSpace, link.store, directory: directory);
      link.removeListener(_syncChanged);
      if (identical(sync, link)) sync = null;
      link.dispose();
      pendingRecovery = null;
      await _syncPrefs.write(_recoveryKey, null).catchError((_) {});
      _notify();
    } finally {
      if (identical(_erasing, link)) _erasing = null;
    }
  }

  /// The link [eraseSyncedSpace] is deleting; never re-attached meanwhile.
  SpaceSync? _erasing;

  /// This device was removed: its content stays and becomes local again,
  /// the binding goes, and the user is told once. A leave that fails (the
  /// ledger unavailable now) is tried again on the next open, since the
  /// binding is dropped only after the ledger left.
  Future<void> _leaveRemoved(SpaceSync link) => _leaving ??= () async {
    try {
      final directory = link.directory;
      var notice = removedNotice;
      if (notice == null) {
        final by = link.chain.removedBy[link.device];
        notice = RemovedNotice(
          space: _spaceScope?.name ?? '',
          by: by == null ? null : link.deviceNames[by],
        );
        await notice.save(directory);
        removedNotice = notice;
      }
      link.detach();
      final ledger = this.ledger;
      if (ledger == null) return;
      await ledger.open();
      if (!ledger.available) return;
      await ledger.leaveSync();
      await SpaceSync.unbind(link.localSpace, link.store, directory: directory);
      link.removeListener(_syncChanged);
      if (identical(sync, link)) sync = null;
      link.dispose();
      // A code for a Space this device left recovers nothing it wants.
      pendingRecovery = null;
      await _syncPrefs.write(_recoveryKey, null).catchError((_) {});
      _notify();
    } finally {
      _leaving = null;
    }
  }();

  /// The home line was shown, or Settings › Devices was opened.
  void markRemovedSeen({bool home = false, bool devices = false}) {
    final notice = removedNotice, directory = _directory;
    if (notice == null) return;
    if ((!home || notice.seenHome) && (!devices || notice.seenDevices)) return;
    notice
      ..seenHome = notice.seenHome || home
      ..seenDevices = notice.seenDevices || devices;
    if (directory != null) {
      unawaited(notice.save(directory).catchError((Object _) {}));
    }
    _notify();
  }

  void dismissRemovedNotice() {
    final directory = _directory;
    if (removedNotice == null) return;
    removedNotice = null;
    if (directory != null) {
      unawaited(RemovedNotice.clear(directory).catchError((Object _) {}));
    }
    _notify();
  }

  LocalLife get _ready {
    _checkActive();
    final local = repo;
    if (local == null || !local.ready) {
      throw StateError('local_store_not_ready');
    }
    return local;
  }

  dynamic _readonly(dynamic value) {
    if (value is Map) {
      return Map<String, dynamic>.unmodifiable(
        value.map((key, item) => MapEntry(key as String, _readonly(item))),
      );
    }
    if (value is List) return List<dynamic>.unmodifiable(value.map(_readonly));
    return value;
  }

  Map<String, dynamic> snapshot() =>
      _readonly(_ready.life) as Map<String, dynamic>;

  Future<Map<String, dynamic>> mutate(
    Map<String, dynamic> input, {
    required String operationId,
  }) async {
    if (backgroundReader) throw StateError('foreground_required');
    publication.requireCurrent();
    return _ready.mutate(input, operationId: operationId);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _bridge?.detach();
    repo?.removeListener(_changed);
    store?.dispose();
    news?.dispose();
    publication.removeListener(_notify);
    publication.dispose();
    repo?.dispose();
    sync?.removeListener(_syncChanged);
    sync?.dispose();
    if (identical(BackgroundGate.allows, _gate)) BackgroundGate.reset();
    // After the views on it.
    ledger?.removeListener(_ledgerChanged);
    ledger?.dispose();
    super.dispose();
  }
}
