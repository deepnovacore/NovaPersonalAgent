import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'local_model_catalog.dart';
import 'mirror_probe.dart';
export 'mirror_probe_policy.dart' show orderSources;

const localModelMarker = '.nova-installed.json';
const _partial = '.partial';

/// A part file is named for the bytes it holds, so a catalog swap to other weights never appends
/// to it (or to its `.source` / `.resume` sidecars).
String localModelPartName(LocalModelFile file) =>
    '${file.name}.${file.sha256.substring(0, 12)}.part';
const _progressInterval = Duration(milliseconds: 200);
const _diskMarginBytes = 512 * 1024 * 1024;

class LocalModelException implements Exception {
  const LocalModelException(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => 'LocalModelException($code): $message';
}

/// Moves bytes, hashes and unpacks natively; the manager owns layout, verification and state.
abstract interface class LocalModelTransport {
  /// Completes when [partPath] holds the whole file. Resumes a previous attempt for the same
  /// [partPath] when it can; a different [url] may restart from zero. Throws LocalModelException
  /// ('cancelled' after [cancel], otherwise 'download_failed').
  ///
  /// With [allowExpensive] false the download never uses an expensive network (cellular, a
  /// personal hotspot): the system holds it until Wi-Fi and pauses it whenever only an expensive
  /// network is left.
  Future<void> fetch({
    required String key,
    required Uri url,
    required String partPath,
    required int expectedBytes,
    required void Function(int receivedBytes) onBytes,
    bool allowExpensive = true,
  });
  Future<void> cancel(String key);

  /// Whether the device is on an expensive network (cellular, a personal hotspot) right now.
  Future<bool> expensiveNetwork();

  /// Bytes already kept for [partPath] (finished part file or resumable progress).
  Future<int> receivedBytes(String partPath);
  Future<String> sha256(String path);

  /// Unpacks a .tar.bz2, keeping entries selected by [rules] with the desktop's selectArchiveEntry
  /// semantics (strip the single top-level directory; '*' = all; 'dir/' = prefix; else exact).
  Future<void> extractTarBz2(
    String archivePath,
    String directory,
    List<String> rules,
  );
  Future<int?> freeBytes(String path);
  Future<void> excludeFromBackup(String path);
}

enum LocalModelState { absent, paused, downloading, installed, error }

class LocalModelStatus {
  const LocalModelStatus(
    this.id,
    this.state,
    this.receivedBytes,
    this.totalBytes, [
    this.error,
  ]);
  final String id;
  final LocalModelState state;
  final int receivedBytes;
  final int totalBytes;

  /// Error code of the last failed download.
  final String? error;
}

sealed class LocalModelEvent {
  const LocalModelEvent(this.id);
  final String id;
}

class LocalModelStateEvent extends LocalModelEvent {
  const LocalModelStateEvent(super.id, this.state, [this.error]);
  final LocalModelState state;

  /// User-facing message when [state] is error.
  final String? error;
}

class LocalModelProgressEvent extends LocalModelEvent {
  const LocalModelProgressEvent(
    super.id,
    this.receivedBytes,
    this.totalBytes, {
    this.phase = LocalModelPhase.transferring,
  });
  final int receivedBytes;
  final int totalBytes;

  /// What the download is doing as of this event.
  final LocalModelPhase phase;
}

/// What a running download is doing now. A pause takes effect while transferring or verifying
/// (after the file being hashed is done); a commit (unpack and rename) always runs to the end.
enum LocalModelPhase { transferring, verifying, committing }

/// The first model of a [LocalModelManager.downloadPack] that failed, and why.
typedef LocalModelPackFailure = ({String id, LocalModelException error});

class _Pack {
  _Pack(this.allowExpensive, this.waitingForWifi);
  final bool allowExpensive;

  /// Started on an expensive network without leave to use it: the system is holding it until
  /// Wi-Fi. Cleared by the first bytes that arrive.
  bool waitingForWifi;
  bool paused = false;
  late final Future<LocalModelPackFailure?> future;
}

class _Transfer {
  _Transfer(this.allowExpensive);
  final bool allowExpensive;
  void Function()? onArrived;
  late final Future<Map<String, String>> future;
  int receivedBytes = 0;
  LocalModelPhase phase = LocalModelPhase.transferring;
  bool get committing => phase == LocalModelPhase.committing;
  bool aborted = false;
  String? key;
}

/// Downloads catalog models into `root/<id>/`. Partial files survive cancellation and restarts;
/// nothing is visible under `root/<id>/` until every file matched its pinned sha256 and the staging
/// directory has been renamed into place.
class LocalModelManager {
  LocalModelManager({
    required String root,
    required this.catalog,
    required this.transport,
    required this.ramBytes,
    String Function()? language,
    DateTime Function()? clock,
    MirrorLatencyProber? mirrorProber,
    bool Function(LocalModel model)? runsHere,
    this.target = LocalModelTarget.ios,
  }) : root = Directory(root).absolute.path,
       runsHere = runsHere ?? _runsOnIos,
       language = language ?? (() => 'en'),
       clock = clock ?? DateTime.now,
       _mirrorProber =
           mirrorProber ?? MirrorLatencyProber(clock: clock ?? DateTime.now);

  final String root;
  final LocalModelCatalog catalog;
  final LocalModelTransport transport;
  final int ramBytes;
  final String Function() language;
  final DateTime Function() clock;
  final MirrorLatencyProber _mirrorProber;

  /// Whether this device's engines can run a catalog entry: [LocalModel.runsOnIos] unless the
  /// platform says otherwise (Android passes [LocalModel.runsOnAndroid]). Listing and downloading
  /// both use it.
  final bool Function(LocalModel model) runsHere;
  static bool _runsOnIos(LocalModel model) => model.runsOnIos;

  /// Whose files and memory gate apply ([LocalModel.filesFor], [LocalModel.fitFor]).
  final LocalModelTarget target;
  List<LocalModelFile> _files(LocalModel model) => model.filesFor(target);
  int _downloadBytes(LocalModel model) => model.downloadBytesFor(target);

  /// What [model] downloads on this phone.
  int downloadBytes(LocalModel model) => _downloadBytes(model);

  /// Whether this phone's memory runs [model].
  LocalModelFit fit(LocalModel model) => model.fitFor(target, ramBytes);

  final _events = StreamController<LocalModelEvent>.broadcast();
  final _active = <String, _Transfer>{};
  final _errors = <String, String>{};
  final _removals = <String, Future<void>>{};
  final _packs = <String, _Pack>{};
  Future<void>? _rootReady;

  Stream<LocalModelEvent> get events => _events.stream;

  String modelDirectory(String id) => '$root/$id';
  String partialDirectory(String id) => '$root/$_partial/$id';
  String _partPath(String id, LocalModelFile file) =>
      '${partialDirectory(id)}/${localModelPartName(file)}';

  LocalModel model(String id) =>
      catalog.find(id) ??
      (throw const LocalModelException('unknown_model', '未知的本地模型'));

  bool installed(String id) {
    final model = this.model(id);
    try {
      final marker = jsonDecode(
        File('${modelDirectory(id)}/$localModelMarker').readAsStringSync(),
      );
      final files = marker is Map ? marker['files'] : null;
      return marker['id'] == id &&
          files is Map &&
          _files(model).every((file) => files[file.name] == file.sha256);
    } catch (_) {
      return false;
    }
  }

  /// An earlier version of [id] is on the phone: its marker names it, but the catalog now pins
  /// other files (a model swapped under the same id). It no longer counts as installed; downloading
  /// replaces it in place.
  bool outdated(String id) {
    if (installed(id)) return false;
    try {
      final marker = jsonDecode(
        File('${modelDirectory(id)}/$localModelMarker').readAsStringSync(),
      );
      return marker is Map && marker['id'] == id && marker['files'] is Map;
    } catch (_) {
      return false;
    }
  }

  /// On the phone and usable: installed, or an earlier version not yet replaced by its update.
  bool runnable(String id) => installed(id) || outdated(id);

  /// Absolute paths of an installed model's files, keyed by role; archives resolve to the model directory.
  Map<String, String>? installedFiles(String id) {
    final model = this.model(id);
    if (!installed(id)) return null;
    final directory = modelDirectory(id);
    return {
      for (final file in _files(model))
        file.role ?? file.name: file.role == 'archive'
            ? directory
            : '$directory/${file.name}',
    };
  }

  Future<int> _kept(String id, LocalModelFile file) async =>
      math.min(file.bytes, await transport.receivedBytes(_partPath(id, file)));

  Future<LocalModelStatus> status(String id) async {
    final model = this.model(id);
    final total = _downloadBytes(model);
    if (installed(id)) {
      return LocalModelStatus(id, LocalModelState.installed, total, total);
    }
    final active = _active[id];
    if (active != null) {
      return LocalModelStatus(
        id,
        LocalModelState.downloading,
        active.receivedBytes,
        total,
      );
    }
    var received = 0;
    for (final file in _files(model)) {
      received += await _kept(id, file);
    }
    final error = _errors[id];
    if (error != null) {
      return LocalModelStatus(
        id,
        LocalModelState.error,
        received,
        total,
        error,
      );
    }
    return LocalModelStatus(
      id,
      received > 0 ? LocalModelState.paused : LocalModelState.absent,
      received,
      total,
    );
  }

  /// What [id]'s running download is doing, or null when none is running.
  LocalModelPhase? phase(String id) => _active[id]?.phase;

  /// Bytes the installed files of [id] take on disk (archives are unpacked, so this is what deleting
  /// frees, not the download size); null when it is not installed or cannot be measured.
  Future<int?> installedBytes(String id) async {
    try {
      if (!installed(id)) return null;
      var total = 0;
      await for (final entry in Directory(
        modelDirectory(id),
      ).list(recursive: true, followLinks: false)) {
        if (entry is File) total += await entry.length();
      }
      return total;
    } catch (_) {
      return null;
    }
  }

  static String _packKey(List<String> ids) => ids.join('+');

  /// Downloads [ids] one after the other as one unit (the offline voice pack is two models). It runs
  /// here, not in a page, so closing the page never strands the pack half done. Calling it again
  /// while it runs joins it (and lifts a [pausePack] that has not taken effect yet). Never throws:
  /// completes with the first failure, or null once every model is installed or the pack was paused.
  ///
  /// [allowExpensive] false keeps it off expensive networks (see [LocalModelTransport.fetch]);
  /// [waitingForWifi] says the device is on one now, so the pack starts out waiting
  /// ([packWaitingForWifi]). Joining a pack under the other policy pauses it, keeping its bytes,
  /// and starts it again under this one.
  Future<LocalModelPackFailure?> downloadPack(
    List<String> ids, {
    bool allowExpensive = true,
    bool waitingForWifi = false,
  }) {
    final key = _packKey(ids);
    final running = _packs[key];
    if (running != null) {
      if (running.allowExpensive == allowExpensive) {
        running.paused = false;
        return running.future;
      }
      return () async {
        await pausePack(ids);
        await running.future;
        return downloadPack(
          ids,
          allowExpensive: allowExpensive,
          waitingForWifi: waitingForWifi,
        );
      }();
    }
    final pack = _Pack(allowExpensive, waitingForWifi && !allowExpensive);
    _packs[key] = pack;
    pack.future = () async {
      try {
        for (final id in ids) {
          if (pack.paused) return null;
          try {
            if (installed(id)) continue;
            await download(
              id,
              allowExpensive: allowExpensive,
              onArrived: () {
                if (!pack.waitingForWifi) return;
                pack.waitingForWifi = false;
                _emit(LocalModelStateEvent(id, LocalModelState.downloading));
              },
            );
          } on LocalModelException catch (error) {
            return error.code == 'cancelled' ? null : (id: id, error: error);
          } catch (error) {
            return (
              id: id,
              error: LocalModelException('download_failed', '模型下载失败：$error'),
            );
          }
        }
        return null;
      } finally {
        if (identical(_packs[key], pack)) _packs.remove(key);
      }
    }();
    return pack.future;
  }

  /// Whether the running [downloadPack] of [ids] is held until Wi-Fi and has not received a byte.
  bool packWaitingForWifi(List<String> ids) =>
      _packs[_packKey(ids)]?.waitingForWifi ?? false;

  /// Whether the device is on an expensive network right now; false when that cannot be told.
  Future<bool> onExpensiveNetwork() async {
    try {
      return await transport.expensiveNetwork();
    } catch (_) {
      return false;
    }
  }

  /// The running [downloadPack] of [ids], if any.
  Future<LocalModelPackFailure?>? runningPack(List<String> ids) =>
      _packs[_packKey(ids)]?.future;

  /// Pauses the pack: the model transferring stops (its bytes are kept) and no later model starts,
  /// even when the current one is already committing and finishes anyway.
  Future<void> pausePack(List<String> ids) async {
    _packs[_packKey(ids)]?.paused = true;
    for (final id in ids) {
      await cancel(id);
    }
  }

  /// Whether [pausePack] would stop anything now: a model transferring or verifying, or one the
  /// running pack has yet to start. False while only a final commit is left.
  bool packPausable(List<String> ids) {
    final pack = _packs[_packKey(ids)];
    if (pack != null && pack.paused) return false;
    for (final id in ids) {
      try {
        if (installed(id)) continue;
      } catch (_) {
        continue;
      }
      final phase = this.phase(id);
      if (phase == null ? pack != null : phase != LocalModelPhase.committing) {
        return true;
      }
    }
    return false;
  }

  /// Stops the pack from starting anything more, then deletes each of [ids] in turn. With
  /// [partialOnly] only unfinished downloads go: an earlier version still on the phone (see
  /// [outdated]) stays usable.
  Future<void> removePack(List<String> ids, {bool partialOnly = false}) async {
    _packs[_packKey(ids)]?.paused = true;
    for (final id in ids) {
      await remove(id, partialOnly: partialOnly);
    }
  }

  /// Entries this device cannot run ([runsHere]) are omitted, so no list built from this can
  /// offer them.
  Future<List<LocalModelStatus>> statuses() => Future.wait([
    for (final model in catalog.models)
      if (runsHere(model)) status(model.id),
  ]);

  /// Whether [id] names files under [root] that the catalog no longer lists (a model dropped in
  /// an update): a directory carrying this manager's marker, or an unfinished download.
  bool _orphan(String id) =>
      catalog.find(id) == null &&
      _safeId(id) &&
      (_marked(id) || Directory(partialDirectory(id)).existsSync());

  /// An id names one directory directly under [root]: no separators, no `.`/`..`, nothing hidden.
  static bool _safeId(String id) =>
      id.isNotEmpty &&
      !id.startsWith('.') &&
      !id.contains('/') &&
      !id.contains('\\') &&
      !id.contains('\u0000');

  /// Whether `root/<id>` carries the marker this manager writes on install.
  bool _marked(String id) =>
      File('${modelDirectory(id)}/$localModelMarker').existsSync();

  /// A model directory is ours when the catalog lists it or it carries the install marker; an
  /// unlisted id known only from an unfinished download never reaches a same-named directory.
  bool _ownsModelDirectory(String id) =>
      catalog.find(id) != null || _marked(id);

  /// Models the catalog no longer lists that still take space, with the bytes deleting them frees.
  Future<List<({String id, int bytes})>> orphans() async {
    final ids = <String>{};
    for (final path in [root, '$root/$_partial']) {
      final directory = Directory(path);
      if (!await directory.exists()) continue;
      await for (final entry in directory.list(followLinks: false)) {
        final id = entry.path.split('/').last;
        if (entry is Directory && _orphan(id)) ids.add(id);
      }
    }
    return [
      for (final id in ids.toList()..sort())
        (
          id: id,
          bytes:
              (_ownsModelDirectory(id)
                  ? await _directoryBytes(modelDirectory(id))
                  : 0) +
              await _directoryBytes(partialDirectory(id)),
        ),
    ];
  }

  static Future<int> _directoryBytes(String path) async {
    var total = 0;
    try {
      final directory = Directory(path);
      if (!await directory.exists()) return 0;
      await for (final entry in directory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entry is File) total += await entry.length();
      }
    } catch (_) {
      // Advisory: what cannot be measured counts as nothing.
    }
    return total;
  }

  Future<
    ({
      int installedBytes,
      int? freeBytes,
      List<({String id, int bytes})> orphans,
    })
  >
  usage() async {
    var installedBytes = 0;
    for (final model in catalog.models) {
      if (installed(model.id)) installedBytes += _downloadBytes(model);
    }
    final orphans = await this.orphans();
    for (final orphan in orphans) {
      installedBytes += orphan.bytes;
    }
    int? freeBytes;
    try {
      await _ensureRoot();
      freeBytes = await transport.freeBytes(root);
    } catch (_) {
      // Free space is advisory in the panel.
    }
    return (
      installedBytes: installedBytes,
      freeBytes: freeBytes,
      orphans: orphans,
    );
  }

  /// Starts or resumes a download; concurrent calls for the same model share one transfer, under
  /// the policy the first one set. [onArrived] runs when the transport reports bytes.
  Future<Map<String, String>> download(
    String id, {
    bool allowExpensive = true,
    void Function()? onArrived,
  }) => Future.sync(() {
    final model = this.model(id);
    if (!runsHere(model)) {
      throw const LocalModelException('unsupported_model', '这个模型不能在这台设备上运行');
    }
    // Before the installed check: files being deleted must never be handed out.
    if (_removals.containsKey(id)) {
      throw const LocalModelException('busy', '模型正在删除，请稍后再试');
    }
    if (installed(id)) return installedFiles(id)!;
    final existing = _active[id];
    if (existing != null) {
      if (onArrived != null) existing.onArrived = onArrived;
      return existing.future;
    }
    if (model.fitFor(target, ramBytes) == LocalModelFit.unsupported) {
      throw const LocalModelException('unsupported_device', '这台设备的内存不足以运行该模型');
    }
    final transfer = _Transfer(allowExpensive)..onArrived = onArrived;
    _errors.remove(id);
    transfer.future = _run(model, transfer).then(
      (files) {
        _active.remove(id);
        _emit(LocalModelStateEvent(id, LocalModelState.installed));
        return files;
      },
      onError: (Object error) {
        _active.remove(id);
        if (transfer.aborted) {
          _emit(LocalModelStateEvent(id, LocalModelState.paused));
          throw const LocalModelException('cancelled', '下载已暂停');
        }
        final failure = error is LocalModelException
            ? error
            : LocalModelException('download_failed', '模型下载失败：$error');
        _errors[id] = failure.code;
        _emit(LocalModelStateEvent(id, LocalModelState.error, failure.message));
        throw failure;
      },
    );
    _active[id] = transfer;
    _emit(LocalModelStateEvent(id, LocalModelState.downloading));
    return transfer.future;
  });

  /// Pauses a transfer; its partial files are kept for a later resume. Once every file is verified the
  /// install commits (unpack and rename) without interruption, since the partial files move into staging.
  Future<void> cancel(String id) async {
    final active = _active[id];
    if (active != null && !active.committing) await _abort(active);
  }

  Future<void> _abort(_Transfer transfer) async {
    transfer.aborted = true;
    final key = transfer.key;
    if (key != null) await transport.cancel(key);
  }

  /// Ids whose removal under way keeps the installed files.
  final _partialRemovals = <String>{};

  /// Deletes a model and its partial files; downloads of the same model are refused until it finishes.
  /// With [partialOnly] the installed (or [outdated]) files are kept and only the unfinished download
  /// goes. A model the catalog no longer lists ([orphans]) can be removed too.
  Future<void> remove(String id, {bool partialOnly = false}) {
    if (!_orphan(id)) model(id);
    final pending = _removals[id];
    if (pending != null) {
      // A full removal asked during a partial one runs once that is done.
      if (!partialOnly && _partialRemovals.contains(id)) {
        return pending.then(
          (_) => remove(id),
          onError: (Object _) => remove(id),
        );
      }
      return pending;
    }
    if (partialOnly) _partialRemovals.add(id);
    final removal =
        () async {
          final active = _active[id];
          if (active != null) {
            await _abort(active);
            await active.future.then((_) {}, onError: (_) {});
          }
          _errors.remove(id);
          final ownsModelDirectory = _ownsModelDirectory(id);
          for (final path in [
            partialDirectory(id),
            if (!partialOnly && ownsModelDirectory) modelDirectory(id),
          ]) {
            final directory = Directory(path);
            if (await directory.exists()) {
              await directory.delete(recursive: true);
            }
          }
          _emit(
            LocalModelStateEvent(
              id,
              partialOnly && catalog.find(id) != null && installed(id)
                  ? LocalModelState.installed
                  : LocalModelState.absent,
            ),
          );
        }()
        // A block body: returning the removed future would make whenComplete wait on itself.
        .whenComplete(() {
          _removals.remove(id);
          _partialRemovals.remove(id);
        });
    _removals[id] = removal;
    return removal;
  }

  void _emit(LocalModelEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  Future<void> dispose() => _events.close();

  Future<void> _ensureRoot() => _rootReady ??=
      () async {
        await Directory(root).create(recursive: true);
        await transport.excludeFromBackup(root);
      }().catchError((Object error) {
        _rootReady = null;
        throw error;
      });

  Future<void> _ensureSpace(LocalModel model) async {
    var needed = _diskMarginBytes;
    for (final file in _files(model)) {
      final remaining = file.bytes - await _kept(model.id, file);
      // An archive needs room for itself and its unpacked contents at the same time.
      needed += file.role == 'archive' ? remaining + file.bytes * 2 : remaining;
    }
    int? free;
    try {
      free = await transport.freeBytes(root);
    } catch (_) {
      return;
    }
    if (free != null && free < needed) {
      throw LocalModelException(
        'insufficient_space',
        // The shortfall: what has to be freed, not the whole download.
        '磁盘空间不足：还需要约 ${((needed - free) / (1024 * 1024 * 1024)).ceil()} GB',
      );
    }
  }

  void _setPhase(LocalModel model, _Transfer transfer, LocalModelPhase phase) {
    if (transfer.phase == phase) return;
    transfer.phase = phase;
    _emit(
      LocalModelProgressEvent(
        model.id,
        transfer.receivedBytes,
        _downloadBytes(model),
        phase: phase,
      ),
    );
  }

  void _throwIfAborted(_Transfer transfer) {
    if (transfer.aborted) throw const LocalModelException('cancelled', '下载已暂停');
  }

  Future<Map<String, String>> _run(LocalModel model, _Transfer transfer) async {
    final files = _files(model);
    final partial = partialDirectory(model.id);
    await _ensureRoot();
    await Directory(partial).create(recursive: true);
    // Parts of other weights (an earlier catalog pin) can never complete this download.
    final current = [for (final file in files) localModelPartName(file)];
    await for (final entry in Directory(partial).list(followLinks: false)) {
      final name = entry.path.split('/').last;
      if (name == 'staging' ||
          current.any((part) => name == part || name.startsWith('$part.'))) {
        continue;
      }
      await entry.delete(recursive: true);
    }
    final staging = Directory('$partial/staging');
    // Before the space check: a failed unpack must not block its own retry.
    await _discardStaging(model, staging);
    await _ensureSpace(model);
    final done = {
      for (final file in files) file.name: await _kept(model.id, file),
    };
    DateTime? reportedAt;
    // The transport reports every few KB; each report rebuilds the panel.
    void report(bool complete) {
      transfer.receivedBytes = done.values.fold(0, (sum, value) => sum + value);
      final now = clock();
      if (!complete &&
          reportedAt != null &&
          now.difference(reportedAt!) < _progressInterval) {
        return;
      }
      reportedAt = now;
      _emit(
        LocalModelProgressEvent(
          model.id,
          transfer.receivedBytes,
          _downloadBytes(model),
          phase: transfer.phase,
        ),
      );
    }

    for (final file in files) {
      _throwIfAborted(transfer);
      await _fetchFile(model, file, transfer, (bytes) {
        done[file.name] = math.min(bytes, file.bytes);
        report(bytes >= file.bytes);
      });
    }
    _throwIfAborted(transfer);
    _setPhase(model, transfer, LocalModelPhase.committing);
    try {
      await staging.create(recursive: true);
      for (final file in files) {
        final source = _partPath(model.id, file);
        if (file.role == 'archive') {
          await _extract(source, staging, file.extract!);
        } else {
          // A rename keeps peak disk use at one copy of a multi-gigabyte model.
          await File(source).rename('${staging.path}/${file.name}');
        }
      }
      await File('${staging.path}/$localModelMarker').writeAsString(
        jsonEncode({
          'id': model.id,
          'files': {for (final file in files) file.name: file.sha256},
          'installedAt': clock().toUtc().toIso8601String(),
        }),
      );
      final target = Directory(modelDirectory(model.id));
      if (await target.exists()) await target.delete(recursive: true);
      await staging.rename(target.path);
    } catch (_) {
      await _discardStaging(model, staging).catchError((_) {});
      rethrow;
    }
    await Directory(partial).delete(recursive: true);
    return installedFiles(model.id)!;
  }

  /// Removes an unfinished commit's staging directory, first moving verified files it took from
  /// their part files back, so only unpacked output is lost and nothing is downloaded again.
  Future<void> _discardStaging(LocalModel model, Directory staging) async {
    if (!await staging.exists()) return;
    for (final file in _files(model)) {
      if (file.role == 'archive') continue;
      final moved = File('${staging.path}/${file.name}');
      final part = File(_partPath(model.id, file));
      if (await moved.exists() && !await part.exists()) {
        await moved.rename(part.path);
      }
    }
    await staging.delete(recursive: true);
  }

  Future<void> _extract(
    String archive,
    Directory staging,
    List<String> rules,
  ) async {
    Future<int> count() async => await staging
        .list(recursive: true)
        .where((entry) => entry is File)
        .length;
    final before = await count();
    await transport.extractTarBz2(archive, staging.path, rules);
    for (final rule in rules.where(
      (rule) => rule != '*' && !rule.endsWith('/'),
    )) {
      if (!await File('${staging.path}/$rule').exists()) {
        throw LocalModelException('archive_invalid', '模型压缩包缺少 $rule');
      }
    }
    if (await count() == before) {
      throw const LocalModelException('archive_invalid', '模型压缩包为空');
    }
  }

  Future<void> _fetchFile(
    LocalModel model,
    LocalModelFile file,
    _Transfer transfer,
    void Function(int) onBytes,
  ) async {
    Object? lastError;
    // Native resume data only counts for the URL that produced it, so kept
    // bytes pin the next attempt to that mirror before any faster one.
    final pin = File('${_partPath(model.id, file)}.source');
    final resumeFrom = await _kept(model.id, file) > 0 && await pin.exists()
        ? (await pin.readAsString()).trim()
        : null;
    final probed = await _mirrorProber.orderSources(file.sources, language());
    final ordered = file.sources.contains(resumeFrom)
        ? [resumeFrom!, ...probed.where((source) => source != resumeFrom)]
        : probed;
    for (final source in ordered) {
      try {
        await pin.writeAsString(source, flush: true);
        await _fetchFrom(model, file, Uri.parse(source), transfer, onBytes);
        _mirrorProber.clearPenalty(source);
        return;
      } catch (error) {
        // A mirror serving different bytes has already had its partial file discarded; the next source
        // starts from zero. Never penalize user-initiated pauses/cancellations.
        if (transfer.aborted ||
            (error is LocalModelException && error.code == 'cancelled')) {
          rethrow;
        }
        final checksum =
            error is LocalModelException && error.code == 'checksum_mismatch';
        _mirrorProber.recordFailure(
          source,
          penalty: checksum ? const Duration(minutes: 10) : null,
        );
        lastError = error;
      }
    }
    throw lastError is LocalModelException
        ? lastError
        : LocalModelException(
            'download_failed',
            '模型下载失败：${lastError ?? '网络错误'}',
          );
  }

  Future<void> _fetchFrom(
    LocalModel model,
    LocalModelFile file,
    Uri url,
    _Transfer transfer,
    void Function(int) onBytes,
  ) async {
    final partPath = _partPath(model.id, file);
    final part = File(partPath);
    final size = await part.exists() ? await part.length() : 0;
    if (size > file.bytes) await part.delete();
    if (size != file.bytes) {
      onBytes(await _kept(model.id, file));
      final key = transfer.key = '${model.id}/${file.name}';
      _throwIfAborted(transfer);
      _setPhase(model, transfer, LocalModelPhase.transferring);
      await transport.fetch(
        key: key,
        url: url,
        partPath: partPath,
        expectedBytes: file.bytes,
        allowExpensive: transfer.allowExpensive,
        onBytes: (bytes) {
          transfer.onArrived?.call();
          onBytes(bytes);
        },
      );
    }
    if (!await part.exists() || await part.length() != file.bytes) {
      if (await part.exists()) await part.delete();
      throw const LocalModelException('checksum_mismatch', '模型文件大小与目录不符');
    }
    _setPhase(model, transfer, LocalModelPhase.verifying);
    final digest = await transport.sha256(partPath);
    if (digest != file.sha256) {
      // Before honouring a pause: a known-bad file must not stay behind as paused progress.
      await part.delete();
      _throwIfAborted(transfer);
      throw const LocalModelException(
        'checksum_mismatch',
        '模型文件校验失败，已删除，请重新下载',
      );
    }
    _throwIfAborted(transfer);
    onBytes(file.bytes);
  }
}
