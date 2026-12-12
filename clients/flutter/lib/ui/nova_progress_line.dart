import 'dart:async';

import 'package:flutter/material.dart';

import '../context/profile_generation_coordinator.dart';
import '../context/profile_stage_events.dart';
import 'progress_phrases.dart';
import 'theme.dart';

/// The latest thing worth saying about the run under way. It outlives the
/// widgets that show it, so a page rebuilt mid-run keeps its sentence.
class ProfileProgress extends ChangeNotifier {
  ProfileProgress(Stream<ProfileStageEvent> events, this.generation)
    : _phase = generation.phase {
    _events = events.listen(_add);
    generation.addListener(_phaseChanged);
  }

  final ProfileGenerationCoordinator generation;
  late final StreamSubscription<ProfileStageEvent> _events;
  ProfileGenerationPhase _phase;
  ProfileStageEvent? _last;

  /// The last event that had something to say in this round.
  ProfileStageEvent? get last => _last;

  void _add(ProfileStageEvent event) {
    if (event.stage == 'done') {
      if (_last == null) return;
      _last = null;
    } else if (progressPhrase(event, 'zh') == null) {
      // Nothing to say: the line stays on its current sentence.
      return;
    } else {
      _last = event;
    }
    notifyListeners();
  }

  void _phaseChanged() {
    final phase = generation.phase;
    final changed = phase != _phase;
    _phase = phase;
    // A sentence belongs to one round: once the phase moves on, entering or
    // leaving work, nothing of it is said again.
    if (changed && _last != null) {
      _last = null;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    unawaited(_events.cancel());
    generation.removeListener(_phaseChanged);
    super.dispose();
  }
}

/// NearSide saying one quiet line: a small portrait and a sentence.
class NovaSaying extends StatelessWidget {
  const NovaSaying(
    this.text, {
    super.key,
    this.avatar,
    this.trailing,
    this.detail,
  });
  final String text;
  final Widget? avatar;
  final Widget? trailing;

  /// A small second line under the sentence, such as a diagnostic code the
  /// user can quote in feedback.
  final String? detail;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      ExcludeSemantics(
        child: ClipOval(
          child: SizedBox.square(
            dimension: 24,
            child:
                avatar ??
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Nova.voice.withValues(alpha: .12),
                    shape: BoxShape.circle,
                    border: Border.all(color: Nova.voice),
                  ),
                ),
          ),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                text,
                key: const ValueKey('nova-saying'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Nova.voice, fontSize: 14, height: 1.4),
              ),
            ),
            if (detail case final detail?)
              SelectableText(
                detail,
                key: const ValueKey('nova-saying-detail'),
                maxLines: 1,
                style: TextStyle(
                  color: Nova.secondary,
                  fontSize: 11,
                  height: 1.3,
                ),
              ),
          ],
        ),
      ),
      ?trailing,
    ],
  );
}

/// What NearSide is doing right now, driven by the run's stage events: a new
/// event may change the sentence, no event keeps it. Hidden while nothing
/// runs and nothing needs the user.
class NovaProgressLine extends StatelessWidget {
  const NovaProgressLine({
    super.key,
    required this.generation,
    required this.progress,
    this.language = 'zh',
    this.avatar,
    this.padding = EdgeInsets.zero,
  });
  final ProfileGenerationCoordinator generation;
  final ProfileProgress progress;
  final String language;
  final Widget? avatar;
  final EdgeInsets padding;

  /// Phases the line speaks for; everything else is another widget's.
  static const phases = {
    ProfileGenerationPhase.working,
    ProfileGenerationPhase.continuing,
    ProfileGenerationPhase.paused,
    ProfileGenerationPhase.failed,
  };

  String t(String zh, String en) => language == 'zh' ? zh : en;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([generation, progress]),
    builder: (context, _) {
      final phase = generation.phase;
      if (!phases.contains(phase)) return const SizedBox.shrink();
      final last = progress.last;
      final code = generation.code;
      final text = switch (phase) {
        ProfileGenerationPhase.paused => progressStatePhrase(
          ProgressState.paused,
          language,
        ),
        ProfileGenerationPhase.failed => failedRoundPhrase(
          generation.code,
          language,
        ),
        // The previous round is over and the next is not yet under way.
        ProfileGenerationPhase.continuing => progressStatePhrase(
          ProgressState.later,
          language,
        ),
        _ =>
          (last == null ? null : progressPhrase(last, language)) ??
              progressStatePhrase(ProgressState.starting, language),
      };
      final (label, action) = switch (phase) {
        ProfileGenerationPhase.paused => (
          t('继续', 'Continue'),
          generation.retry,
        ),
        ProfileGenerationPhase.failed => (t('重试', 'Retry'), generation.retry),
        _ => (t('暂停', 'Pause'), generation.pause),
      };
      return Padding(
        key: const ValueKey('nova-progress-line'),
        padding: padding,
        child: NovaSaying(
          text,
          avatar: avatar,
          // Fixed diagnostic codes only (see profileRunErrorCode).
          detail: phase == ProfileGenerationPhase.failed && code != null
              ? t('错误码 $code', 'Code $code')
              : null,
          trailing: TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Nova.secondary,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(44, 36),
              textStyle: const TextStyle(fontSize: 13),
            ),
            onPressed: () => unawaited(action()),
            child: Text(label),
          ),
        ),
      );
    },
  );
}
