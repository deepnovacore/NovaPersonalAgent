import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

String newSpaceId() => List.generate(
  24,
  (_) => Random.secure().nextInt(256),
).map((v) => v.toRadixString(16).padLeft(2, '0')).join();

abstract interface class SpacePersistence {
  Future<String?> read();
  Future<void> write(String value);
}

class SpaceSecurePersistence implements SpacePersistence {
  const SpaceSecurePersistence(this.key);
  final String key;
  static const storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );
  @override
  Future<String?> read() => storage.read(key: key);
  @override
  Future<void> write(String value) => storage.write(key: key, value: value);
}

/// `client` is the retired thin-remote mode (phase 2 removed it). It stays
/// only so catalogs written before the upgrade still parse; such a Space is
/// never opened, only offered the upgrade guide.
enum SpaceMode { standalone, client }

@immutable
class SpaceRecord {
  const SpaceRecord({
    required this.id,
    required this.name,
    required this.mode,
    this.remoteSpace,
    this.hostDevice,
    this.hostSigningKey,
    this.relay,
    this.device,
    this.paired = false,
    this.personaId,
    this.experienceSeededAt,
  });
  final String id, name;
  final SpaceMode mode;
  final String? remoteSpace, hostDevice, relay, device;
  final Map<String, dynamic>? hostSigningKey;
  final bool paired;
  final String? personaId;
  final DateTime? experienceSeededAt;
  factory SpaceRecord.fromJson(Map<String, dynamic> value) {
    final id = value['id'] as String;
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,200}$').hasMatch(id)) {
      throw const FormatException('invalid_space_id');
    }
    final persona = value['persona_id'];
    final anchor = DateTime.tryParse(
      value['experience_seeded_at'] as String? ?? '',
    );
    if (persona != null &&
        (persona is! String ||
            !RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(persona) ||
            value['mode'] != 'standalone' ||
            anchor == null)) {
      throw const FormatException('invalid_experience_space');
    }
    return SpaceRecord(
      id: id,
      name: value['name'] as String,
      mode: SpaceMode.values.byName(value['mode'] as String),
      remoteSpace: value['remote_space'] as String?,
      hostDevice: value['host_device'] as String?,
      hostSigningKey: (value['host_signing_key'] as Map?)
          ?.cast<String, dynamic>(),
      relay: value['relay'] as String?,
      device: value['device'] as String?,
      paired: value['paired'] == true,
      personaId: persona as String?,
      experienceSeededAt: anchor,
    );
  }
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'mode': mode.name,
    'remote_space': remoteSpace,
    'host_device': hostDevice,
    'host_signing_key': hostSigningKey,
    'relay': relay,
    'device': device,
    'paired': paired,
    if (personaId != null) 'persona_id': personaId,
    if (experienceSeededAt != null)
      'experience_seeded_at': experienceSeededAt!.toIso8601String(),
  };
}

/// Scope is fixed before any local engine is constructed.
class SpaceStorage {
  static SpaceRecord? active;
  static SpaceRecord? get scope =>
      Zone.current[#novaSpace] as SpaceRecord? ?? active;
  static T runScoped<T>(SpaceRecord? space, T Function() body) =>
      runZoned(body, zoneValues: {#novaSpace: space});
  static bool get allowsLocalRuntime => active?.mode == SpaceMode.standalone;
  static String secureKey(String key) =>
      scope == null ? key : '$key.space.${scope!.id}';
  static Future<Directory> directory({SpaceRecord? space}) async {
    final selected = space ?? scope;
    if (selected != null && defaultTargetPlatform == TargetPlatform.iOS) {
      // Native excludes/protects the containing directory before any Dart file
      // or atomic temporary snapshot can be created. Fail closed if unavailable.
      final path = await const MethodChannel(
        'nova/space_scope',
      ).invokeMethod<String>('prepareSpaceDirectory', {'spaceId': selected.id});
      if (path == null) throw StateError('space_privacy_unavailable');
      return Directory(path);
    }
    final root = await getApplicationSupportDirectory();
    if (selected == null) return root; // Injected legacy unit fixtures only.
    final directory = Directory('${root.path}/spaces/${selected.id}');
    await directory.create(recursive: true);
    return directory;
  }

  static Future<SpaceRecord?> readActive() async {
    final catalog = SpaceCatalog();
    await catalog.open();
    return active = catalog.selected;
  }
}

class SpaceCatalog extends ChangeNotifier {
  SpaceCatalog({SpacePersistence? persistence})
    : persistence = persistence ?? _stored;
  static const _stored = SpaceSecurePersistence('nova.spaces.catalog.v1');
  final SpacePersistence persistence;
  final List<SpaceRecord> spaces = [];
  String? selectedId;
  bool ready = false;
  final List<SpaceRecord> retired = [];

  /// Space ids in the order they were last selected (most recent last).
  final List<String> recent = [];

  List<SpaceRecord> get visibleSpaces => spaces;

  Future<void> _mutations = Future.value();

  Future<T> _serial<T>(Future<T> Function() change) {
    final result = _mutations.then((_) => change());
    _mutations = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<List<SpaceRecord>> removeSpace(String id) => _serial(() async {
    final space = spaces.where((v) => v.id == id).firstOrNull;
    if (space == null) return const [];
    final removed = [space];
    await _commit(
      removed.any((v) => v.id == selectedId) ? null : selectedId,
      nextSpaces: spaces.where((v) => !removed.contains(v)).toList(),
      nextRetired: [...retired, ...removed],
    );
    return removed;
  });

  Future<void>? _opening;
  SpaceRecord? get selected =>
      spaces.where((s) => s.id == selectedId).firstOrNull;
  Future<void> open() {
    if (ready) return Future.value();
    return _opening ??= _load().whenComplete(() => _opening = null);
  }

  static List<SpaceRecord> _records(Object? list) => [
    for (final v in list as List? ?? [])
      SpaceRecord.fromJson(Map<String, dynamic>.from(v as Map)),
  ];

  /// Every saved Space, read without opening a catalog, so
  /// [SpaceStorage.active] is left alone.
  static Future<List<SpaceRecord>> saved() async {
    final raw = await _stored.read();
    return raw == null ? [] : _records((jsonDecode(raw) as Map)['spaces']);
  }

  Future<void> _load() async {
    final raw = await persistence.read();
    if (raw != null) {
      final value = jsonDecode(raw) as Map;
      spaces.addAll(_records(value['spaces']));
      retired.addAll(_records(value['retired']));
      selectedId = value['selected'] as String?;
      final saved = value['recent'];
      if (saved is List) {
        recent.addAll(saved.whereType<String>());
      } else if (selectedId != null) {
        // Catalogs written before `recent` existed.
        recent.add(selectedId!);
      }
    }
    ready = true;
    SpaceStorage.active = selected;
    notifyListeners();
  }

  Future<void> _commit(
    String? selection, {
    List<SpaceRecord>? nextSpaces,
    List<SpaceRecord>? nextRetired,
  }) async {
    final known = {...(nextSpaces ?? spaces).map((s) => s.id)};
    final nextRecent = [
      ...recent.where((id) => id != selection && known.contains(id)),
      ?selection,
    ];
    await persistence.write(
      jsonEncode({
        'v': 1,
        'selected': selection,
        'recent': nextRecent,
        'retired': (nextRetired ?? retired).map((s) => s.toJson()).toList(),
        'spaces': (nextSpaces ?? spaces).map((s) => s.toJson()).toList(),
      }),
    );
    if (nextSpaces != null) {
      spaces
        ..clear()
        ..addAll(nextSpaces);
    }
    if (nextRetired != null) {
      retired
        ..clear()
        ..addAll(nextRetired);
    }
    selectedId = selection;
    recent
      ..clear()
      ..addAll(nextRecent);
    SpaceStorage.active = selected;
    notifyListeners();
  }

  Future<void> add(SpaceRecord space) => _serial(() async {
    if (spaces.any((v) => v.id == space.id)) throw StateError('space_exists');
    await _commit(space.id, nextSpaces: [...spaces, space]);
  });

  Future<void> select(String? id, {bool ignoreMissing = false}) =>
      _serial(() async {
        if (id != null && !spaces.any((s) => s.id == id)) {
          if (ignoreMissing) return;
          throw StateError('unknown_space');
        }
        await _commit(id);
      });
}
