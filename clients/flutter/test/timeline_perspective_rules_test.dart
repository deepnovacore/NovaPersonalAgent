import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/timeline_brief.dart';

void main() {
  test("the perspective rules name ownership and the user's own replies", () {
    // Kept word for word with runtime/src/model/timeline-perspective.ts.
    expect(timelinePerspectiveRules, contains('来源全是他人之间的讨论'));
    expect(timelinePerspectiveRules, contains('用户回答别人的问题、提供信息或表示确认'));
    // Ownership narrows relevance but keeps its one exception: others' work
    // that the source says lands on the user.
    expect(timelinePerspectiveRules, contains('才按上面的相关性保留'));
  });

  test('cards are written with absolute dates only (07)', () {
    // Kept in step with the compose rules in runtime/src/model/personal-writer.ts.
    expect(
      timelineEntryInstructions,
      contains('禁止写今天、昨天、明天、近两天、几天前、距今多久这类相对说法'),
    );
  });
}
