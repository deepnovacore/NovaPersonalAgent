import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/app.dart';

void main() {
  ({String hint, bool connect}) hint({
    bool restored = true,
    bool configured = true,
    bool authorized = true,
    bool syncing = false,
    required String language,
  }) => profileEmptyHint(
    restored: restored,
    configured: configured,
    authorized: authorized,
    syncing: syncing,
    language: language,
  );

  test('unrestored local data says it is still opening', () {
    for (final (language, copy) in [
      ('zh', '正在读取本机资料…'),
      ('en', 'Opening local data…'),
    ]) {
      final result = hint(restored: false, language: language);
      expect(result.hint, copy);
      expect(result.connect, false);
    }
  });

  test('without Feishu the phone\'s own sources are named first', () {
    for (final (language, copy) in [
      ('zh', '和我聊聊，或记下日程和事项，我会自动整理到这里。也可以在连接器里接入更多数据源。'),
      (
        'en',
        'Chat with me or add events and items, and I’ll organize them here. You can connect more sources in Connectors.',
      ),
    ]) {
      final result = hint(configured: false, language: language);
      expect(result.hint, copy);
      expect(result.connect, true);
    }
  });

  test('expired authorization asks to reconnect', () {
    for (final (language, copy) in [
      ('zh', '数据源授权已失效，重新连接后会自动整理。'),
      ('en', 'A connected source expired. Reconnect to resume organizing.'),
    ]) {
      final result = hint(authorized: false, language: language);
      expect(result.hint, copy);
      expect(result.connect, true);
    }
  });

  test('active sync explains that organizing waits for it', () {
    for (final (language, copy) in [
      ('zh', '正在同步数据，完成后会自动整理。'),
      ('en', 'Syncing data; updates will appear when it finishes.'),
    ]) {
      final result = hint(syncing: true, language: language);
      expect(result.hint, copy);
      expect(result.connect, false);
    }
  });

  test('a connected space with nothing showable explains Space isolation', () {
    for (final (language, copy) in [
      ('zh', '还没有可显示的近况。资料按 Space 隔离，其他 Space 的记录不会出现在这里。'),
      (
        'en',
        'No updates available yet. Data is per-Space; records from other Spaces are not shown here.',
      ),
    ]) {
      final result = hint(language: language);
      expect(result.hint, copy);
      expect(result.connect, false);
    }
  });

  test('the first applicable reason wins', () {
    expect(
      hint(
        restored: false,
        configured: false,
        authorized: false,
        language: 'zh',
      ).hint,
      '正在读取本机资料…',
    );
    expect(
      hint(
        configured: false,
        authorized: false,
        syncing: true,
        language: 'zh',
      ).hint,
      '和我聊聊，或记下日程和事项，我会自动整理到这里。也可以在连接器里接入更多数据源。',
    );
    expect(
      hint(authorized: false, syncing: true, language: 'zh').hint,
      '数据源授权已失效，重新连接后会自动整理。',
    );
  });
}
