import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:path_provider/path_provider.dart';
import 'agent_workspace.dart';

/// Preview pictures for the artifact gallery.
///
/// Pages are rendered one at a time in the isolated native WebView and kept in
/// the app cache. A running Agent browser check always goes first: rendering
/// waits for it here, and the native host drops a picture in progress.
class ArtifactThumbnails {
  ArtifactThumbnails(
    this.workspace, {
    Future<Directory> Function()? cache,
    this.isBlank = _isBlank,
    this.retryDelay = const Duration(seconds: 1),
  }) : _cacheRoot = cache ?? getApplicationCacheDirectory;
  final AgentWorkspace workspace;
  final Future<Directory> Function() _cacheRoot;
  final Future<bool> Function(Uint8List image) isBlank;
  final Duration retryDelay;

  /// Larger pictures would cost more to decode than a small tile is worth.
  static const imageBytes = 8 * 1024 * 1024;
  static const cachedFiles = 240;
  static const _raster = {'png', 'jpg', 'jpeg', 'webp', 'gif'};
  static const _retryable = {
    'artifact_snapshot_busy',
    'artifact_snapshot_preempted',
    'artifact_unavailable',
  };
  final _unsupported = <String>{};
  final _pending = <String, Future<Uint8List?>>{};
  final _wanted = <String, List<bool Function()>>{};
  Future<void> _tail = Future.value();
  Future<Directory?>? _directory;

  /// Null means the tile keeps its type icon. [wanted] is asked again when the
  /// picture's turn comes, so scrolled-away tiles cost nothing.
  Future<Uint8List?> load(WorkspaceArtifact item, {bool Function()? wanted}) {
    final key = sha256
        .convert(
          utf8.encode(
            '$_space\n${item.path}\n'
            '${item.modified.microsecondsSinceEpoch}\n${item.bytes}',
          ),
        )
        .toString();
    if (_unsupported.contains(key)) return Future.value();
    (_wanted[key] ??= []).add(wanted ?? () => true);
    return _pending[key] ??= _load(key, item).whenComplete(() {
      // Returning the removed future here would make it wait for itself.
      _pending.remove(key);
      _wanted.remove(key);
    });
  }

  Future<Uint8List?> _load(String key, WorkspaceArtifact item) async {
    if (_raster.contains(item.extension)) {
      if (item.bytes > imageBytes) return null;
      try {
        return await workspace.documentSnapshot(item.path);
      } catch (_) {
        return null;
      }
    }
    if (workspace.snapshot == null ||
        (item.type != ArtifactType.web && item.extension != 'svg')) {
      return null;
    }
    final directory = await (_directory ??= _open());
    final file = directory == null ? null : File('${directory.path}/$key.jpg');
    try {
      if (file != null && await file.exists()) return await file.readAsBytes();
    } on FileSystemException {
      // Evicted by the system between the two calls; render it again.
    }
    final image = await _serial(() => _render(key, item));
    if (image == null || file == null) return image;
    try {
      await file.writeAsBytes(image, flush: false);
      await _trim(directory!);
    } on FileSystemException {
      // The cache is optional; a full disk must not hide the picture.
    }
    return image;
  }

  Future<Uint8List?> _render(String key, WorkspaceArtifact item) async {
    try {
      final html = item.type == ArtifactType.web
          ? await workspace.previewSource(item.path)
          : _svgPage(await workspace.documentSnapshot(item.path));
      for (var attempt = 0; attempt < 4; attempt++) {
        if (!_wanted[key]!.any((wanted) => wanted())) return null;
        await workspace.inspectionsIdle;
        try {
          final image = await workspace.snapshot!(html).timeout(
            const Duration(seconds: 10),
          );
          if (image != null && image.isNotEmpty && !await isBlank(image)) {
            return image;
          }
          break;
        } on PlatformException catch (error) {
          if (!_retryable.contains(error.code)) rethrow;
          // Something more important owns the WebView; try again shortly.
          if (attempt == 3) return null;
          await Future<void>.delayed(retryDelay);
        }
      }
    } catch (_) {
      // Timeouts, unreadable pages and hosts without snapshot support.
    }
    _unsupported.add(key);
    return null;
  }

  /// As an <img>, an SVG can neither run scripts nor load anything.
  static String _svgPage(Uint8List bytes) =>
      '<!doctype html><meta name="viewport" content="width=device-width">'
      '<body style="margin:0;height:100vh;display:grid;place-items:center;'
      'background:#fff"><img style="max-width:92%;max-height:92vh" '
      'src="data:image/svg+xml;base64,${base64Encode(bytes)}">';

  Future<T> _serial<T>(Future<T> Function() run) {
    final future = _tail.then((_) => run());
    _tail = future.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return future;
  }

  Future<Directory?> _open() async {
    try {
      final root = await _cacheRoot();
      return await Directory(
        '${root.path}/nova-artifact-thumbnails-v1',
      ).create(recursive: true);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _trim(Directory directory) async {
    final files = await directory.list().where((e) => e is File).toList();
    if (files.length <= cachedFiles) return;
    final aged = [
      for (final file in files) (file, (await file.stat()).modified),
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    for (final (file, _) in aged.take(files.length - cachedFiles)) {
      await file.delete();
    }
  }

  /// Names the Space without the container prefix, which iOS changes on every
  /// app update.
  late final _space = workspace.root.path.split('/').reversed.take(3).join('/');

  /// A page that painted nothing yet reads as a broken tile, not a preview.
  static Future<bool> _isBlank(Uint8List image) async {
    final codec = await ui.instantiateImageCodec(image);
    try {
      final frame = await codec.getNextFrame();
      try {
        final data = await frame.image.toByteData();
        if (data == null) return true;
        final pixels = data.buffer.asUint8List();
        var low = 255, high = 0;
        for (var i = 0; i + 3 < pixels.length; i += 4) {
          // Luma is enough to tell any drawing from a flat fill; a little
          // slack absorbs JPEG noise.
          final value =
              (pixels[i] * 3 + pixels[i + 1] * 6 + pixels[i + 2]) ~/ 10;
          if (value < low) low = value;
          if (value > high) high = value;
          if (high - low > 12) return false;
        }
        return true;
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }
}
