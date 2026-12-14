import 'package:flutter/material.dart';
import '../space/space_storage.dart';
import 'persona.dart';
import 'experience_session.dart';
import 'experience_code_dialog.dart';
import 'experience_reveal.dart';
import '../ui/components.dart';

class ExperienceChooser extends StatefulWidget {
  const ExperienceChooser({
    super.key,
    required this.catalog,
    this.language = 'en',
    this.leave,
  });
  final SpaceCatalog catalog;
  final String language;

  /// Asked before switching away from the Space this was opened from.
  final Future<bool> Function()? leave;
  @override
  State<ExperienceChooser> createState() => _ExperienceChooserState();
}

class _ExperienceChooserState extends State<ExperienceChooser> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  final session = ExperienceSession();
  bool busy = false;
  String? notice;

  /// A redeemed code keeps its button; otherwise it waits on
  /// [ExperienceReveal].
  bool enrolled = false;

  @override
  void initState() {
    super.initState();
    ExperienceReveal.load();
    session.enrolled().then((value) {
      if (mounted && value) setState(() => enrolled = true);
    });
  }

  @override
  void dispose() {
    session.dispose();
    super.dispose();
  }

  Future<void> redeem() async {
    final redeemed = await showExperienceCodeDialog(
      context,
      session: session,
      language: widget.language,
    );
    if (mounted && redeemed) {
      setState(
        () =>
            notice = t('已兑换，可以开始对话。', 'Code redeemed. You can start chatting.'),
      );
    }
  }

  Future<void> select(ExperiencePersona persona) async {
    if (busy) return;
    if (widget.leave case final leave? when !await leave()) return;
    if (!mounted) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      final existing = widget.catalog.spaces
          .where((s) => s.personaId == persona.id)
          .firstOrNull;
      if (existing != null) {
        await widget.catalog.select(existing.id);
      } else {
        final space = SpaceRecord(
          id: newSpaceId(),
          name: persona.name,
          mode: SpaceMode.standalone,
          personaId: persona.id,
          experienceSeededAt: ExperiencePersona.localDayAnchor(),
        );
        await ExperiencePersona.seed(space);
        if (!mounted) return;
        await widget.catalog.add(space);
      }
      // Back to the root: pages pushed from the Space being left go too.
      if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    } catch (_) {
      if (mounted) {
        setState(
          () => notice = t(
            '无法打开示例资料，请稍后重试。',
            'Could not open sample data. Try again later.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => NovaPage(
    title: t('示例人物', 'Sample people'),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: ExperienceReveal.revealed,
          builder: (context, revealed, _) => !revealed && !enrolled
              ? const SizedBox.shrink()
              : Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: busy ? null : redeem,
                    child: Text(t('体验码', 'Experience code')),
                  ),
                ),
        ),
        if (notice != null) Text(notice!),
        if (busy) const LinearProgressIndicator(),
        const SizedBox(height: 16),
        for (final persona in ExperiencePersona.choices)
          ListTile(
            leading: persona.avatar(),
            title: Text(persona.name),
            subtitle: Text(persona.occupation),
            onTap: busy ? null : () => select(persona),
          ),
      ],
    ),
  );
}
