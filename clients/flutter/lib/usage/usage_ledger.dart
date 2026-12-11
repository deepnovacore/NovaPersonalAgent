import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'usage_record.dart';

/// The trial service's host: trial calls are never recorded.
const experienceHost = 'api.deepnovacore.com';

/// Whether calls to [endpoint] are kept out of the ledger: the trial service,
/// and anything that is not a network address.
bool usageExcluded(String endpoint) {
  final host = Uri.tryParse(endpoint)?.host ?? '';
  return host.isEmpty || host == experienceHost;
}

/// The host of [endpoint], or empty.
String usageHost(String endpoint) => Uri.tryParse(endpoint)?.host ?? '';

/// Runs [body], dropping anything it throws: metering never reaches the call.
void usageSafely(void Function() body) {
  try {
    body();
  } catch (_) {}
}

/// The phone's own record of paid calls, one JSON line per call in a file per
/// month (`usage/YYYY-MM.jsonl`). Kept on this device only.
///
/// Every public method swallows its failures: a full disk or an unreadable
/// file loses usage lines, never a reply.
class UsageLedger {
  UsageLedger({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static final instance = UsageLedger();

  /// Calls recorded before [open], or while a write is pending, beyond which
  /// new ones are dropped.
  static const maxPending = 500;

  /// Months of detail kept; older files are deleted when the ledger opens.
  static const keepMonths = 12;

  final DateTime Function() _now;
  Directory? _dir;
  final _pending = <UsageRecord>[];
  Future<void> _writing = Future.value();
  bool _flushScheduled = false;

  /// Bumped after each saved batch and on clear, so open pages refresh.
  final revision = ValueNotifier<int>(0);

  /// Set when the files could not be read or written.
  bool failed = false;

  Future<void> open(Directory support) async {
    try {
      final dir = Directory('${support.path}/usage');
      await dir.create(recursive: true);
      _dir = dir;
      await _purge(support);
      _scheduleFlush();
    } catch (_) {
      failed = true;
    }
  }

  void record(UsageRecord record) => usageSafely(() {
    if (_pending.length >= maxPending) return;
    _pending.add(record);
    _scheduleFlush();
  });

  /// At most one drain is waiting or writing; it reschedules itself after
  /// it finishes if calls arrived meanwhile.
  void _scheduleFlush() {
    if (_flushScheduled || _dir == null || _pending.isEmpty) return;
    _flushScheduled = true;
    // One write per burst, after the caller's own work.
    Timer(const Duration(milliseconds: 200), () {
      _writing = _serial(_flush).whenComplete(() {
        _flushScheduled = false;
        _scheduleFlush();
      });
    });
  }

  /// Runs [task] after every earlier write and directory move.
  Future<void> _serial(Future<void> Function() task) =>
      _writing = _writing.then((_) => task()).catchError((Object _) {});

  Future<void> _flush() async {
    final dir = _dir;
    if (dir == null || _pending.isEmpty) return;
    final batch = List.of(_pending);
    _pending.clear();
    final byMonth = <String, StringBuffer>{};
    for (final record in batch) {
      try {
        (byMonth[_monthKey(record.at)] ??= StringBuffer()).writeln(
          jsonEncode(record.toJson()),
        );
      } catch (_) {}
    }
    try {
      for (final entry in byMonth.entries) {
        await File(
          '${dir.path}/${entry.key}.jsonl',
        ).writeAsString(entry.value.toString(), mode: FileMode.append);
      }
      failed = false;
    } catch (_) {
      failed = true;
    }
    revision.value++;
  }

  /// Saves what is pending now; for tests and before export.
  Future<void> settle() => _serial(_flush);

  static String _monthKey(DateTime at) =>
      '${at.year.toString().padLeft(4, '0')}-${at.month.toString().padLeft(2, '0')}';

  /// Months with records, newest first, as the first day of each.
  Future<List<DateTime>> months() async {
    final found = <DateTime>{};
    try {
      final dir = _dir;
      if (dir != null && await dir.exists()) {
        await for (final entity in dir.list()) {
          final match = RegExp(
            r'(\d{4})-(\d{2})\.jsonl$',
          ).firstMatch(entity.path);
          if (match != null) {
            found.add(DateTime(int.parse(match[1]!), int.parse(match[2]!)));
          }
        }
      }
    } catch (_) {
      failed = true;
    }
    for (final record in _pending) {
      found.add(DateTime(record.at.year, record.at.month));
    }
    return found.toList()..sort((a, b) => b.compareTo(a));
  }

  /// Every readable record of [month], oldest first.
  Future<List<UsageRecord>> month(DateTime month) async {
    final key = _monthKey(month);
    final records = <UsageRecord>[];
    try {
      final file = _dir == null ? null : File('${_dir!.path}/$key.jsonl');
      if (file != null && await file.exists()) {
        for (final line in await file.readAsLines()) {
          if (line.isEmpty) continue;
          try {
            final record = UsageRecord.fromJson(jsonDecode(line));
            if (record != null) records.add(record);
          } catch (_) {}
        }
      }
    } catch (_) {
      failed = true;
    }
    records.addAll(_pending.where((r) => _monthKey(r.at) == key));
    return records;
  }

  /// Moves the saved records aside; [undoClear] brings them back until the
  /// next [open] deletes them. Calls not yet saved count as made after the
  /// clear. False when the records could not be moved.
  Future<bool> clear() async {
    var moved = false;
    await _serial(() async {
      moved = await _clear();
    });
    revision.value++;
    return moved;
  }

  Future<bool> _clear() async {
    final dir = _dir;
    if (dir == null) return false;
    try {
      if (await dir.exists()) {
        final trash = Directory('${dir.parent.path}/usage.cleared');
        if (await trash.exists()) await trash.delete(recursive: true);
        await dir.rename(trash.path);
        await dir.create(recursive: true);
      }
      return true;
    } catch (_) {
      failed = true;
      return false;
    }
  }

  Future<void> undoClear() async {
    await _serial(_undoClear);
    revision.value++;
  }

  Future<void> _undoClear() async {
    final dir = _dir;
    try {
      if (dir == null) return;
      final trash = Directory('${dir.parent.path}/usage.cleared');
      if (!await trash.exists()) return;
      // Calls made since the clear stay.
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        final kept = File('${trash.path}/$name');
        await kept.writeAsString(
          await entity.readAsString(),
          mode: FileMode.append,
        );
      }
      await dir.delete(recursive: true);
      await trash.rename(dir.path);
    } catch (_) {
      failed = true;
    }
  }

  Future<void> _purge(Directory support) async {
    final trash = Directory('${support.path}/usage.cleared');
    if (await trash.exists()) await trash.delete(recursive: true);
    final now = _now();
    final oldest = DateTime(now.year, now.month - keepMonths + 1);
    await for (final entity in _dir!.list()) {
      final match = RegExp(r'(\d{4})-(\d{2})\.jsonl$').firstMatch(entity.path);
      if (match == null) continue;
      final month = DateTime(int.parse(match[1]!), int.parse(match[2]!));
      if (month.isBefore(oldest)) await entity.delete();
    }
  }

  /// Every kept record as CSV, oldest first.
  Future<String> exportCsv() async {
    await settle();
    final rows = <String>[
      'time,provider,host,service,model,feature,outcome,source,billing,'
          'input_tokens,output_tokens,cached_tokens,reasoning_tokens,'
          'input_audio_tokens,output_audio_tokens,audio_ms,characters,'
          'reported_cost_usd,duration_ms',
    ];
    String cell(Object? v) {
      final text = v?.toString() ?? '';
      return text.contains(RegExp('[,"\n]'))
          ? '"${text.replaceAll('"', '""')}"'
          : text;
    }

    for (final month in (await months()).reversed) {
      for (final r in await this.month(month)) {
        rows.add(
          [
            r.at.toIso8601String(),
            r.provider,
            r.host,
            r.service.name,
            r.model,
            r.feature.name,
            r.outcome.name,
            r.source.name,
            r.billing.name,
            r.inputTokens,
            r.outputTokens,
            r.cachedTokens,
            r.reasoningTokens,
            r.inputAudioTokens,
            r.outputAudioTokens,
            r.audioMs,
            r.characters,
            r.reportedCostUsd,
            r.durationMs,
          ].map(cell).join(','),
        );
      }
    }
    return '${rows.join('\n')}\n';
  }
}
