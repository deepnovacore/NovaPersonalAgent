import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_update_check.dart';
import '../services/app_version.dart';
import 'motion.dart';
import 'theme.dart';

/// Opens [url] in the browser, which downloads an APK or shows the page.
Future<void> openUpdateLink(String url) async {
  try {
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  } catch (_) {
    // No browser: nothing else to offer.
  }
}

String _releasedLabel(AppUpdate update, bool zh) {
  final parts = <String>[
    zh ? '当前 $appVersion' : 'Current $appVersion',
    if (update.publishedAt?.toLocal() case final d?)
      zh ? '${d.month} 月 ${d.day} 日发布' : 'Released ${_month(d.month)} ${d.day}',
    if (update.sizeBytes case final s?) '${(s / 1000000).round()} MB',
  ];
  return parts.join(' · ');
}

String _month(int m) => const [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
][m - 1];

/// The strip under the home header when a newer Android release is out
/// (board app-update-1218 ②): 下载 opens the APK in the browser, 稍后 hides
/// it until the next daily check, 跳过此版本 hides this version for good.
class AppUpdateStrip extends StatelessWidget {
  const AppUpdateStrip({
    super.key,
    required this.update,
    required this.language,
    required this.onLater,
    required this.onSkip,
  });
  final AppUpdate update;
  final String language;
  final VoidCallback onLater;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final zh = language == 'zh';
    final summary = update.summary;
    final quiet = TextStyle(color: Nova.secondary, fontSize: 13);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: DecoratedBox(
        key: const ValueKey('app-update.strip'),
        decoration: BoxDecoration(
          color: Nova.wash,
          borderRadius: BorderRadius.circular(NovaRadius.panel + 2),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 28,
                height: 28,
                margin: const EdgeInsets.only(top: 2),
                decoration: BoxDecoration(
                  color: Nova.accent,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  LucideIcons.arrowDown,
                  size: 16,
                  color: Nova.onAccent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zh
                          ? '新版本 ${update.version}'
                          : 'Version ${update.version} is out',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Nova.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (summary.isNotEmpty)
                      Text(
                        summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: quiet,
                      ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        FilledButton(
                          key: const ValueKey('app-update.download'),
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            textStyle: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onPressed: () =>
                              unawaited(openUpdateLink(update.apkUrl)),
                          child: Text(zh ? '下载' : 'Download'),
                        ),
                        TextButton(
                          key: const ValueKey('app-update.later'),
                          style: TextButton.styleFrom(
                            foregroundColor: Nova.secondary,
                            visualDensity: VisualDensity.compact,
                            textStyle: const TextStyle(fontSize: 13),
                          ),
                          onPressed: onLater,
                          child: Text(zh ? '稍后' : 'Later'),
                        ),
                        TextButton(
                          key: const ValueKey('app-update.skip'),
                          style: TextButton.styleFrom(
                            foregroundColor: Nova.secondary,
                            visualDensity: VisualDensity.compact,
                            textStyle: const TextStyle(fontSize: 13),
                          ),
                          onPressed: onSkip,
                          child: Text(zh ? '跳过此版本' : 'Skip this version'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Checks now and shows what it found (board app-update-1218 ③).
Future<void> showAppUpdateSheet(
  BuildContext context, {
  required AppUpdateChecker checker,
  required String language,
}) => showNovaSheet<void>(
  context,
  backgroundColor: Nova.sheet,
  showDragHandle: true,
  builder: (_) => _UpdateSheet(checker: checker, language: language),
);

class _UpdateSheet extends StatefulWidget {
  const _UpdateSheet({required this.checker, required this.language});
  final AppUpdateChecker checker;
  final String language;
  @override
  State<_UpdateSheet> createState() => _UpdateSheetState();
}

class _UpdateSheetState extends State<_UpdateSheet> {
  late Future<UpdateCheckResult> _result = widget.checker.checkNow();

  String _t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: AnimatedSize(
        duration: NovaMotion.page,
        alignment: Alignment.topCenter,
        child: FutureBuilder<UpdateCheckResult>(
          future: _result,
          builder: (context, snap) => switch (snap.data) {
            null => const SizedBox(
              key: ValueKey('app-update.checking'),
              height: 120,
              child: Center(child: CupertinoActivityIndicator()),
            ),
            UpdateAvailable(:final update) => _available(update),
            UpToDate() => _state(
              key: const ValueKey('app-update.current'),
              icon: LucideIcons.check,
              color: Nova.ok,
              title: _t('已是最新版本', 'You have the latest version'),
              body: 'NearSide $appVersion',
              retry: false,
            ),
            UpdateUnavailable() => _state(
              key: const ValueKey('app-update.failed'),
              icon: LucideIcons.refreshCw,
              color: Nova.secondary,
              title: _t('暂时查不到新版本', 'Could not check for updates'),
              body: _t(
                '网络连不上下载站点，稍后再试。',
                'The download site cannot be reached. Try again later.',
              ),
              retry: true,
            ),
          },
        ),
      ),
    ),
  );

  Widget _available(AppUpdate update) {
    final zh = widget.language == 'zh';
    return Column(
      key: const ValueKey('app-update.available'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'NearSide ${update.version}',
          style: TextStyle(
            color: Nova.text,
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          _releasedLabel(update, zh),
          style: TextStyle(color: Nova.tertiary, fontSize: 13),
        ),
        if (update.notes.isNotEmpty) ...[
          const SizedBox(height: 12),
          DecoratedBox(
            decoration: BoxDecoration(
              color: Nova.sheetCell,
              borderRadius: BorderRadius.circular(NovaRadius.panel),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                update.notes,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Nova.secondary,
                  fontSize: 14,
                  height: 1.45,
                ),
              ),
            ),
          ),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('app-update.notes'),
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            onPressed: () => unawaited(openUpdateLink(update.pageUrl)),
            child: Text(_t('完整更新说明 ›', 'Full release notes ›')),
          ),
        ),
        const SizedBox(height: 4),
        FilledButton(
          key: const ValueKey('app-update.sheet-download'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
          onPressed: () {
            unawaited(openUpdateLink(update.apkUrl));
            Navigator.maybePop(context);
          },
          child: Text(_t('下载新版', 'Download')),
        ),
        const SizedBox(height: 8),
        Text(
          _t(
            '在浏览器中下载 · 来自 GitHub Releases',
            'Downloads in your browser · from GitHub Releases',
          ),
          textAlign: TextAlign.center,
          style: TextStyle(color: Nova.tertiary, fontSize: 12),
        ),
      ],
    );
  }

  Widget _state({
    required Key key,
    required IconData icon,
    required Color color,
    required String title,
    required String body,
    required bool retry,
  }) => Column(
    key: key,
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Center(
        child: Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            color: color.withValues(alpha: .12),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: color, size: 22),
        ),
      ),
      const SizedBox(height: 10),
      Text(
        title,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: Nova.text,
          fontSize: 17,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 2),
      Text(
        body,
        textAlign: TextAlign.center,
        style: TextStyle(color: Nova.secondary, fontSize: 14),
      ),
      const SizedBox(height: 16),
      if (retry) ...[
        FilledButton(
          key: const ValueKey('app-update.retry'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
          onPressed: () => setState(() {
            _result = widget.checker.checkNow();
          }),
          child: Text(_t('重试', 'Try again')),
        ),
        const SizedBox(height: 8),
      ],
      TextButton(
        key: const ValueKey('app-update.ok'),
        style: TextButton.styleFrom(minimumSize: const Size.fromHeight(44)),
        onPressed: () => Navigator.maybePop(context),
        child: Text(_t('好', 'OK')),
      ),
    ],
  );
}
