/// The owner's choices for Nova answering incoming calls. Nova never answers
/// by itself: each call is offered to the owner first (see CallController).
class CallAnsweringConfig {
  const CallAnsweringConfig({
    this.enabled = false,
    this.keepAlive = false,
    this.always = const [],
    this.never = const [],
    this.note = '',
    this.ownerName = '',
  });
  final bool enabled, keepAlive;

  /// Numbers that always ask / never ask, as the owner typed and validated them.
  final List<String> always, never;

  /// Standing instructions for common callers; read by the answering agent.
  final String note, ownerName;

  static const maxNumbers = 100, maxNote = 600, maxName = 40;

  CallAnsweringConfig copyWith({
    bool? enabled,
    bool? keepAlive,
    List<String>? always,
    List<String>? never,
    String? note,
    String? ownerName,
  }) => CallAnsweringConfig(
    enabled: enabled ?? this.enabled,
    keepAlive: keepAlive ?? this.keepAlive,
    always: always ?? this.always,
    never: never ?? this.never,
    note: note ?? this.note,
    ownerName: ownerName ?? this.ownerName,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'keepAlive': keepAlive,
    'always': always,
    'never': never,
    'note': note,
    'ownerName': ownerName,
  };

  /// Tolerates anything: missing or wrongly typed fields fall back to defaults.
  factory CallAnsweringConfig.fromJson(Object? json) {
    if (json is! Map) return const CallAnsweringConfig();
    List<String> numbers(Object? v) {
      if (v is! List) return const [];
      final out = <String>[];
      for (final item in v) {
        if (item is! String) continue;
        final n = item.trim();
        if (n.isEmpty || n.length > 40 || out.contains(n)) continue;
        out.add(n);
        if (out.length == maxNumbers) break;
      }
      return List.unmodifiable(out);
    }

    String text(Object? v, int max) {
      if (v is! String) return '';
      final t = v.trim();
      return t.length > max ? t.substring(0, max) : t;
    }

    return CallAnsweringConfig(
      enabled: json['enabled'] == true,
      keepAlive: json['keepAlive'] == true,
      always: numbers(json['always']),
      never: numbers(json['never']),
      note: text(json['note'], maxNote),
      ownerName: text(json['ownerName'], maxName),
    );
  }

  /// What the native side needs; the note and name stay in Dart.
  Map<String, Object?> toNative() => {
    'enabled': enabled,
    'keepAlive': keepAlive,
    'always': always,
    'never': never,
  };
}

class CallAnsweringStatus {
  const CallAnsweringStatus({
    this.enabled = false,
    this.keepAlive = false,
    this.keepAliveRunning = false,
    this.contactsPermission = false,
    this.always = const [],
    this.never = const [],
  });
  final bool enabled, keepAlive, keepAliveRunning, contactsPermission;
  final List<String> always, never;

  factory CallAnsweringStatus.fromMap(Map<String, Object?> m) {
    List<String> strings(Object? v) => v is List
        ? [
            for (final e in v)
              if (e is String) e,
          ]
        : const [];
    return CallAnsweringStatus(
      enabled: m['enabled'] == true,
      keepAlive: m['keepAlive'] == true,
      keepAliveRunning: m['keepAliveRunning'] == true,
      contactsPermission: m['contactsPermission'] == true,
      always: strings(m['always']),
      never: strings(m['never']),
    );
  }
}
