import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/tool_step.dart';

void main() {
  testWidgets(
    'tool steps distinguish completed rejected and cancelled safely',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                ToolStep(name: 'file_write', status: 'completed'),
                ToolStep(name: 'shell_execute', status: 'rejected'),
                ToolStep(name: 'web_fetch', status: 'cancelled'),
                ToolStep(name: '', status: 'outcome_unknown'),
              ],
            ),
          ),
        ),
      );
      expect(find.text('写入文件 · 已完成'), findsOneWidget);
      expect(find.text('执行命令 · Nova 未执行'), findsOneWidget);
      expect(find.text('读取网页 · 已取消'), findsOneWidget);
      expect(find.text('使用工具 · 无法确认结果'), findsOneWidget);
      await tester.tap(find.text('写入文件 · 已完成'));
      await tester.pumpAndSettle();
      expect(find.textContaining('file_write'), findsOneWidget);
    },
  );
}
