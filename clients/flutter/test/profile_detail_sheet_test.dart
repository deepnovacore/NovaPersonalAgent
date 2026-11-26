import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/profile/profile_detail_sheet.dart';
import 'package:nova_mobile/ui/profile/profile_view.dart';
import 'package:nova_mobile/ui/theme.dart';

void main() {
  testWidgets('a work item with only a title shows that title', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: const Scaffold(
          body: ProfileDetailSheet(
            item: ProfileItem(section: 'work', title: '周报', text: ''),
            title: '工作',
            language: 'zh',
          ),
        ),
      ),
    );
    expect(find.text('周报'), findsOneWidget);
    expect(find.textContaining('还没有介绍'), findsNothing);
  });

  testWidgets('a work item with text shows both', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: const Scaffold(
          body: ProfileDetailSheet(
            item: ProfileItem(section: 'work', title: '示例项目', text: '整理接口'),
            title: '工作',
            language: 'zh',
          ),
        ),
      ),
    );
    expect(find.text('示例项目\n整理接口'), findsOneWidget);
  });
}
