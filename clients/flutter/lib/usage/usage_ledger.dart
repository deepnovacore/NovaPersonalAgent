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

  /// Whether [open] found the folder: until then nothing is saved or read
  /// back, so an empty ledger says nothing about usage.
  bool get isOpen => _dir != null;

  /// Bumped by every [clear] that moved the records aside, so the shared
  /// totals may go back to nothing.
  int clears = 0;
  int _clearsShared = 0;

  /// Kept in the folder from a [clear] until the settings log shows the
  /// cleared totals, so a quit before then (even after they were handed to
  /// the log) still lets them go back to nothing on the next start.
  static const _clearMark = 'share.cleared';

  /// A clear the shared totals do not show yet.
  bool get clearPending => clears != _clearsShared;

  /// The shared totals now show the clears up to [upTo].
  Future<void> clearShared(int upTo) => _serial(() async {
    if (clears != upTo || !clearPending) return;
    _clearsShared = upTo;
    try {
      final mark = File('${_dir!.path}/$_clearMark');
      if (await mark.exists()) await mark.delete();
    } catch (_) {}
  });

  Future<void> open(Directory support) async {
    try {
      final dir = Directory('${support.path}/usage');
      await dir.create(recursive: true);
      _dir = dir;
      if (await File('${dir.path}/$_clearMark').exists()) clears++;
    } catch (_) {
      failed = true;
      return;
    }
    // Old months that cannot be deleted still leave new calls saved.
    try {
      await _purge(support);
    } catch (_) {
      failed = true;
    }
    _scheduleFlush();
    // Anyone who looked before it opened (the shared totals) looks again.
    revision.value++;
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

  /// Reads between writes: a batch being saved is neither pending nor in
  /// its file yet, so a read in the middle would miss it.
  /// Not opened, nothing is ever written: read at once, without tying the
  /// read to a chain that outlives it.
  Future<T> _read<T>(Future<T> Function() task) {
    if (_dir == null) return task();
    final result = _writing.then((_) => task());
    _writing = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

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
        final file = File('${dir.path}/${entry.key}.jsonl');
        // A write cut short leaves a line without its newline; start on a
        // line of its own so this batch is not glued to it.
        final cut = await _endsMidLine(file);
        await file.writeAsString(
          '${cut ? '\n' : ''}${entry.value}',
          mode: FileMode.append,
        );
      }
      failed = false;
    } catch (_) {
      failed = true;
    }
    revision.value++;
  }

  static Future<bool> _endsMidLine(File file) async {
    if (!await file.exists()) return false;
    final raf = await file.open();
    try {
      final length = await raf.length();
      if (length == 0) return false;
      await raf.setPosition(length - 1);
      return await raf.readByte() != 0x0a;
    } finally {
      await raf.close();
    }
  }

  /// Saves what is pending now; for tests and before export.
  Future<void> settle() => _serial(_flush);

  static String _monthKey(DateTime at) =>
      '${at.year.toString().padLeft(4, '0')}-${at.month.toString().padLeft(2, '0')}';

  /// Months with records, newest first, as the first day of each.
  Future<List<DateTime>> months() => _read(_months);

  Future<List<DateTime>> _months() async {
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
  Future<List<UsageRecord>> month(DateTime month) async =>
      (await monthRead(month)).records;

  /// [month] with whether its file could not be read this time.
  Future<({List<UsageRecord> records, bool failed})> monthRead(
    DateTime month,
  ) => _read(() => _month(month));

  Future<({List<UsageRecord> records, bool failed})> _month(
    DateTime month,
  ) async {
    final key = _monthKey(month);
    final records = <UsageRecord>[];
    // A folder that could not be opened is a read that failed.
    var unread = _dir == null && failed;
    try {
      final file = _dir == null ? null : File('${_dir!.path}/$key.jsonl');
      if (file != null && await file.exists()) {
        // Line by line from the bytes: a write cut short, even inside a
        // character of a model's name, loses only its own line and is not
        // a failed read. The next write starts on a line of its own.
        final bytes = await file.readAsBytes();
        var start = 0;
        while (start < bytes.length) {
          var end = bytes.indexOf(0x0a, start);
          if (end < 0) end = bytes.length;
          if (end > start) {
            try {
              final line = utf8.decode(bytes.sublist(start, end));
              final record = UsageRecord.fromJson(jsonDecode(line));
              if (record != null) records.add(record);
            } catch (_) {}
          }
          start = end + 1;
        }
      }
    } catch (_) {
      failed = unread = true;
    }
    records.addAll(_pending.where((r) => _monthKey(r.at) == key));
    return (records: records, failed: unread);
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
      // A cleared ledger reads cleanly again, so its empty totals can sync.
      failed = false;
      clears++;
      try {
        await File('${dir.path}/$_clearMark').writeAsString('');
      } catch (_) {}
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
        if (name == _clearMark) continue;
        final kept = File('${trash.path}/$name');
        final cut = await _endsMidLine(kept);
        await kept.writeAsBytes([
          if (cut) 0x0a,
          ...await entity.readAsBytes(),
        ], mode: FileMode.append);
      }
      await dir.delete(recursive: true);
      await trash.rename(dir.path);
      // The records are back: nothing to share as cleared.
      _clearsShared = clears;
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
          'input_text_tokens,input_audio_tokens,output_text_tokens,'
          'output_audio_tokens,audio_ms,characters,text_bytes,'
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
            r.inputTextTokens,
            r.inputAudioTokens,
            r.outputTextTokens,
            r.outputAudioTokens,
            r.audioMs,
            r.characters,
            r.textBytes,
            r.reportedCostUsd,
            r.durationMs,
          ].map(cell).join(','),
        );
      }
    }
    return '${rows.join('\n')}\n';
  }
}
