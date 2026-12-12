import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../photos/photo_insight.dart';
import 'components.dart';
import 'theme.dart';
import '../persona/persona.dart' show named;

/// Connectors → Photos: how far tagging got, the scope iOS allows, whether
/// place names are used, and disconnecting.
class PhotoSettingsPage extends StatelessWidget {
  const PhotoSettingsPage({
    super.key,
    required this.photos,
    required this.language,
    this.onOpenSettings,
  });
  final PhotoIndexer photos;
  final String language;

  /// NearSide's page in system Settings, where access can be widened.
  final VoidCallback? onOpenSettings;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  static String _number(int value) => value.toString().replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );

  Widget _panel(List<Widget> children) => Container(
    margin: const EdgeInsets.symmetric(horizontal: 16),
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
    decoration: BoxDecoration(
      color: Nova.cell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: children,
    ),
  );

  Widget _header(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 7),
    child: Text(
      text,
      style: TextStyle(
        color: Nova.secondary,
        fontSize: 13,
        fontWeight: FontWeight.w500,
      ),
    ),
  );

  Widget _note(String text) => Text(
    text,
    style: TextStyle(color: Nova.secondary, fontSize: 13, height: 1.35),
  );

  Widget _limited() => _panel([
    Row(
      children: [
        Icon(LucideIcons.info, size: 16, color: Nova.amber),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            named(
              t(
                '现在只能看到你选的 ${_number(photos.total)} 张',
                'NearSide sees only the ${_number(photos.total)} you picked',
              ),
            ),
            style: TextStyle(
              color: Nova.amber,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
    _note(
      t(
        '你在系统里只允许了部分照片，所以「照片里的你」只基于这些照片。',
        'iOS allows only some photos, so “You in photos” is based on those alone.',
      ),
    ),
    Row(
      spacing: 10,
      children: [
        Expanded(
          child: FilledButton.tonal(
            key: const ValueKey('photos.manage'),
            style: FilledButton.styleFrom(
              backgroundColor: Nova.wash,
              foregroundColor: Nova.accentInk,
              minimumSize: const Size(0, 44),
            ),
            onPressed: () => unawaited(photos.native.manageLimited()),
            child: Text(t('管理已选照片', 'Manage selection')),
          ),
        ),
        Expanded(
          child: FilledButton.tonal(
            key: const ValueKey('photos.allow_all'),
            style: FilledButton.styleFrom(
              backgroundColor: Nova.inset,
              foregroundColor: Nova.text,
              minimumSize: const Size(0, 44),
            ),
            onPressed: onOpenSettings,
            child: Text(t('允许全部', 'Allow all')),
          ),
        ),
      ],
    ),
  ]);

  Widget _progress() {
    final paused = switch (photos.paused) {
      PhotoPause.lowPower => t(
        '低电量模式下先停一停，充上电再接着看。',
        'Paused in Low Power Mode. It goes on once you charge.',
      ),
      PhotoPause.thermal => t(
        '手机有点热，先停一停。',
        'Paused while the phone cools down.',
      ),
      PhotoPause.background => t(
        '回到 NearSide 时接着看。',
        'Goes on when you’re back in NearSide.',
      ),
      null => null,
    };
    final share = photos.total == 0 ? 0.0 : photos.seen / photos.total;
    return _panel([
      Row(
        children: [
          Expanded(
            child: Text(
              t(
                '已看 ${_number(photos.seen)} / ${_number(photos.total)} 张',
                '${_number(photos.seen)} of ${_number(photos.total)} seen',
              ),
              style: TextStyle(color: Nova.text, fontSize: 16),
            ),
          ),
          if (photos.done)
            Text(
              t('完成', 'Done'),
              style: TextStyle(
                color: Nova.ok,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            )
          else if (photos.running)
            const CupertinoActivityIndicator(radius: 7),
        ],
      ),
      ClipRRect(
        borderRadius: BorderRadius.circular(2),
        child: LinearProgressIndicator(
          value: share,
          minHeight: 4,
          backgroundColor: Nova.inset,
          color: Nova.accent,
        ),
      ),
      _note(
        paused ?? t('有新照片时，下次打开会接着看。', 'New photos are picked up next time.'),
      ),
    ]);
  }

  Widget _uses() => Container(
    margin: const EdgeInsets.symmetric(horizontal: 16),
    decoration: BoxDecoration(
      color: Nova.cell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        NovaTile(
          title: t('标签、日期和数量', 'Labels, dates and counts'),
          subtitle: Text(
            t('例如「湖、日落 · 11月20日 · 23 张」', 'e.g. “lake, sunset · Nov 20 · 23”'),
          ),
          trailing: Text(
            t('始终', 'Always'),
            style: TextStyle(color: Nova.secondary, fontSize: 13),
          ),
        ),
        NovaTile(
          key: const ValueKey('photos.places'),
          title: t('地点名称', 'Place names'),
          subtitle: Text(
            t(
              '到区县或景点；查询时只发粗略坐标给 Apple',
              'District or landmark; Apple gets only a rough location',
            ),
          ),
          trailing: CupertinoSwitch(
            value: photos.index.usePlaces,
            activeTrackColor: Nova.accent,
            onChanged: (value) => unawaited(photos.setUsePlaces(value)),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => NovaPage(
    title: t('相册', 'Photos'),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([photos, photos.index]),
        builder: (context, _) => ListView(
          padding: const EdgeInsets.only(top: 10, bottom: 32),
          children: [
            if (photos.access == PhotoAccess.limited) _limited(),
            _header(t('整理进度', 'Progress')),
            _progress(),
            _header(t('用哪些信息', 'What is used')),
            _uses(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Text(
                t(
                  '照片和视频只在这台手机上分析，不会上传。查地名时会把坐标发给 Apple，关掉上面的开关就不会。',
                  'Photos and videos are analyzed on this phone and never uploaded. Naming places sends coordinates to Apple; turn the switch off to stop that.',
                ),
                style: TextStyle(
                  color: Nova.tertiary,
                  fontSize: 13,
                  height: 1.5,
                ),
              ),
            ),
            const SizedBox(height: 18),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: Nova.cell,
                borderRadius: BorderRadius.circular(NovaRadius.panel),
              ),
              child: TextButton(
                key: const ValueKey('photos.disconnect'),
                style: TextButton.styleFrom(
                  foregroundColor: Nova.red,
                  minimumSize: const Size.fromHeight(52),
                ),
                onPressed: () async {
                  await photos.clear();
                  if (context.mounted) Navigator.of(context).maybePop();
                },
                child: Text(
                  t('断开并清除已整理的标签', 'Disconnect and clear the labels'),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
