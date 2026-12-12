/// How a ringing call reaches NearSide: the owner taps to hand it over, or NearSide
/// picks it up after [CallAnsweringConfig.waitSeconds] unless the owner stops it.
enum CallAnswerMode {
  ask,
  auto;

  static CallAnswerMode parse(Object? wire) =>
      wire == 'auto' ? CallAnswerMode.auto : CallAnswerMode.ask;
}

/// Which incoming calls NearSide offers to take.
enum CallAnswerScope {
  /// Numbers that are not saved contacts (and the "always" list).
  unknown,

  /// Every call, contacts too.
  all,

  /// Only the numbers on the "always" list.
  listed;

  static CallAnswerScope parse(Object? wire) => values.firstWhere(
    (v) => v.name == wire,
    orElse: () => CallAnswerScope.unknown,
  );
}

/// The owner's choices for NearSide answering incoming calls. By default each call
/// is offered to the owner first; [CallAnswerMode.auto] lets NearSide pick up on
/// its own after a short wait (see CallAnswering.kt).
class CallAnsweringConfig {
  const CallAnsweringConfig({
    this.enabled = false,
    this.keepAlive = false,
    this.always = const [],
    this.never = const [],
    this.note = '',
    this.ownerName = '',
    this.mode = CallAnswerMode.ask,
    this.waitSeconds = 5,
    this.scope = CallAnswerScope.unknown,
    this.greeting = '',
  });
  final bool enabled, keepAlive;
  final CallAnswerMode mode;

  /// Seconds the phone rings for the owner before NearSide picks up (auto only).
  final int waitSeconds;
  final CallAnswerScope scope;

  /// The owner's own opening line; empty uses NearSide's default.
  final String greeting;

  /// Numbers that always ask / never ask, as the owner typed and validated them.
  final List<String> always, never;

  /// Standing instructions for common callers; read by the answering agent.
  final String note, ownerName;

  static const maxNumbers = 100, maxNote = 600, maxName = 40, maxGreeting = 120;
  static const waitChoices = [3, 5, 10];

  CallAnsweringConfig copyWith({
    bool? enabled,
    bool? keepAlive,
    List<String>? always,
    List<String>? never,
    String? note,
    String? ownerName,
    CallAnswerMode? mode,
    int? waitSeconds,
    CallAnswerScope? scope,
    String? greeting,
  }) => CallAnsweringConfig(
    enabled: enabled ?? this.enabled,
    keepAlive: keepAlive ?? this.keepAlive,
    always: always ?? this.always,
    never: never ?? this.never,
    note: note ?? this.note,
    ownerName: ownerName ?? this.ownerName,
    mode: mode ?? this.mode,
    waitSeconds: waitSeconds ?? this.waitSeconds,
    scope: scope ?? this.scope,
    greeting: greeting ?? this.greeting,
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'keepAlive': keepAlive,
    'always': always,
    'never': never,
    'note': note,
    'ownerName': ownerName,
    'mode': mode.name,
    'waitSeconds': waitSeconds,
    'scope': scope.name,
    'greeting': greeting,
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
      mode: CallAnswerMode.parse(json['mode']),
      waitSeconds: waitChoices.contains(json['waitSeconds'])
          ? json['waitSeconds'] as int
          : 5,
      scope: CallAnswerScope.parse(json['scope']),
      greeting: text(json['greeting'], maxGreeting),
    );
  }

  /// What the native side needs; the note, name and greeting stay in Dart.
  Map<String, Object?> toNative() => {
    'enabled': enabled,
    'keepAlive': keepAlive,
    'always': always,
    'never': never,
    'mode': mode.name,
    'waitSeconds': waitSeconds,
    'scope': scope.name,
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
    this.offerNotifications = true,
  });
  final bool enabled, keepAlive, keepAliveRunning, contactsPermission;

  /// The offer notification can reach the owner; without it NearSide never
  /// answers by itself.
  final bool offerNotifications;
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
      offerNotifications: m['offerNotifications'] != false,
    );
  }
}

/// Equal keys mean the same line, as on the native side: separators dropped,
/// and a +86 / 0086 mainland number equals its bare form.
String callNumberKey(String number) {
  final n = number.replaceAll(RegExp(r'[\s\-.()]'), '');
  if (n.startsWith('+86')) return n.substring(3);
  if (n.startsWith('0086')) return n.substring(4);
  return n;
}
