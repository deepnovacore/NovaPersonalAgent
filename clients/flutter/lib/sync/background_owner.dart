// S7 (D13, D26): which device of a synced Space does background work.
//
// Memory extraction moves after the owner has been away about half an hour;
// everything else (diary, schedules, news, profile) only after about two
// days. "auto" prefers a desktop, the device most likely to stay on; without
// one, a phone seen within that time. Only a device that has just heard from
// the hub decides anything new: an offline phone never takes work over.

enum BackgroundWork { extraction, all }

typedef SeenDevice = ({int at, String? kind});

const extractionTakeover = Duration(minutes: 30);
const fullTakeover = Duration(days: 2);

Duration takeoverAfter(BackgroundWork work) =>
    work == BackgroundWork.extraction ? extractionTakeover : fullTakeover;

/// The owner of [work] among [members], from when each was last [seen] by
/// the hub. [preference] is 'auto' or a device id. Null when nobody qualifies.
String? backgroundOwner({
  required Iterable<String> members,
  required Map<String, SeenDevice> seen,
  required String preference,
  required DateTime now,
  required BackgroundWork work,
  Set<String> extractionOff = const {},
}) {
  final limit = takeoverAfter(work).inMilliseconds;
  // A device without memory models cannot extract: it never owns
  // extraction, even when chosen (its `device.<id>` says so).
  final list = [
    for (final d in members)
      if (work != BackgroundWork.extraction || !extractionOff.contains(d)) d,
  ];
  bool fresh(String d) =>
      seen[d] != null && now.millisecondsSinceEpoch - seen[d]!.at <= limit;
  if (list.contains(preference) && fresh(preference)) return preference;
  final candidates = list.where(fresh).toList()..sort();
  if (candidates.isEmpty) return null;
  // Every device computes the same answer from the same hub data: the
  // lowest id among recently seen desktops, else among the rest.
  return candidates.firstWhere(
    (d) => seen[d]!.kind == 'desktop',
    orElse: () => candidates.first,
  );
}

/// What the running app may do in the background, set by the Space's
/// `LifeHost`. Unsynced Spaces allow everything.
abstract final class BackgroundGate {
  static bool Function(BackgroundWork work) allows = _always;
  static bool _always(BackgroundWork _) => true;

  /// Whether this Space is synced with other members: scheduled runs then
  /// go by the `work` log's claims (15 §3.2).
  static bool Function() shared = _never;
  static bool _never() => false;

  /// Whether the owner of background work is another member that pulls
  /// Feishu itself (space-source-sync §2.2).
  static bool Function() feishuElsewhere = _never;
  static void reset() {
    allows = _always;
    shared = _never;
    feishuElsewhere = _never;
  }
}
