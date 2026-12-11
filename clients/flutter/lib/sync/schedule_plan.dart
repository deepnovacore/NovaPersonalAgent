// 15 §3.2–3.3 (T7): which device runs one slot of a synced scheduled task.
// Every device asks the same question of the same facts; the `work` log's
// first `schedule.claim` then picks one winner. Mirrors
// runtime/src/ledger-v2/schedule-plan.ts; shared vectors in
// tests/fixtures/schedules/v1/plan.json.

/// A slot is still run this long after its time.
const scheduleCatchUp = Duration(hours: 2);

/// T7: an unclaimed slot may be taken over this long after its time, if the
/// owner was not seen for as long.
const scheduleTakeover = Duration(minutes: 30);

/// `claim`: write `schedule.claim` now and run once it reads back `won`.
/// `wait`: ask again later. `skip`: not this device's, or already claimed.
/// `missed`: unclaimed past the catch-up window.
enum PlanDecision { claim, wait, skip, missed }

PlanDecision planSlot({
  required String executor,
  required bool enabled,
  required int slot,
  required int now,
  required String self,
  required bool phone,
  required bool foreground,
  required List<String> members,
  required String? owner,
  required int? ownerSeen,
  required bool claimed,
  // Whether this device can read what the task reads: false only for a task
  // that reads connected messages (`knowledge`) on a device that neither
  // holds them nor reaches one that does (board connector-read-1211).
  bool reads = true,
}) {
  if (!enabled || claimed) return PlanDecision.skip;
  if (now < slot) return PlanDecision.wait;
  if (now > slot + scheduleCatchUp.inMilliseconds) return PlanDecision.missed;
  // A phone runs only in the foreground: opening the app is when it catches up.
  PlanDecision run() =>
      phone && !foreground ? PlanDecision.wait : PlanDecision.claim;
  if (executor != 'auto' && members.contains(executor)) {
    return executor == self ? run() : PlanDecision.skip;
  }
  // Not where its messages can be read: wait for a device that can, rather
  // than run without them.
  if (!reads) return PlanDecision.wait;
  if (owner == self) return run();
  final ownerAway =
      owner == null ||
      !members.contains(owner) ||
      ownerSeen == null ||
      now - ownerSeen > scheduleTakeover.inMilliseconds;
  return now >= slot + scheduleTakeover.inMilliseconds && ownerAway
      ? run()
      : PlanDecision.wait;
}
