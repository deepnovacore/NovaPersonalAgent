// The top of 模型服务 for someone with a redeemed experience code.
import 'package:flutter/material.dart';

import '../experience/experience_session.dart';
import 'components.dart';
import 'nova_notice.dart';
import 'theme.dart';

/// Which model the conversation is on, and the ways between it and the trial:
/// back to the trial from one's own model, and pausing or resuming the trial
/// itself. Every switch happens at once and is undone from the notice.
class TrialStatusCard extends StatelessWidget {
  const TrialStatusCard({
    super.key,
    required this.language,
    required this.inUse,
    required this.paused,
    required this.busy,
    required this.onRevert,
    required this.onPause,
    required this.onResume,
    required this.onAddKey,
  });
  final String language;

  /// The provider and model chosen; null is the trial model (or, while
  /// [paused], no model at all).
  final (String, String)? inUse;

  /// The trial is paused on this phone: nothing goes through its gateway.
  final bool paused;
  final bool busy;
  final VoidCallback onRevert, onPause, onResume, onAddKey;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) {
    final own = inUse;
    final (chip, tone) = own != null
        ? (_t('自选', 'Your pick'), NovaTone.active)
        : paused
        ? (_t('无', 'None'), NovaTone.neutral)
        : (_t('体验模型', 'Trial'), NovaTone.success);
    final heading = own != null
        ? '${own.$1} · ${own.$2}'
        : paused
        ? _t('还没有可用的模型', 'No model to chat with')
        : _t('体验模型', 'Trial model');
    final note = NovaText.caption.copyWith(color: Nova.secondary);
    final link = TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      minimumSize: const Size(0, 32),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Nova.sheetCell,
          borderRadius: BorderRadius.circular(NovaRadius.panel),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    _t('正在使用', 'In use'),
                    style: NovaText.caption.copyWith(color: Nova.tertiary),
                  ),
                  const SizedBox(width: 6),
                  NovaStatusChip(chip, tone: tone),
                ],
              ),
              const SizedBox(height: 4),
              Text(heading, style: NovaText.heading),
              const SizedBox(height: 2),
              if (own == null)
                Text(
                  paused
                      ? _t(
                          '体验模型已停用，额度和天数都还在。',
                          'The trial is paused. Its allowance and days are kept.',
                        )
                      : _t(
                          '对话内容会经过 NearSide 网关。',
                          'Conversations go through the NearSide gateway.',
                        ),
                  style: note,
                )
              else
                // With a model of one's own the trial is only the fallback
                // for voice and scheduled runs, so its switch is a link.
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        paused
                            ? _t('体验额度已停用', 'Trial paused')
                            : _t(
                                '体验额度作语音和定时任务的备用',
                                'Trial backs up voice and schedules',
                              ),
                        style: note,
                      ),
                    ),
                    TextButton(
                      key: ValueKey(
                        paused ? 'modelServices.resume' : 'modelServices.pause',
                      ),
                      style: link,
                      onPressed: busy ? null : (paused ? onResume : onPause),
                      child: Text(
                        paused ? _t('恢复', 'Resume') : _t('停用', 'Pause'),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              if (own == null || !paused) const SizedBox(height: 10),
              if (own == null && !paused)
                OutlinedButton(
                  key: const ValueKey('modelServices.pause'),
                  onPressed: busy ? null : onPause,
                  child: Text(_t('停用体验模型', 'Pause the trial model')),
                )
              else if (own == null)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton(
                      key: const ValueKey('modelServices.addKey'),
                      onPressed: onAddKey,
                      child: Text(_t('配置密钥', 'Add an API key')),
                    ),
                    OutlinedButton(
                      key: const ValueKey('modelServices.resume'),
                      onPressed: busy ? null : onResume,
                      child: Text(_t('恢复体验模型', 'Resume the trial model')),
                    ),
                  ],
                )
              else if (!paused)
                FilledButton.tonal(
                  key: const ValueKey('modelServices.revert'),
                  onPressed: busy ? null : onRevert,
                  child: Text(_t('改回体验模型', 'Back to the trial model')),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「停用体验模型」/「恢复体验模型」: takes effect at once and offers Undo
/// for six seconds, like 「改回体验模型」. False when the switch failed; the
/// caller says so.
Future<bool> setTrialPaused(
  BuildContext context,
  ExperienceSession session, {
  required bool pause,
  required String language,
}) async {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  // Taken now: the page may be gone before Undo is tapped.
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  try {
    pause ? await session.pause() : await session.resume();
  } catch (_) {
    return false;
  }
  if (overlay == null || !overlay.mounted) return true;
  var undone = false;
  NovaFloatingNotice.showIn(
    overlay,
    title: pause
        ? t('已停用体验模型', 'Trial model paused')
        : t('已恢复体验模型', 'Trial model resumed'),
    tone: NovaNoticeTone.success,
    duration: const Duration(seconds: 6),
    actionLabel: t('撤销', 'Undo'),
    onAction: () async {
      if (undone) return;
      undone = true;
      try {
        pause ? await session.resume() : await session.pause();
      } catch (_) {
        if (overlay.mounted) {
          NovaFloatingNotice.showIn(
            overlay,
            title: t('没能撤销，请重试。', 'Could not undo. Try again.'),
            tone: NovaNoticeTone.error,
          );
        }
      }
    },
  );
  return true;
}
