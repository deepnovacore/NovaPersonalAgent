import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../personal/life_host.dart';
import 'components.dart';
import 'local_tasks.dart';

/// Independent Space actions; Client connection controls belong to Space setup.
class LifeControls extends StatelessWidget {
  const LifeControls({super.key, required this.host, this.language = 'zh'});
  final LifeHost host;
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: host,
    builder: (context, _) => NovaSection(
      header: t('本机事项', 'Items on this phone'),
      footer:
          host.error ??
          (host.repo == null
              ? t('正在打开本机事项', 'Opening items on this phone')
              : null),
      children: [
        NovaTile(
          leading: const NovaIconTile(LucideIcons.circlePlay),
          title: t('任务与执行记录', 'Tasks and activity'),
          trailing: const CupertinoListTileChevron(),
          onTap: host.repo == null
              ? null
              : () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        LocalTasksPage(life: host.repo, language: language),
                  ),
                ),
        ),
      ],
    ),
  );
}
