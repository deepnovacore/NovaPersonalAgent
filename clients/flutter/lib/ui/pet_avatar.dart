import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../persona/persona.dart';
import '../space/space_identity.dart';
import '../space/space_storage.dart';
import 'theme.dart';

/// Approved public character media, kept byte-identical to the reviewed copy:
/// the animated Nova's first frame, for native views and image bytes.
const petAvatarAsset = 'assets/pets/nova.png';

/// The same Nova's idle loop, shown wherever the default avatar is drawn.
const petAvatarAnimatedAsset = 'assets/pets/nova.webp';

/// Preference key holding `{"mode":"default"|"custom","path":...}` as JSON.
const petAvatarPreferenceKey = 'nova.petAvatar';

/// Largest accepted gallery file; larger images are rejected before decode.
const petAvatarMaxInputBytes = 8 * 1024 * 1024;

/// Longest edge of the PNG written to the app-support directory.
const petAvatarMaxDimension = 512;

/// An animated WebP or GIF within these bounds is kept as it is, so the
/// avatar moves; anything larger is flattened to its first frame like a photo.
/// The byte limit matches the runtime's persona avatar limit.
const petAvatarMaxAnimatedBytes = 1500000;
const petAvatarMaxAnimatedDimension = 1024;

/// Versioned prefix written under the application-support directory. A new
/// file name makes Flutter's FileImage cache see a new provider identity.
const petAvatarFilePrefix = 'pet-avatar-';

/// A portrait replaced by [PetAvatarStore.installImage] while its undo is
/// open. Never the current avatar of any Space, so leftovers from a closed
/// app are removed on the next load.
const petAvatarUndoPrefix = 'pet-avatar-undo-';

/// What [PetAvatarStore.installImage] or [PetAvatarStore.installDefault] put
/// in place and what it set aside: [installed] is null for the default
/// avatar, [kept] is the replaced file, or null when the default was showing.
typedef PetAvatarUndo = ({String? installed, String? kept});

/// Legacy fixed name from before versioned writes; still cleaned up on reset.
const petAvatarLegacyFileName = 'pet-avatar.png';

/// Raised when a picked image cannot be decoded, resized or encoded.
class PetAvatarFailure implements Exception {
  const PetAvatarFailure(this.code);
  final String code;
  @override
  String toString() => 'PetAvatarFailure($code)';
}

/// Decodes [bytes] and returns a PNG whose longest edge is at most
/// [petAvatarMaxDimension]. Images already within the bound are not upscaled.
///
/// The image is decoded directly at the target size so an oversized gallery
/// photo never occupies its full decoded memory footprint.
Future<Uint8List> scalePetAvatarPng(Uint8List bytes) async {
  if (bytes.isEmpty) throw const PetAvatarFailure('image_decode_failed');
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
  } catch (_) {
    descriptor?.dispose();
    buffer?.dispose();
    throw const PetAvatarFailure('image_decode_failed');
  }
  final width = descriptor.width, height = descriptor.height;
  descriptor.dispose();
  buffer.dispose();
  if (width <= 0 || height <= 0) {
    throw const PetAvatarFailure('image_decode_failed');
  }
  final longest = math.max(width, height);
  final scale = longest > petAvatarMaxDimension
      ? petAvatarMaxDimension / longest
      : 1.0;
  final targetWidth = math.max(1, (width * scale).round());
  final targetHeight = math.max(1, (height * scale).round());
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = scale < 1.0
        ? await ui.instantiateImageCodec(
            bytes,
            targetWidth: targetWidth,
            targetHeight: targetHeight,
          )
        : await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw const PetAvatarFailure('image_encode_failed');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } on PetAvatarFailure {
    rethrow;
  } catch (_) {
    throw const PetAvatarFailure('image_decode_failed');
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

/// The file extension of an animated WebP or GIF within the animated
/// bounds, or null when [bytes] should be flattened to a still PNG.
Future<String?> petAvatarAnimatedExtension(Uint8List bytes) async {
  if (bytes.length > petAvatarMaxAnimatedBytes || bytes.length < 12) {
    return null;
  }
  final String ext;
  if (ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'GIF8') {
    ext = 'gif';
  } else if (ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
      ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
    ext = 'webp';
  } else {
    return null;
  }
  ui.Codec? codec;
  ui.Image? image;
  try {
    codec = await ui.instantiateImageCodec(bytes);
    if (codec.frameCount < 2) return null;
    image = (await codec.getNextFrame()).image;
    final longest = math.max(image.width, image.height);
    return longest > 0 && longest <= petAvatarMaxAnimatedDimension ? ext : null;
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
  }
}

/// Whether the file at [path] is byte for byte a built-in preset's
/// portrait, as earlier versions installed them.
Future<bool> isPetAvatarPresetCopy(String path, {AssetBundle? bundle}) async {
  final file = File(path);
  final length = await file.length();
  Uint8List? bytes;
  for (final preset in publicPersonaPresets) {
    final ByteData data;
    try {
      data = await (bundle ?? rootBundle).load(preset.avatar);
    } catch (_) {
      continue;
    }
    if (data.lengthInBytes != length) continue;
    bytes ??= await file.readAsBytes();
    final asset = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    if (listEquals(bytes, asset)) return true;
  }
  return false;
}

String _extensionOf(String path) {
  final name = path.split(Platform.pathSeparator).last;
  final dot = name.lastIndexOf('.');
  return dot < 0 ? 'png' : name.substring(dot + 1);
}

/// Owns the selected pet avatar, persisted locally as JSON in
/// [shared_preferences] and as a resized PNG in the application-support
/// directory. Nothing leaves this device.
class PetAvatarStore extends ChangeNotifier {
  /// [space] keeps its own portrait (in its directory, under its own
  /// preference key); without one the store uses the legacy shared slot.
  /// [persona] is the user's own assistant: while no portrait is installed,
  /// its preset's portrait shows instead of Nova's. An experience Space
  /// passes none, so it never shows the user's assistant.
  factory PetAvatarStore({
    SpaceRecord? space,
    PersonaStore? persona,
    Future<Directory> Function()? supportDirectory,
    Future<Uint8List?> Function()? pickImage,
    Future<bool> Function(String value)? writePreference,
  }) => PetAvatarStore._(
    space,
    persona,
    supportDirectory ??
        (space == null
            ? getApplicationSupportDirectory
            : () => SpaceStorage.directory(space: space)),
    pickImage,
    writePreference,
  );

  PetAvatarStore._(
    this._space,
    this._persona,
    this._supportDirectory,
    this._pickImage,
    this._writePreference,
  ) {
    _open.add(this);
    _defaultAsset = _presetAsset();
    _assistantName = _persona?.persona.name;
    _persona?.addListener(_personaChanged);
  }

  final SpaceRecord? _space;
  final PersonaStore? _persona;
  late String _defaultAsset;

  /// The bundled portrait shown while no custom one is installed: the
  /// user's preset's, so a just-chosen assistant never shows as Nova while
  /// its portrait is still being installed (or if installing it failed).
  String get defaultAsset => _defaultAsset;

  String _presetAsset() {
    final id = _persona?.persona.preset;
    for (final preset in publicPersonaPresets) {
      if (preset.id == id) return preset.avatar;
    }
    return petAvatarAnimatedAsset;
  }

  /// The assistant's name as stored, for what a screen reader says; null
  /// without the user's own assistant.
  String? get assistantName => _assistantName;
  String? _assistantName;

  void _personaChanged() {
    final next = _presetAsset();
    final name = _persona?.persona.name;
    if (next == _defaultAsset && name == _assistantName) return;
    _defaultAsset = next;
    _assistantName = name;
    _notify();
  }

  String get _key => spaceIdentityKey(petAvatarPreferenceKey, _space);

  /// Every open store, so a portrait written by one shows in the others
  /// for the same Space at once.
  static final _open = <PetAvatarStore>{};

  final Future<Directory> Function() _supportDirectory;
  final Future<Uint8List?> Function()? _pickImage;
  final Future<bool> Function(String value)? _writePreference;

  bool _loaded = false, _busy = false, _disposed = false;

  /// Files set aside by [installImage] for [restore].
  final _kept = <String>{};
  String? _customPath, _error;
  int _revision = 0;

  /// Whether the persisted value has been read.
  bool get loaded => _loaded;

  /// Whether a pick/resize/write is in progress.
  bool get busy => _busy;

  /// Absolute path of the resized custom PNG, or null for the default avatar.
  String? get customPath => _customPath;

  /// Last failure code (`image_too_large`, `image_decode_failed`, ...).
  String? get error => _error;

  bool get hasCustom => _customPath != null;

  String get mode => hasCustom ? 'custom' : 'default';

  void _notify() {
    _checkedPath = null;
    if (!_disposed) notifyListeners();
  }

  String? _checkedPath;
  bool _checkedExists = false;

  /// Whether the custom file is there, looked up once per change instead of
  /// on every build of every avatar.
  bool get customFileExists {
    final path = _customPath;
    if (path == null) return false;
    if (path != _checkedPath) {
      _checkedPath = path;
      _checkedExists = File(path).existsSync();
    }
    return _checkedExists;
  }

  /// Reads the persisted value. Malformed JSON, unknown modes, missing paths
  /// and missing files all fall back to the default avatar.
  Future<void> load() async {
    if (_loaded || _disposed) return;
    final revision = _revision;
    String? path;
    String? removed;
    try {
      await migrateIdentityToSpace(_space);
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(_key);
      if (raw != null && raw.isNotEmpty) {
        path = await _pathFromPreferences(preferences, raw);
      }
      // Earlier versions copied a built-in preset's portrait into the Space;
      // such a copy is no portrait of the user's own, so the current
      // preset's shows instead of a stale one.
      if (path != null && await isPetAvatarPresetCopy(path)) {
        // A portrait the user picked while the copy was being checked is
        // theirs: nothing is removed out from under it. A newer pick arrives through _share (the revision moves); another
        // store cleaning the same copy just leaves nothing to show here.
        if (_disposed || revision != _revision) return;
        if (preferences.getString(_key) != raw) {
          path = null;
        } else {
          await preferences.remove(_key);
          await _deleteAvatarFile(path);
          removed = path;
          path = null;
        }
      }
    } catch (_) {
      path = null;
    }
    if (_disposed || revision != _revision) return;
    _customPath = path;
    _loaded = true;
    _notify();
    // Other open stores of this Space that still show the removed copy drop it;
    // one that has picked a new portrait meanwhile keeps it.
    if (removed != null) {
      for (final other in _open.toList()) {
        if (identical(other, this) ||
            other._space?.id != _space?.id ||
            other._customPath != removed) {
          continue;
        }
        other._revision++;
        other._customPath = null;
        other._notify();
      }
    }
    unawaited(_pruneUndo());
  }

  /// Removes portraits set aside for an undo that a closed app never used.
  /// Every open store of this Space shares the folder, so what any of them
  /// can still restore or shows stays.
  Future<void> _pruneUndo() async {
    try {
      final directory = await _supportDirectory();
      if (!await directory.exists()) return;
      // Asked per file, at the moment of deleting: a store may set a
      // portrait aside while the folder is being listed.
      bool held(String path) => _open.any(
        (store) =>
            (identical(store, this) || store._space?.id == _space?.id) &&
            (store._kept.contains(path) || store._customPath == path),
      );
      await for (final entry in directory.list()) {
        final name = entry.path.split(Platform.pathSeparator).last;
        if (entry is File &&
            name.startsWith(petAvatarUndoPrefix) &&
            !held(entry.path)) {
          await _deleteAvatarFile(entry.path);
        }
      }
    } catch (_) {
      // Leftovers are harmless; the next load tries again.
    }
  }

  Future<String?> _pathFromPreferences(
    SharedPreferences preferences,
    String raw,
  ) async {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      await preferences.remove(_key);
      return null;
    }
    if (decoded is! Map) {
      await preferences.remove(_key);
      return null;
    }
    final mode = decoded['mode'];
    if (mode == 'default') return null;
    final path = decoded['path'];
    if (mode != 'custom' || path is! String || path.trim().isEmpty) {
      await preferences.remove(_key);
      return null;
    }
    final file = File(path);
    if (!await file.exists() || await file.length() == 0) {
      // Only the value that was read: one saved during the check stays.
      if (preferences.getString(_key) == raw) await preferences.remove(_key);
      return null;
    }
    return path;
  }

  /// Persists the selected mode/path and reports whether the write succeeded.
  /// Callers must not delete the previous file until this returns true, or a
  /// restart would point preferences at a deleted image.
  Future<bool> _persist() async {
    final value = jsonEncode({'mode': mode, 'path': _customPath});
    final write = _writePreference;
    if (write != null) {
      try {
        return await write(value);
      } catch (_) {
        return false;
      }
    }
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = await preferences.setString(_key, value);
      if (saved) _share();
      return saved;
    } catch (_) {
      return false;
    }
  }

  /// Shows what this store just saved in the other open stores of its Space.
  void _share() {
    for (final other in _open.toList()) {
      if (identical(other, this) || other._space?.id != _space?.id) continue;
      other._revision++;
      other._customPath = _customPath;
      other._loaded = true;
      other._notify();
    }
  }

  /// Opens the photo library, validates, resizes and installs the picked image.
  ///
  /// Returns true only when a new avatar was written. Cancelling the picker
  /// returns false without an error; failures set [error].
  Future<bool> pickCustomImage() => _install(_pickImage ?? _pickFromGallery);

  /// Installs [bytes] (e.g. a shared persona's portrait) like a picked image,
  /// setting the replaced file aside for [restore] until [discard]. Null on
  /// failure.
  Future<PetAvatarUndo?> installImage(Uint8List bytes) async {
    PetAvatarUndo? undo;
    await _install(() async => bytes, keep: (value) => undo = value);
    return undo;
  }

  /// Shows the default avatar, setting the custom file aside for [restore]
  /// until [discard]. Null on failure.
  Future<PetAvatarUndo?> installDefault() async {
    // Not read yet, the portrait to set aside is not known.
    if (!_loaded) await load();
    if (_busy || _disposed) return null;
    final previous = _customPath;
    if (previous == null) return (installed: null, kept: null);
    _busy = true;
    _error = null;
    _notify();
    try {
      // Before anything is changed: a directory error must not leave the
      // default persisted while reporting failure.
      final directory = await _supportDirectory();
      _customPath = null;
      // Before the write: a load reading the old value meanwhile must not
      // put it back over this one.
      _revision++;
      if (!await _persist()) {
        _customPath = previous;
        _revision++;
        _error = 'image_failed';
        await _persist();
        return null;
      }
      _loaded = true;
      final kept = await _setAside(previous, directory);
      return (installed: null, kept: kept);
    } catch (_) {
      _error = 'image_failed';
      return null;
    } finally {
      _busy = false;
      _notify();
    }
  }

  Future<bool> _install(
    Future<Uint8List?> Function() read, {
    void Function(PetAvatarUndo undo)? keep,
  }) async {
    if (_busy || _disposed) return false;
    // The stored portrait must be known first: it is the one a failed save goes back to.
    if (!_loaded) await load();
    if (_busy || _disposed) return false;
    _busy = true;
    _error = null;
    _notify();
    try {
      final bytes = await read();
      if (bytes == null) return false;
      if (bytes.length > petAvatarMaxInputBytes) {
        _error = 'image_too_large';
        return false;
      }
      // An animated portrait is kept byte for byte; everything else becomes
      // a bounded still PNG.
      final animated = await petAvatarAnimatedExtension(bytes);
      final png = animated == null ? await scalePetAvatarPng(bytes) : bytes;
      final directory = await _supportDirectory();
      await directory.create(recursive: true);
      // Write a brand-new versioned file first: a failed write never truncates
      // the current avatar, and a successful one gives FileImage a new identity.
      final next = File(
        '${directory.path}${Platform.pathSeparator}$petAvatarFilePrefix${DateTime.now().microsecondsSinceEpoch}.${animated ?? 'png'}',
      );
      try {
        await next.writeAsBytes(png, flush: true);
      } catch (_) {
        try {
          await next.delete();
        } catch (_) {
          // A partial file is best-effort cleanup; the old avatar is untouched.
        }
        rethrow;
      }
      final previous = _customPath;
      _customPath = next.path;
      // Before the write: a load reading the old value meanwhile must not
      // put it back over this one.
      _revision++;
      final saved = await _persist();
      if (!saved) {
        _customPath = previous;
        _revision++;
        _error = 'image_failed';
        // A failed platform write may still change the preference cache.
        if (await _persist()) await _deleteAvatarFile(next.path);
        return false;
      }
      _loaded = true;
      String? kept;
      if (previous != null && previous != next.path) {
        if (keep != null) {
          kept = await _setAside(previous, directory);
        } else {
          await _deleteAvatarFile(previous);
        }
      }
      keep?.call((installed: next.path, kept: kept));
      return true;
    } on PetAvatarFailure catch (failure) {
      _error = failure.code;
      return false;
    } catch (_) {
      _error = 'image_failed';
      return false;
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// Moves [path] under the undo prefix. Only a file this store wrote in
  /// its own directory is moved; anything else, or a file that won't move,
  /// stays where it is.
  Future<String> _setAside(String path, Directory directory) async {
    var kept = path;
    final name = path.split(Platform.pathSeparator).last;
    final owned =
        File(path).parent.absolute.path == directory.absolute.path &&
        name.startsWith(petAvatarFilePrefix) &&
        !name.startsWith(petAvatarUndoPrefix);
    if (!owned) {
      _kept.add(kept);
      return kept;
    }
    // Claimed before the file appears, so another store's tidy that lists
    // the folder meanwhile never takes it for a leftover.
    final target =
        '${directory.path}${Platform.pathSeparator}$petAvatarUndoPrefix${DateTime.now().microsecondsSinceEpoch}.${_extensionOf(path)}';
    _kept.add(target);
    try {
      kept = (await File(path).rename(target)).path;
    } catch (_) {
      _kept.remove(target);
    }
    _kept.add(kept);
    return kept;
  }

  /// Puts back what [undo] replaced, only while its portrait is still the
  /// one showing. The restored file gets a fresh name, so it never carries
  /// the undo prefix as a current avatar.
  Future<bool> restore(PetAvatarUndo undo) async {
    if (_busy || _disposed || _customPath != undo.installed) return false;
    final kept = undo.kept;
    // Held from here on: the check below awaits, and no other change may slip
    // in between it and the swap.
    _busy = true;
    try {
      if (kept != null &&
          (!_kept.contains(kept) || !await File(kept).exists())) {
        return false;
      }
      String? path = kept;
      final name = kept?.split(Platform.pathSeparator).last ?? '';
      if (kept != null && name.startsWith(petAvatarUndoPrefix)) {
        final directory = await _supportDirectory();
        path = (await File(kept).rename(
          '${directory.path}${Platform.pathSeparator}$petAvatarFilePrefix${DateTime.now().microsecondsSinceEpoch}.${_extensionOf(kept)}',
        )).path;
        _kept.remove(kept);
      }
      _customPath = path;
      _error = null;
      // Before the write, as in [resetToDefault].
      _revision++;
      if (!await _persist()) {
        _customPath = undo.installed;
        _revision++;
        _error = 'image_failed';
        if (path != null && path == kept) {
          // A file that was never renamed (a legacy portrait): still held.
          _kept.add(path);
        } else if (path != null) {
          // Both names held while the file moves back, so no tidy of another
          // store takes either for a leftover.
          _kept
            ..add(path)
            ..add(kept!);
          try {
            await File(path).rename(kept);
            _kept.remove(path);
          } catch (_) {
            _kept.remove(kept);
          }
        }
        return false;
      }
      if (kept != null) _kept.remove(kept);
      _loaded = true;
      if (undo.installed case final installed?) {
        await _deleteAvatarFile(installed);
      }
      return true;
    } catch (_) {
      _error = 'image_failed';
      return false;
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// Gives up the chance to undo [undo]: its set-aside file goes.
  Future<void> discard(PetAvatarUndo undo) async {
    final kept = undo.kept;
    if (kept == null || !_kept.remove(kept) || kept == _customPath) return;
    await _deleteAvatarFile(kept);
  }

  Future<Uint8List?> _pickFromGallery() async {
    final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (picked == null) return null;
    if (await picked.length() > petAvatarMaxInputBytes) {
      throw const PetAvatarFailure('image_too_large');
    }
    return picked.readAsBytes();
  }

  /// Restores the default avatar and deletes the resized custom PNG only after
  /// the default preference is durably saved.
  Future<void> resetToDefault() async {
    if (_disposed) return;
    final previous = _customPath;
    _customPath = null;
    _error = null;
    _revision++;
    _notify();
    final saved = await _persist();
    if (!saved) {
      _customPath = previous;
      await _persist();
      _error = 'image_failed';
      _revision++;
      _notify();
      return;
    }
    if (previous != null) await _deleteAvatarFile(previous);
  }

  /// Deletes only files this store owns, never an arbitrary persisted path.
  Future<void> _deleteAvatarFile(String path) async {
    final name = path.split(Platform.pathSeparator).last;
    if (!name.startsWith(petAvatarFilePrefix) &&
        name != petAvatarLegacyFileName) {
      return;
    }
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // The file may already be gone or on read-only storage.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _open.remove(this);
    _persona?.removeListener(_personaChanged);
    for (final path in _kept) {
      if (path != _customPath) unawaited(_deleteAvatarFile(path));
    }
    _kept.clear();
    super.dispose();
  }
}

/// Smallest [PetAvatar] size that plays an animated portrait; smaller ones,
/// and every size under reduced motion, hold the first frame.
const petAvatarAnimatedMinSize = 52.0;

/// Renders the configured pet avatar at a fixed [size], falling back to the
/// approved default asset when no custom file exists or the file is corrupt.
class PetAvatar extends StatelessWidget {
  const PetAvatar({
    super.key,
    required this.store,
    this.size = 64,
    this.borderRadius,
  });

  final PetAvatarStore store;
  final double size;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      // Decode only as many pixels as the square is painted at.
      final decodeWidth = math.max(
        1,
        (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
      );
      final fallback = _defaultImage(decodeWidth);
      final path = store.customPath;
      final Widget image;
      // A missing file falls back immediately; a corrupt file fails inside
      // Image.file and uses the same error builder.
      if (path != null && store.customFileExists) {
        // Image itself pauses on the first frame under reduced motion.
        image = TickerMode(
          enabled: size >= petAvatarAnimatedMinSize,
          child: Image.file(
            File(path),
            width: size,
            height: size,
            fit: BoxFit.cover,
            cacheWidth: decodeWidth,
            gaplessPlayback: true,
            filterQuality: FilterQuality.medium,
            errorBuilder: (_, _, _) => fallback,
          ),
        );
      } else {
        image = fallback;
      }
      final clipped = ClipRRect(
        borderRadius: borderRadius ?? BorderRadius.circular(size * .28),
        child: SizedBox.square(dimension: size, child: image),
      );
      return Semantics(
        image: true,
        label: assistantNameIn(
          store.assistantName ?? defaultAssistantName,
          Localizations.maybeLocaleOf(context)?.languageCode ?? 'en',
        ),
        // A looping portrait repaints every frame; keep that to its own layer.
        child: size >= petAvatarAnimatedMinSize
            ? RepaintBoundary(child: clipped)
            : clipped,
      );
    },
  );

  Widget _defaultImage(int decodeWidth) => TickerMode(
    enabled: size >= petAvatarAnimatedMinSize,
    child: _defaultLoop(decodeWidth),
  );

  Widget _defaultLoop(int decodeWidth) => Image.asset(
    store.defaultAsset,
    width: size,
    height: size,
    fit: BoxFit.cover,
    cacheWidth: decodeWidth,
    filterQuality: FilterQuality.medium,
    errorBuilder: (_, _, _) => ColoredBox(
      color: Nova.cell,
      child: Center(
        child: Icon(
          LucideIcons.userRound,
          size: size * .55,
          color: Nova.tertiary,
        ),
      ),
    ),
  );
}
