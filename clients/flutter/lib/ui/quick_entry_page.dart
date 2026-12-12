import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'components.dart';
import 'theme.dart';
import '../persona/persona.dart' show named;

/// 「分享到 NearSide」: how to hand things to NearSide from anywhere on an iPhone,
/// as steps only. Sharing needs no setup; the back tap is one gesture.
/// Android has neither Shortcuts nor Back Tap: there it is the share sheet
/// and the launcher icon's 「发给 NearSide」, which sends what was copied.
class QuickEntryPage extends StatelessWidget {
  const QuickEntryPage({super.key, this.language = 'zh'});
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  Widget _step(int number, IconData icon, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
    child: Row(
      children: [
        DecoratedBox(
          decoration: BoxDecoration(color: Nova.wash, shape: BoxShape.circle),
          child: SizedBox.square(
            dimension: 24,
            child: Center(
              child: Text(
                '$number',
                style: TextStyle(
                  color: Nova.accentInk,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        NovaIconTile(icon),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: Nova.text, fontSize: 15, height: 1.4),
          ),
        ),
      ],
    ),
  );

  Widget _steps(String header, List<(IconData, String)> steps) => NovaSection(
    header: header,
    surface: Nova.sheetCell,
    children: [
      for (var i = 0; i < steps.length; i++)
        _step(i + 1, steps[i].$1, steps[i].$2),
    ],
  );

  @override
  Widget build(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.android ? _android() : _ios();

  Widget _android() => NovaPage(
    title: t('分享到 NearSide', 'Share to NearSide'),
    body: ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 32),
      children: [
        _steps(t('从任意 App', 'From any app'), [
          (
            LucideIcons.share2,
            t('点「分享」，截屏后也能分享', 'Tap Share; screenshots can be shared too'),
          ),
          (LucideIcons.send, t('在分享面板里选 NearSide', 'Choose NearSide')),
          (
            LucideIcons.messageCircle,
            named(t('NearSide 打开就开始办', 'NearSide opens and gets on it')),
          ),
        ]),
        const SizedBox(height: 14),
        _steps(t('长按 NearSide 图标', 'Long-press the NearSide icon'), [
          (
            LucideIcons.copy,
            t('先复制文字、链接或图片', 'Copy text, a link or a picture'),
          ),
          (
            LucideIcons.pointer,
            t('长按图标，点「发给 NearSide」', 'Long-press it and tap Send to NearSide'),
          ),
        ]),
      ],
    ),
  );

  Widget _ios() => NovaPage(
    title: t('分享到 NearSide', 'Share to NearSide'),
    body: ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 32),
      children: [
        _steps(t('从任意 App', 'From any app'), [
          (
            LucideIcons.share,
            t('点「分享」，或截屏后点缩略图', 'Tap Share, or tap a screenshot’s thumbnail'),
          ),
          (
            LucideIcons.ellipsis,
            t('第一次：点「更多」，加上 NearSide', 'First time: tap More and add NearSide'),
          ),
          (
            LucideIcons.send,
            t(
              '选 NearSide，想说的写一句',
              'Choose NearSide and add a line if you like',
            ),
          ),
          (
            LucideIcons.bell,
            named(t('点开通知，NearSide 已经在办', 'Open the notification; NearSide is on it')),
          ),
        ]),
        const SizedBox(height: 14),
        _steps(t('敲两下手机背面', 'Double-tap the back'), [
          (
            LucideIcons.squareStack,
            t(
              '「快捷指令」新建：截屏 → 发给 NearSide',
              'In Shortcuts: Take Screenshot → Send to NearSide',
            ),
          ),
          (
            LucideIcons.pointer,
            t(
              '设置 › 辅助功能 › 触控 › 轻点背面 › 轻点两下，选它',
              'Settings › Accessibility › Touch › Back Tap › Double Tap, pick it',
            ),
          ),
        ]),
      ],
    ),
  );
}
