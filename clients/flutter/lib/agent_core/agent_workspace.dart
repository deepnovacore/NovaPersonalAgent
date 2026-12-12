import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import '../protocol/request_id.dart';
import 'package:flutter/services.dart';
import '../space/space_storage.dart';
import 'workspace_posix.dart';
import 'model_client.dart';

enum ArtifactType { web, document, sheet, slides, image, audio, video }

/// A finished file the user can open with [AgentWorkspace.openFile]. Sources,
/// inputs and repository plumbing are never artifacts.
class WorkspaceArtifact {
  const WorkspaceArtifact({
    required this.path,
    required this.type,
    required this.bytes,
    required this.modified,
  });

  /// Virtual path below /workspace.
  final String path;
  final ArtifactType type;
  final int bytes;
  final DateTime modified;

  bool sameVersion(WorkspaceArtifact other) =>
      path == other.path && modified == other.modified && bytes == other.bytes;

  String get name => path.split('/').last;
  String get extension => name.split('.').last.toLowerCase();

  /// A generated page is usually `<project>/index.html`, where only the
  /// directory says what it is.
  String get title {
    final parts = path.split('/');
    final stem = name.substring(0, name.length - extension.length - 1);
    return stem.toLowerCase() == 'index' &&
            type == ArtifactType.web &&
            parts.length > 3
        ? parts[parts.length - 2]
        : stem;
  }
}

/// The native Linux host bind-mounts this same directory at /workspace.
/// Model paths are virtual paths, never host filesystem paths.
class AgentWorkspace {
  AgentWorkspace(this.root, {this.inspect, this.present, this.snapshot});
  final Directory root;
  final Future<Map<String, dynamic>> Function(String html, String script)?
  inspect;
  final Future<void> Function(String title, String html)? present;

  /// Renders self-contained HTML in the same isolated WebView as [inspect]
  /// and returns the encoded first viewport.
  final Future<Uint8List?> Function(String html)? snapshot;
  static const htmlBytes = 256 * 1024;
  static const artifactDepth = 6, artifactEntries = 5000, artifactLimit = 200;

  /// Whether a file with this extension is listed as an artifact.
  static bool listsExtension(String extension) =>
      _artifactTypes.containsKey(extension.toLowerCase());

  static const _artifactTypes = {
    'html': ArtifactType.web,
    'htm': ArtifactType.web,
    'pdf': ArtifactType.document,
    'docx': ArtifactType.document,
    'doc': ArtifactType.document,
    'md': ArtifactType.document,
    'txt': ArtifactType.document,
    'rtf': ArtifactType.document,
    'xlsx': ArtifactType.sheet,
    'csv': ArtifactType.sheet,
    'pptx': ArtifactType.slides,
    'png': ArtifactType.image,
    'jpg': ArtifactType.image,
    'jpeg': ArtifactType.image,
    'webp': ArtifactType.image,
    'gif': ArtifactType.image,
    'svg': ArtifactType.image,
    'mp3': ArtifactType.audio,
    'wav': ArtifactType.audio,
    'm4a': ArtifactType.audio,
    'mp4': ArtifactType.video,
    'mov': ArtifactType.video,
  };
  static final _plumbing = RegExp(
    r'^(?:readme|changelog|license|agents|claude)(?:[.-][^.]+)*\.(?:md|txt|rtf)$',
    caseSensitive: false,
  );
  static const documentBytes = 25 * 1024 * 1024;
  static const documentExtensions = {'pdf', 'xlsx', 'csv', 'txt', 'md', 'json'};
  static const channel = MethodChannel('nova/artifacts/v1');
  static const readBytes = 65536;
  Future<void> _tail = Future.value();

  static bool supportsPlatform(TargetPlatform platform) =>
      platform == TargetPlatform.iOS || platform == TargetPlatform.android;

  static Future<AgentWorkspace> open() async {
    final support = await SpaceStorage.directory();
    final workspace = AgentWorkspace(
      Directory('${support.path}/nova-workspace'),
      inspect: (html, script) async => Map<String, dynamic>.from(
        await channel.invokeMapMethod<String, dynamic>('inspect', {
              'html': html,
              'script': script,
            }) ??
            {},
      ),
      present: (title, html) =>
          channel.invokeMethod<void>('open', {'title': title, 'html': html}),
      snapshot: (html) =>
          channel.invokeMethod<Uint8List>('snapshot', {'html': html}),
    );
    await workspace.initialize();
    await workspace.migrateLegacy(
      File('${support.path}/local-artifacts-v1.json'),
    );
    return workspace;
  }

  Future<void> initialize() async {
    await root.create(recursive: true);
  }

  String normalize(String path) {
    if (path.isEmpty || path.contains('\u0000') || path.length > 4096) {
      throw const AgentFailure('invalid_workspace_path');
    }
    if (path.startsWith('/')) {
      if (path != '/workspace' && !path.startsWith('/workspace/')) {
        throw const AgentFailure('path_outside_workspace');
      }
      path = path.substring('/workspace'.length);
    }
    final parts = <String>[];
    for (final part in path.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (parts.isEmpty) throw const AgentFailure('path_outside_workspace');
        parts.removeLast();
      } else {
        parts.add(part);
      }
    }
    return '/workspace${parts.isEmpty ? '' : '/${parts.join('/')}'}';
  }

  /// Reject symlinks rather than resolve guest absolute symlinks on the host.
  Future<File> resolve(String path) async {
    final virtual = normalize(path);
    await initialize();
    final canonicalRoot = await root.resolveSymbolicLinks();
    var current = canonicalRoot;
    for (final part in virtual.substring('/workspace'.length).split('/')) {
      if (part.isEmpty) continue;
      current = '$current/$part';
      if (await FileSystemEntity.type(current, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const AgentFailure('workspace_symlink_not_allowed');
      }
    }
    return File(current);
  }

  T _at<T>(
    String path,
    T Function(WorkspaceDirectory, String?) action, {
    bool create = false,
  }) {
    final parts = normalize(path)
        .substring('/workspace'.length)
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    var directory = WorkspaceDirectory.openRoot(root.path);
    try {
      for (final part in parts.take(parts.isEmpty ? 0 : parts.length - 1)) {
        final next = directory.child(part, create: create);
        directory.close();
        directory = next;
      }
      return action(directory, parts.isEmpty ? null : parts.last);
    } finally {
      directory.close();
    }
  }

  Future<T> _serial<T>(Future<T> Function() run) {
    final future = _tail.then((_) => run());
    _tail = future.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return future;
  }

  Map<String, dynamic> _metadata(String path, int bytes) => {
    'path': normalize(path),
    'bytes': bytes,
    'url': Uri(
      scheme: 'nova-file',
      host: '',
      pathSegments: normalize(path).split('/'),
    ).toString(),
  };

  Future<Map<String, dynamic>> write(String path, String content) =>
      _serial(() async {
        final bytes = utf8.encode(content);
        if (bytes.length > 1024 * 1024) {
          throw const AgentFailure('file_write_too_large');
        }
        await resolve(path);
        _at(path, (directory, name) {
          if (name == null) throw const AgentFailure('not_regular_file');
          directory.atomicWrite(name, bytes);
        }, create: true);
        return _metadata(path, bytes.length);
      });

  /// Copies picker-owned files through held descriptors; no workspace symlink
  /// or guest-controlled path is handed to a system viewer.
  Future<Map<String, dynamic>> importDocument(
    File source,
    String name,
  ) => _serial(() async {
    if (name.isEmpty ||
        utf8.encode(name).length > 240 ||
        RegExp(r'[\x00-\x1f\x7f/\\]').hasMatch(name) ||
        name == '.' ||
        name == '..' ||
        !documentExtensions.contains(name.split('.').last.toLowerCase())) {
      throw const AgentFailure('unsupported_document_name');
    }
    // Walk from / to reject links in the source's ancestors as well as leaf.
    var sourcePath = source.absolute.path;
    // Darwin exposes its OS-owned /private/var directory through /var.
    // Picker cache URLs may use either spelling; no other links are followed.
    if ((Platform.isIOS || Platform.isMacOS) &&
        sourcePath.startsWith('/var/')) {
      sourcePath = '/private$sourcePath';
    }
    // In Android's app mount namespace user 0 is an OS-owned alias to
    // /data/data (unlike adb's namespace). Do not resolve picker-owned links.
    if (Platform.isAndroid && sourcePath.startsWith('/data/user/0/')) {
      sourcePath = sourcePath.replaceFirst('/data/user/0/', '/data/data/');
    }
    final parts = sourcePath.split('/').where((p) => p.isNotEmpty).toList();
    var directory = WorkspaceDirectory.openRoot('/', searchOnly: true);
    late Uint8List bytes;
    try {
      for (final part in parts.take(parts.length - 1)) {
        final next = directory.child(part, searchOnly: true);
        directory.close();
        directory = next;
      }
      final input = directory.file(parts.last);
      try {
        bytes = input.readAll(documentBytes);
      } finally {
        input.close();
      }
    } finally {
      directory.close();
    }
    final path = '/workspace/inbox/${requestId()}/$name';
    await resolve(path);
    _at(
      path,
      (directory, name) => directory.atomicWrite(name!, bytes),
      create: true,
    );
    return _metadata(path, bytes.length);
  });

  static const imageBytes = 10 * 1024 * 1024;

  /// The image type its first bytes declare, or null for anything else.
  static String? sniffImage(Uint8List bytes) {
    bool starts(List<int> magic, [int at = 0]) {
      if (bytes.length < at + magic.length) return false;
      for (var i = 0; i < magic.length; i++) {
        if (bytes[at + i] != magic[i]) return false;
      }
      return true;
    }

    if (starts([0xff, 0xd8, 0xff])) return 'image/jpeg';
    if (starts([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
      return 'image/png';
    }
    if (starts([0x52, 0x49, 0x46, 0x46]) &&
        starts([0x57, 0x45, 0x42, 0x50], 8)) {
      return 'image/webp';
    }
    if (starts([0x47, 0x49, 0x46, 0x38])) return 'image/gif';
    return null;
  }

  /// Stores a picked photo in the inbox. Only the bytes are trusted, never
  /// the picker's name or claimed type.
  Future<Map<String, dynamic>> importImage(Uint8List bytes) =>
      _serial(() async {
        final mediaType = sniffImage(bytes);
        if (mediaType == null) throw const AgentFailure('unsupported_image');
        if (bytes.length > imageBytes) {
          throw const AgentFailure('image_too_large');
        }
        final extension = mediaType.split('/').last.replaceAll('jpeg', 'jpg');
        final path = '/workspace/inbox/${requestId()}/photo.$extension';
        await resolve(path);
        _at(
          path,
          (directory, name) => directory.atomicWrite(name!, bytes),
          create: true,
        );
        return {
          ..._metadata(path, bytes.length),
          'kind': 'image',
          'media_type': mediaType,
        };
      });

  /// Snapshot for sharing: the descriptor remains authoritative if a guest
  /// renames a directory or replaces a leaf while this read is in progress.
  Future<Uint8List> documentSnapshot(String pathOrUrl) async {
    final path = previewPath(pathOrUrl);
    // Only deliberately published outputs and imported inputs may leave the
    // workspace. In particular .nova logs and arbitrary scripts are not exports.
    if (!path.startsWith('/workspace/outputs/') &&
        !path.startsWith('/workspace/inbox/')) {
      throw const AgentFailure('document_not_exportable');
    }
    await resolve(path);
    return _at(path, (directory, name) {
      if (name == null) throw const AgentFailure('not_regular_file');
      final input = directory.file(name);
      try {
        return input.readAll(documentBytes);
      } finally {
        input.close();
      }
    });
  }

  /// Finished files, newest first: documents and media NearSide published to
  /// /workspace/outputs plus HTML anywhere, which is what [openFile] accepts.
  /// Every level is opened relative to its parent's held descriptor, so no
  /// symlink is followed even if the guest swaps one in mid-walk.
  Future<List<WorkspaceArtifact>> listArtifacts() async {
    await initialize();
    final found = <WorkspaceArtifact>[];
    var entries = 0, directories = 0;
    Future<void> walk(WorkspaceDirectory directory, List<String> parts) async {
      if (++directories % 16 == 0) await Future<void>.delayed(Duration.zero);
      if (entries >= artifactEntries) return;
      final rows =
          directory.listing(limit: artifactEntries - entries)['entries']
              as List<Map<String, dynamic>>;
      entries += rows.length;
      final children = <String>[];
      for (final row in rows) {
        final name = row['name'] as String, type = row['type'] as String;
        if (name.startsWith('.') ||
            name == 'node_modules' ||
            (parts.isEmpty && name == 'inbox') ||
            type == 'link') {
          continue;
        }
        if (type != 'directory') {
          final artifact = _artifactFile(directory, parts, name);
          if (artifact != null) found.add(artifact);
        }
        // Filesystems without d_type report "unknown"; a failed child open
        // below sorts those out.
        if (type == 'directory' || type == 'unknown') children.add(name);
      }
      if (parts.length >= artifactDepth) return;
      // A large project tree must not use up the budget before outputs.
      if (parts.isEmpty && children.remove('outputs')) {
        children.insert(0, 'outputs');
      }
      for (final name in children) {
        WorkspaceDirectory? child;
        try {
          child = directory.child(name);
          await walk(child, [...parts, name]);
        } on FileSystemException {
          // Removed, replaced by a link, or unreadable since it was listed.
        } finally {
          child?.close();
        }
      }
    }

    final top = WorkspaceDirectory.openRoot(root.path);
    try {
      await walk(top, const []);
    } finally {
      top.close();
    }
    found.sort((a, b) {
      final order = b.modified.compareTo(a.modified);
      return order != 0 ? order : a.path.compareTo(b.path);
    });
    return found.take(artifactLimit).toList();
  }

  static WorkspaceArtifact? _artifactFile(
    WorkspaceDirectory directory,
    List<String> parts,
    String name,
  ) {
    final dot = name.lastIndexOf('.');
    final type = dot < 1
        ? null
        : _artifactTypes[name.substring(dot + 1).toLowerCase()];
    if (type == null ||
        _plumbing.hasMatch(name) ||
        (type != ArtifactType.web &&
            (parts.isEmpty || parts.first != 'outputs'))) {
      return null;
    }
    try {
      final file = directory.file(name);
      try {
        // Nothing larger can be opened, so listing it would only mislead.
        return file.length >
                (type == ArtifactType.web ? htmlBytes : documentBytes)
            ? null
            : WorkspaceArtifact(
                path: ['/workspace', ...parts, name].join('/'),
                type: type,
                bytes: file.length,
                modified: file.modified,
              );
      } finally {
        file.close();
      }
    } on FileSystemException {
      return null;
    }
  }

  Future<void> openFile(String pathOrUrl) async {
    final path = previewPath(pathOrUrl);
    if (RegExp(r'\.html?$', caseSensitive: false).hasMatch(path)) {
      return openPreview(pathOrUrl);
    }
    final bytes = await documentSnapshot(path);
    await channel.invokeMethod<void>('shareFile', {
      'name': path.split('/').last,
      'bytes': bytes,
    });
  }

  Future<Map<String, dynamic>> read(
    String path, {
    int offset = 1,
    int limit = 2000,
  }) async {
    if (offset < 1 || limit < 1 || limit > 2000) {
      throw const AgentFailure('invalid_read_range');
    }
    await resolve(
      path,
    ); // Preflight only; held descriptors authorize all IO below.
    final opened = _at<Object>(path, (directory, name) {
      WorkspaceDirectory? listing;
      if (name == null) {
        return {
          'path': normalize(path),
          ...directory.listing(offset: offset, limit: limit),
        };
      }
      try {
        listing = directory.child(name);
      } on FileSystemException catch (error) {
        if (error.osError?.errorCode != 20) rethrow;
      }
      if (listing != null) {
        try {
          return {
            'path': normalize(path),
            ...listing.listing(offset: offset, limit: limit),
          };
        } finally {
          listing.close();
        }
      }
      return directory.file(name);
    });
    if (opened is Map<String, dynamic>) return opened;
    final input = opened as WorkspaceFile;
    final length = input.length;
    final bytes = <int>[];
    var line = 1, consumed = 0;
    var done = false;
    var batches = 0;
    try {
      while (!done) {
        final chunk = input.read(32768);
        if (chunk.isEmpty) break;
        for (final byte in chunk) {
          if (line >= offset && bytes.length == readBytes) {
            done = true;
            break;
          }
          consumed++;
          if (line >= offset) bytes.add(byte);
          if (byte == 10) line++;
          if (line >= offset + limit) {
            done = true;
            break;
          }
        }
        if (!done && ++batches % 8 == 0) {
          // Keep the inode open while yielding; never reopen through a path.
          await Future<void>.delayed(Duration.zero);
        }
      }
    } finally {
      input.close();
    }
    final truncated = consumed < length;
    String? content;
    if (!bytes.contains(0)) {
      // A byte budget may split the final UTF-8 sequence; don't split a scalar.
      for (
        var trim = 0;
        trim <= (truncated ? min(3, bytes.length) : 0);
        trim++
      ) {
        try {
          content = utf8.decode(bytes.sublist(0, bytes.length - trim));
          break;
        } on FormatException {
          /* A binary file is returned as metadata only. */
        }
      }
    }
    return {
      ..._metadata(path, length),
      'type': 'file',
      'offset': offset,
      'binary': content == null,
      'content': ?content,
      'truncated': truncated,
    };
  }

  Future<Map<String, dynamic>> edit(
    String path,
    String oldString,
    String newString, {
    bool replaceAll = false,
  }) => _serial(() async {
    if (oldString.isEmpty) throw const AgentFailure('empty_edit_match');
    await resolve(path);
    return _at(path, (directory, name) {
      if (name == null) throw const AgentFailure('not_regular_file');
      final input = directory.file(name);
      late String source;
      try {
        if (input.length > 1024 * 1024) {
          throw const AgentFailure('file_edit_too_large');
        }
        source = utf8.decode(input.readAll(1024 * 1024));
      } finally {
        input.close();
      }
      final matches = oldString.allMatches(source).length;
      if (matches == 0) throw const AgentFailure('edit_match_not_found');
      if (matches > 1 && !replaceAll) {
        throw const AgentFailure('edit_match_ambiguous');
      }
      final result = source.replaceAll(oldString, newString);
      final bytes = utf8.encode(result);
      if (bytes.length > 1024 * 1024) {
        throw const AgentFailure('file_edit_too_large');
      }
      directory.atomicWrite(name, bytes);
      return {..._metadata(path, bytes.length), 'replacements': matches};
    });
  });

  Future<void> migrateLegacy(File legacy) => _serial(() async {
    if (!await legacy.exists()) return;
    final legacyDirectory = WorkspaceDirectory.openRoot(legacy.parent.path);
    late dynamic parsed;
    try {
      final input = legacyDirectory.file(legacy.uri.pathSegments.last);
      try {
        parsed = jsonDecode(utf8.decode(input.readAll(64 * 1024 * 1024)));
      } finally {
        input.close();
      }
    } finally {
      legacyDirectory.close();
    }
    if (parsed is! Map ||
        parsed['schema_version'] != 1 ||
        parsed['items'] is! Map) {
      throw const AgentFailure('invalid_legacy_artifacts');
    }
    // This sidecar is beside the legacy store in app support, outside the
    // guest workspace. A missing destination after success means the user
    // deleted/moved it, not that we should restore the old source again.
    final checkpoint = File('${legacy.path}.migration-v1.json');
    final completed = <String>{};
    if (await checkpoint.exists()) {
      final saved = jsonDecode(await checkpoint.readAsString());
      if (saved is! Map ||
          saved['schema_version'] != 1 ||
          saved['migrated_ids'] is! List ||
          (saved['migrated_ids'] as List).any((id) => id is! String)) {
        throw const AgentFailure('invalid_legacy_migration_checkpoint');
      }
      completed.addAll((saved['migrated_ids'] as List).cast<String>());
    }
    for (final entry in (parsed['items'] as Map).entries) {
      final id = entry.key;
      if (id is! String ||
          !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id) ||
          entry.value is! Map ||
          entry.value['html'] is! String) {
        throw const AgentFailure('invalid_legacy_artifact');
      }
      if (completed.contains(id)) continue;
      final path = 'artifacts/$id/index.html';
      await resolve(path);
      _at(path, (directory, name) {
        if (directory.exists(name!)) return;
        final bytes = utf8.encode(entry.value['html'] as String);
        directory.atomicWrite(name, bytes, onlyIfMissing: true);
      }, create: true);
      completed.add(id);
      final metadata = WorkspaceDirectory.openRoot(legacy.parent.path);
      try {
        metadata.atomicWrite(
          checkpoint.uri.pathSegments.last,
          utf8.encode(
            jsonEncode({
              'schema_version': 1,
              'migrated_ids': completed.toList(),
            }),
          ),
        );
      } finally {
        metadata.close();
      }
    }
  });

  String previewPath(String pathOrUrl) {
    final uri = Uri.tryParse(pathOrUrl);
    if (uri?.scheme == 'nova-file' &&
        uri!.host.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment) {
      final decoded = Uri.decodeComponent(uri.path);
      if (Uri.decodeComponent(
        // Preserve raw escapes/dot segments while encoding Unicode.
        Uri.encodeFull(pathOrUrl).replaceAll('%25', '%'),
      ).split('/').any((p) => p == '..' || p == '.')) {
        throw const AgentFailure('invalid_preview_url');
      }
      return normalize(decoded);
    }
    if (uri?.scheme == 'nova-artifact' &&
        uri!.path.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment) {
      pathOrUrl = uri.host;
    } else if (uri?.hasScheme == true) {
      throw const AgentFailure('invalid_preview_url');
    }
    if (RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(pathOrUrl)) {
      return '/workspace/artifacts/$pathOrUrl/index.html';
    }
    if (pathOrUrl.split('/').any((p) => p == '..' || p == '.')) {
      throw const AgentFailure('invalid_preview_url');
    }
    return normalize(pathOrUrl);
  }

  Future<String> _browserSource(String path, int maxBytes) async {
    await resolve(path);
    return _at(path, (directory, name) {
      if (name == null) throw const AgentFailure('not_regular_file');
      final input = directory.file(name);
      try {
        if (input.length > maxBytes) {
          throw const AgentFailure('browser_file_too_large');
        }
        return utf8.decode(input.readAll(maxBytes));
      } finally {
        input.close();
      }
    });
  }

  /// The exact HTML [openPreview] would show.
  Future<String> previewSource(String pathOrUrl) =>
      _browserSource(previewPath(pathOrUrl), htmlBytes);

  int _inspections = 0;
  Completer<void>? _inspectionsDone;

  /// Completes once no Agent browser check is running, so thumbnail rendering
  /// can stay out of its way.
  Future<void> get inspectionsIdle => _inspections == 0
      ? Future.value()
      : (_inspectionsDone ??= Completer<void>()).future;

  Future<Map<String, dynamic>> inspectFiles(
    String path,
    String scriptPath,
  ) async {
    if (inspect == null) throw const AgentFailure('browser_unavailable');
    final html = await _browserSource(path, htmlBytes);
    final script = await _browserSource(scriptPath, 8000);
    final Map<String, dynamic> result;
    _inspections++;
    try {
      result = await inspect!(
        html,
        script,
      ).timeout(const Duration(seconds: 20));
    } finally {
      if (--_inspections == 0) {
        _inspectionsDone?.complete();
        _inspectionsDone = null;
      }
    }
    if (utf8.encode(jsonEncode(result)).length > 32768) {
      throw const AgentFailure('browser_result_too_large');
    }
    return {'path': normalize(path), ...result};
  }

  Future<void> openPreview(String pathOrUrl) async {
    if (present == null) throw const AgentFailure('browser_unavailable');
    final path = previewPath(pathOrUrl);
    final html = await _browserSource(path, htmlBytes);
    await present!(path.split('/').last, html);
  }
}
