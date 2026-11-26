import 'package:flutter/cupertino.dart';

import 'components.dart';
import 'theme.dart';

/// How to hand things to Nova from anywhere on an iPhone. Sharing needs no
/// setup; the screenshot shortcut is for people who want one gesture.
class QuickEntryPage extends StatelessWidget {
  const QuickEntryPage({super.key, this.language = 'zh'});
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;

  Widget _steps(List<String> steps) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '${i + 1}. ${steps[i]}',
              style: TextStyle(color: Nova.text, fontSize: 15, height: 1.4),
            ),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => NovaPage(
    title: t('更快交给 Nova', 'Send to Nova faster'),
    body: ListView(
      padding: const EdgeInsets.only(top: 8, bottom: 32),
      children: [
        NovaSection(
          header: t('分享，不用设置', 'Share, no setup'),
          footer: t(
            '第一次用时，在分享面板最右边点“更多”，把 Nova 加进来。',
            'The first time, tap More at the end of the share row and add Nova.',
          ),
          children: [
            _steps([
              t(
                '截屏后点左下角的缩略图，或在任意 App 里点“分享”。',
                'Take a screenshot and tap its thumbnail, or tap Share in any app.',
              ),
              t('选 Nova，想说什么可以写一句。', 'Choose Nova and add a line if you like.'),
              t(
                '点开通知，Nova 已经在处理了。',
                'Tap the notification; Nova is already on it.',
              ),
            ]),
          ],
        ),
        const SizedBox(height: 14),
        NovaSection(
          header: t(
            '敲两下背面就截屏发给 Nova',
            'Double-tap the back to send a screenshot',
          ),
          footer: t(
            '有操作按钮的 iPhone，也可以在“设置 › 操作按钮 › 快捷指令”里选这条快捷指令。',
            'On an iPhone with an Action Button, you can also pick this shortcut under Settings › Action Button › Shortcut.',
          ),
          children: [
            _steps([
              t(
                '打开“快捷指令”App，新建快捷指令，添加“截屏”。',
                'Open Shortcuts, create a shortcut and add Take Screenshot.',
              ),
              t(
                '再添加“发给 Nova”，把“内容”设为上一步的截屏。',
                'Add Send to Nova and set Content to the screenshot from the step before.',
              ),
              t(
                '打开“设置 › 辅助功能 › 触控 › 轻点背面”，把“轻点两下”设为这条快捷指令。',
                'Open Settings › Accessibility › Touch › Back Tap and set Double Tap to this shortcut.',
              ),
            ]),
          ],
        ),
      ],
    ),
  );
}
