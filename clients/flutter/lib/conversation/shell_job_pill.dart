import '../ui/motion.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../agent_core/shell_jobs.dart';
import '../ui/theme.dart';

/// How long "stopped · restart" stays after the user stops a job.
const shellJobUndoWindow = Duration(seconds: 4);

/// The strip above the composer while NearSide keeps a command running: a dot,
/// what runs and an ×. Tapping opens a server in NearSide's browser, or shows a
/// command in full; × stops it at once and offers a restart for a few
/// seconds. Nothing shows without a job, and a job that ends on its own
/// (30 minutes, a Space change, NearSide stopping it) just leaves.
class ShellJobPill extends StatefulWidget {
  const ShellJobPill({
    super.key,
    required this.jobs,
    this.language = 'zh',
    this.onOpen,
  });

  final ShellJobs jobs;
  final String language;

  /// Opens a server's URL in NearSide's browser.
  final ValueChanged<String>? onOpen;

  @override
  State<ShellJobPill> createState() => _ShellJobPillState();
}

class _ShellJobPillState extends State<ShellJobPill> {
  /// The job the user just stopped, while the restart offer stands.
  ShellJob? _stopped;

  /// Why the stopped row says more than "stopped": `unconfirmed` when the
  /// stop could not confirm every process exited, `failed` when a restart
  /// did not come back.
  String? _note;

  /// A stop is under way; × waits for its answer.
  bool _stopping = false;
  Timer? _undo;
  bool _expanded = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    widget.jobs.addListener(_changed);
  }

  @override
  void didUpdateWidget(ShellJobPill old) {
    super.didUpdateWidget(old);
    if (!identical(old.jobs, widget.jobs)) {
      old.jobs.removeListener(_changed);
      widget.jobs.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.jobs.removeListener(_changed);
    _undo?.cancel();
    final jobs = widget.jobs;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => jobs.pillExtent.value = 0,
    );
    super.dispose();
  }

  /// Tells others how tall the strip is once it is laid out (after each
  /// build and when its size animation ends), so the browser picture keeps
  /// clear of it however many lines it shows.
  void _report() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final shown = widget.jobs.value != null || _stopped != null;
      widget.jobs.pillExtent.value = shown ? (context.size?.height ?? 0) : 0;
    });
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      // A new job replaces both the restart offer and an expanded command.
      if (widget.jobs.value != null) {
        _stopped = null;
        _undo?.cancel();
      }
      _expanded = false;
    });
  }

  void _offerRestart(ShellJob job, {String? note}) {
    setState(() {
      _stopped = job;
      _note = note;
    });
    _undo?.cancel();
    _undo = Timer(shellJobUndoWindow, () {
      if (mounted) setState(() => _stopped = null);
    });
  }

  /// Offers the restart only once the stop answers, and says so when its
  /// processes could not all be confirmed gone. A stop that did not happen
  /// leaves the running row as it is.
  Future<void> _stop(ShellJob job) async {
    setState(() => _stopping = true);
    final outcome = await widget.jobs.stopJob(job.id);
    if (!mounted) return;
    setState(() => _stopping = false);
    if (outcome == 'stopped') _offerRestart(job);
    if (outcome == 'cleanup_unconfirmed') {
      _offerRestart(job, note: 'unconfirmed');
    }
  }

  Future<void> _restart() async {
    final job = _stopped;
    _undo?.cancel();
    setState(() => _stopped = null);
    final started = await widget.jobs.restart();
    // A restart that did not come back says so and can be tried again,
    // rather than the strip silently going away.
    if (!started && mounted && job != null && widget.jobs.value == null) {
      _offerRestart(job, note: 'failed');
    }
  }

  void _open(ShellJob job) {
    final url = job.url;
    if (url != null && widget.onOpen != null) {
      widget.onOpen!(url);
    } else {
      setState(() => _expanded = !_expanded);
    }
  }

  @override
  Widget build(BuildContext context) {
    final job = widget.jobs.value;
    final Widget child;
    if (job != null) {
      child = _running(job);
    } else if (_stopped != null) {
      child = _stoppedRow();
    } else {
      child = const SizedBox.shrink(key: ValueKey('shellJob.none'));
    }
    _report();
    return AnimatedSize(
      onEnd: _report,
      duration: NovaMotion.of(context).reduced
          ? Duration.zero
          : NovaMotion.base,
      curve: NovaMotion.enter,
      alignment: Alignment.bottomCenter,
      child: NovaSwitcher(
        duration: NovaMotion.quick,
        alignment: Alignment.bottomCenter,
        child: child,
      ),
    );
  }

  Widget _frame({
    required Key key,
    required Widget child,
    VoidCallback? onTap,
  }) => Padding(
    key: key,
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
    child: Material(
      color: Colors.transparent,
      child: Ink(
        decoration: novaFloating(context, radius: 18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: child,
          ),
        ),
      ),
    ),
  );

  Widget _running(ShellJob job) {
    final server = job.url != null;
    final detail = server ? 'localhost:${job.port}' : job.command.trim();
    return _frame(
      key: ValueKey('shellJob.running.${job.id}'),
      onTap: () => _open(job),
      child: Semantics(
        button: true,
        label: server
            ? t('在浏览器打开本地服务', 'Open the local server in the browser')
            : null,
        child: Row(
          crossAxisAlignment: _expanded
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(14, _expanded ? 15 : 0, 8, 0),
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: Nova.mint,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: _expanded ? 9 : 0),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: server
                            ? t('本地服务运行中', 'Local server running')
                            : t('后台命令运行中', 'Command running'),
                        style: TextStyle(color: Nova.text),
                      ),
                      TextSpan(
                        text: '  $detail',
                        style: TextStyle(color: Nova.secondary, fontSize: 12.5),
                      ),
                    ],
                  ),
                  key: const ValueKey('shellJob.label'),
                  maxLines: _expanded ? 6 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, height: 1.35),
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('shellJob.stop'),
              tooltip: server
                  ? t('停止本地服务', 'Stop the local server')
                  : t('停止命令', 'Stop the command'),
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              color: Nova.secondary,
              icon: const Icon(LucideIcons.x),
              onPressed: _stopping ? null : () => unawaited(_stop(job)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stoppedRow() => _frame(
    key: const ValueKey('shellJob.stopped'),
    child: Row(
      children: [
        // Takes what Restart leaves and wraps, so a long note never pushes
        // the button off a narrow screen.
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(left: 16, top: 8, bottom: 8),
            child: Text(
              switch (_note) {
                'failed' => t('没能重新启动', 'Couldn\'t restart'),
                'unconfirmed' => t(
                  '已停止，但没能确认进程都已退出',
                  'Stopped, but not every process was confirmed gone',
                ),
                _ => t('已停止', 'Stopped'),
              },
              key: const ValueKey('shellJob.stoppedLabel'),
              style: TextStyle(color: Nova.secondary, fontSize: 13.5),
            ),
          ),
        ),
        TextButton(
          key: const ValueKey('shellJob.restart'),
          onPressed: () => unawaited(_restart()),
          child: Text(
            t('重新启动', 'Restart'),
            style: TextStyle(
              color: Nova.accent,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}
