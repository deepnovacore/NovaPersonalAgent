import 'dart:async';

import 'package:flutter/foundation.dart';

import 'device_usage.dart';
import 'usage_ledger.dart';
import 'usage_record.dart';

/// Another Space member's published usage, or null when it publishes none
/// (an older version): shown as "not recording usage".
class PeerUsage {
  const PeerUsage({required this.device, required this.name, this.usage});
  final String device, name;
  final DeviceUsage? usage;
}

/// What the other members of the Space published, for the usage page.
/// Empty without a Space; the page then shows this device alone.
class UsageShare {
  UsageShare._();

  /// A share apart from [instance], for tests.
  @visibleForTesting
  UsageShare.detached();
  static final instance = UsageShare._();

  final revision = ValueNotifier(0);
  List<PeerUsage> _peers = const [];

  List<PeerUsage> get peers => _peers;

  /// Called by the settings log after every round; [names] by device id.
  void adopt({
    required String? self,
    required Map<String, String> names,
    required Map<String, DeviceUsage> usage,
  }) {
    try {
      final next = [
        for (final e in names.entries)
          if (e.key != self)
            PeerUsage(device: e.key, name: e.value, usage: usage[e.key]),
      ]..sort((a, b) => a.name.compareTo(b.name));
      if (_same(next, _peers)) return;
      _peers = next;
      revision.value++;
    } catch (_) {
      // A broken entry only leaves the merged view as it was.
    }
  }

  void clear() {
    if (_peers.isEmpty) return;
    _peers = const [];
    revision.value++;
  }

  static bool _same(List<PeerUsage> a, List<PeerUsage> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].device != b[i].device ||
          a[i].name != b[i].name ||
          a[i].usage?.updatedAt != b[i].usage?.updatedAt ||
          a[i].usage?.content != b[i].usage?.content) {
        return false;
      }
    }
    return true;
  }
}

/// Publishes this device's monthly totals to the settings log: when the
/// ledger changes, only if the totals did, and at most once per
/// [interval]. Every failure only skips a publish.
class UsagePublisher {
  UsagePublisher({
    required this.publish,
    required this.published,
    bool Function()? delivered,
    UsageLedger? ledger,
    DateTime Function()? now,
    this.interval = const Duration(minutes: 30),
    this.settle = const Duration(seconds: 5),
    this.refresh = const Duration(hours: 12),
  }) : _ledger = ledger ?? UsageLedger.instance,
       _now = now ?? DateTime.now,
       _delivered = delivered ?? (() => true);

  /// Hands the totals to the settings log and asks for a round.
  final void Function(DeviceUsage usage) publish;

  /// What the Space holds for this device now, if anything.
  final DeviceUsage? Function() published;

  /// Whether everything handed to the settings log has reached the hub. The
  /// log's state in memory runs ahead of its file, and a file not saved is
  /// lost on a quit; the hub's copy comes back on the next start.
  final bool Function() _delivered;
  final Duration interval, settle, refresh;
  final UsageLedger _ledger;
  final DateTime Function() _now;

  DateTime? _last;

  /// What this process last handed to the settings log: it waits there for
  /// the next round, and a clear must replace it, not only the log.
  DeviceUsage? _handed;

  Timer? _timer;
  bool _running = false, _stopped = false;

  void start() {
    _ledger.revision.addListener(_changed);
    _schedule(Duration.zero);
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    _ledger.revision.removeListener(_changed);
  }

  /// A burst of calls is one check, a few seconds after the last.
  void _changed() => _schedule(settle);

  void _schedule(Duration delay) {
    if (_stopped) return;
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(check()));
  }

  /// Builds the totals and publishes them if they changed and the last
  /// publish is [interval] ago; otherwise checks again when it is.
  @visibleForTesting
  Future<void> check() async {
    // Not open, the ledger reads as empty whatever was recorded.
    if (_running || _stopped || !_ledger.isOpen) return;
    _running = true;
    try {
      final now = _now();
      final space = published();
      // The last write survives a restart in the log itself.
      final last = [_last, space?.updatedAt.toLocal()].nonNulls.fold<DateTime?>(
        null,
        (a, b) => a == null || b.isAfter(a) ? b : a,
      );
      // A clear goes out at once: totals handed over before it must not
      // wait in the log for the next round.
      if (!_ledger.clearPending && last != null && !last.isAfter(now)) {
        final since = now.difference(last);
        if (since < interval) {
          _schedule(interval - since);
          return;
        }
      }
      final oldest = DateTime(
        now.year,
        now.month - (DeviceUsage.maxMonths - 1),
      );
      final months = (await _ledger.months()).where((m) => !m.isBefore(oldest));
      if (_ledger.failed) return;
      final clears = _ledger.clears, cleared = _ledger.clearPending;
      final records = <DateTime, List<UsageRecord>>{};
      final keep = <String, DeviceUsageMonth>{};
      for (var i = 0; i < DeviceUsage.maxMonths; i++) {
        final m = DateTime(now.year, now.month - i);
        final key = DeviceUsageMonth.key(m);
        final read = months.contains(m)
            ? await _ledger.monthRead(m)
            : (records: const <UsageRecord>[], failed: false);
        final shown = space?.month(key);
        // A month the Space shows with calls that this ledger cannot read,
        // or reads as nothing (its file lost), keeps what was shown: only
        // a clear takes totals back to nothing.
        final lost =
            read.failed || !read.records.any((r) => !usageLocalHost(r.host));
        if (lost && !cleared && shown != null && shown.total.calls > 0) {
          keep[key] = shown;
        } else if (read.failed) {
          // Nothing to stand in: publishing would say too little.
          return;
        } else {
          records[m] = read.records;
        }
      }
      // Nothing recorded and nothing shown: nothing to say yet.
      // After a clear, zeros still go out: totals handed over before it
      // (offline, never written) must not reach the Space later.
      if (space == null && !cleared && records.values.every((r) => r.isEmpty)) {
        return;
      }
      final usage = DeviceUsage.build(records, now: now, keep: keep);
      // Unchanged totals go out again twice a day, so this device never
      // looks a day behind while it is online.
      final staged = _handed;
      if (space != null &&
          usage.content == space.content &&
          (staged == null || staged.content == usage.content)) {
        // The log shows the cleared totals, nothing else waits to be sent
        // in their place, and the hub has them: only then is the clear
        // safe from a quit or a lost save.
        if (cleared && _delivered()) await _ledger.clearShared(clears);
        final since = now.difference(space.updatedAt);
        if (!since.isNegative && since < refresh) {
          _schedule(_ledger.clearPending ? interval : refresh - since);
          return;
        }
      }
      publish(usage);
      _handed = usage;
      _last = now;
      // Handed over is not yet written: the mark stays until the log shows
      // these totals, checked once the half hour allows.
      _schedule(cleared ? interval : refresh);
    } catch (_) {
      // Metering is a bystander: try again on the next change.
    } finally {
      _running = false;
    }
  }
}
