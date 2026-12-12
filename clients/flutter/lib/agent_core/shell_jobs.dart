import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'workspace_shell.dart';

/// The one command NearSide keeps running past the end of its shell call, such as
/// a dev server it opens in its browser. Native owns its lifetime (30 minutes,
/// a Space change, a newer job or a stop); this mirrors it for the chat.
@immutable
class ShellJob {
  const ShellJob({
    required this.id,
    required this.command,
    this.port,
    this.url,
    this.expiresAt,
  });

  final String id;
  final String command;
  final int? port;
  final String? url;
  final DateTime? expiresAt;

  static ShellJob? fromMap(Object? value) {
    if (value is! Map) return null;
    final id = value['job_id'];
    final command = value['command'];
    if (id is! String || command is! String) return null;
    final port = value['port'];
    final url = value['url'];
    final expires = value['expires_at_ms'];
    return ShellJob(
      id: id,
      command: WorkspaceShell.displayCommand(command),
      port: port is int ? port : null,
      url: url is String ? url : null,
      expiresAt: expires is int
          ? DateTime.fromMillisecondsSinceEpoch(expires)
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ShellJob &&
      other.id == id &&
      other.command == command &&
      other.port == port &&
      other.url == url;

  @override
  int get hashCode => Object.hash(id, command, port, url);
}

/// The running job, or null. Native pushes `jobs_changed` on the workspace
/// channel; [attach] listens once for the app's own engine.
class ShellJobs extends ValueNotifier<ShellJob?> {
  ShellJobs([this._native]) : super(null);

  static final instance = ShellJobs();

  final WorkspaceNativeCall? _native;
  bool _attached = false;

  /// The height of the chat's strip for a job (running, or just stopped with
  /// Restart), 0 without one, so floating things above the composer keep
  /// clear of it.
  final pillExtent = ValueNotifier<double>(0);

  Future<Map<String, dynamic>> _call(
    String method,
    Map<String, dynamic> args,
  ) => (_native ?? WorkspaceShell.nativeCall)(method, args);

  /// What leaving the Space would cut short, for its "leave?" question:
  /// the kept job stops with the Space. Null when nothing runs.
  String? leaveLoss(String language) {
    final job = value;
    if (job == null) return null;
    final zh = language == 'zh';
    return job.url != null
        ? (zh ? '正在运行的本地服务会停止。' : 'The local server that is running will stop.')
        : (zh
              ? '正在后台运行的命令会停止。'
              : 'The command running in the background will stop.');
  }

  /// Starts listening on the real channel and syncs once.
  void attach() {
    if (_attached) return;
    _attached = true;
    WorkspaceShell.channel.setMethodCallHandler((call) async {
      if (call.method == 'jobs_changed') {
        update((call.arguments as Map?)?['jobs']);
      }
      return null;
    });
    unawaited(refresh());
  }

  /// Applies a native job list (zero or one entries).
  void update(Object? jobs) {
    value = jobs is List && jobs.isNotEmpty
        ? ShellJob.fromMap(jobs.first)
        : null;
  }

  /// The native list, or null when the platform could not say (which is not
  /// the same as nothing running).
  Future<List<Map<String, dynamic>>?> refresh() async {
    try {
      final result = await _call('list_jobs', const {});
      final jobs = result['jobs'];
      if (jobs is! List) return null;
      update(jobs);
      return [
        for (final job in jobs)
          if (job is Map)
            {
              ...Map<String, dynamic>.from(job),
              if (job['command'] case final String command)
                'command': WorkspaceShell.displayCommand(command),
            },
      ];
    } on PlatformException {
      return null;
    } on MissingPluginException {
      // No native side answered: what runs is not known either.
      return null;
    }
  }

  /// Stops [id], or whichever job runs: `stopped`, `no_matching_job`,
  /// `cleanup_unconfirmed` (it is gone from the list but its processes could
  /// not be confirmed gone) or `unavailable`.
  Future<String> stopJob([String? id]) async {
    try {
      final result = await _call('stop_job', {'job_id': ?id});
      final status =
          result['status'] as String? ??
          (result['stopped'] == true ? 'stopped' : 'no_matching_job');
      if ((status == 'stopped' || status == 'cleanup_unconfirmed') &&
          (id == null || value?.id == id)) {
        value = null;
      }
      return status;
    } on PlatformException {
      return 'unavailable';
    } on MissingPluginException {
      return 'unavailable';
    }
  }

  /// Stops [id], or whichever job runs. Returns whether it is confirmed gone.
  Future<bool> stop([String? id]) async => await stopJob(id) == 'stopped';

  /// Starts the job last stopped by [stop] again.
  Future<bool> restart() async {
    try {
      final result = await _call('restart_job', const {});
      return result['status'] == 'running';
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
