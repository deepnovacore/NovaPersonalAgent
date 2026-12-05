import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/context/profile_stage_events.dart';
import 'package:nova_mobile/ui/progress_phrases.dart';

void main() {
  String? zh(ProfileStageEvent event) => progressPhrase(event, 'zh');
  String? en(ProfileStageEvent event) => progressPhrase(event, 'en');

  test('reading names the source, with its count when known', () {
    const plain = ProfileStageEvent('reading', source: '日历与提醒');
    expect(zh(plain), '正在看你的日历与提醒…');
    expect(
      en(const ProfileStageEvent('reading', source: 'Calendar')),
      'Looking at your Calendar…',
    );
    const counted = ProfileStageEvent('reading', source: '对话', count: 12);
    expect(zh(counted), '在翻对话，有 12 条');
    expect(
      en(const ProfileStageEvent('reading', source: 'Conversations', count: 1)),
      'Going through Conversations: 1 item',
    );
    expect(zh(const ProfileStageEvent('reading')), isNull);
  });

  test('host cards say how many were put up first', () {
    const event = ProfileStageEvent('host_cards', source: '日历与提醒', count: 3);
    expect(zh(event), '日历与提醒里有 3 件事，先放上来了');
    expect(
      en(const ProfileStageEvent('host_cards', source: 'Calendar', count: 3)),
      '3 things from Calendar, added first',
    );
    expect(
      zh(const ProfileStageEvent('host_cards', source: '事项')),
      '事项里的事先放上来了',
    );
    expect(zh(const ProfileStageEvent('host_cards', count: 2)), isNull);
  });

  test('observing counts finished parts', () {
    const event = ProfileStageEvent('observing', done: 3, total: 8, count: 40);
    expect(zh(event), '读完 3/8 段');
    expect(en(event), 'Read 3 of 8 parts');
    expect(zh(const ProfileStageEvent('observing', done: 1)), isNull);
  });

  test('profile items quote at most two labels, shortened', () {
    const event = ProfileStageEvent(
      'profile_items',
      count: 3,
      labels: ['装机', '显卡电源', '本地模型'],
    );
    expect(zh(event), '记下了「装机」「显卡电源」');
    expect(
      en(
        const ProfileStageEvent(
          'profile_items',
          labels: ['GPU power', 'Home lab', 'Third'],
        ),
      ),
      'Noted “GPU power”, “Home lab”',
    );
    expect(
      zh(
        const ProfileStageEvent('profile_items', labels: ['一个特别特别长的兴趣名字超出界限']),
      ),
      '记下了「一个特别特别长的兴趣名字…」',
    );
    expect(
      zh(const ProfileStageEvent('profile_items', count: 2, labels: ['  '])),
      '记下了 2 条',
    );
    expect(zh(const ProfileStageEvent('profile_items')), isNull);
  });

  test('stages without fields have fixed sentences', () {
    for (final (stage, zhText, enText) in [
      ('profile_compacting', '在把这些理一理…', 'Tidying this up…'),
      (
        'timeline_selecting',
        '在挑值得放进时间线的事…',
        'Picking what belongs on the timeline…',
      ),
      ('timeline_reviewing', '快好了，再核对一下日期', 'Almost done, checking the dates'),
    ]) {
      expect(zh(ProfileStageEvent(stage, done: 0, total: 2)), zhText);
      expect(en(ProfileStageEvent(stage)), enText);
    }
  });

  test('timeline writing counts batches only when there are several', () {
    const event = ProfileStageEvent('timeline_writing', done: 1, total: 3);
    expect(zh(event), '在把第 2/3 批事排进时间线…');
    expect(en(event), 'Placing part 2 of 3 on the timeline…');
    expect(
      zh(const ProfileStageEvent('timeline_writing', done: 0, total: 1)),
      '在把这些事排进时间线…',
    );
    expect(
      en(const ProfileStageEvent('timeline_writing')),
      'Placing these on the timeline…',
    );
  });

  test('a placed card says its title, with its day when known', () {
    const dated = ProfileStageEvent(
      'timeline_card',
      date: '2026-11-20',
      labels: ['周末去了西湖'],
    );
    expect(zh(dated), '11月20日：周末去了西湖');
    expect(
      en(
        const ProfileStageEvent(
          'timeline_card',
          date: '2026-11-20',
          labels: ['Lake trip'],
        ),
      ),
      'Nov 20: Lake trip',
    );
    expect(
      zh(
        const ProfileStageEvent(
          'timeline_card',
          date: 'soon',
          labels: ['评审界面'],
        ),
      ),
      '排好了：评审界面',
    );
    expect(
      en(const ProfileStageEvent('timeline_card', labels: ['Review'])),
      'Placed: Review',
    );
    expect(zh(const ProfileStageEvent('timeline_card')), isNull);
  });

  test('done and unknown stages say nothing, whatever they carry', () {
    for (final event in const [
      ProfileStageEvent('done'),
      ProfileStageEvent(
        'model_output',
        source: '对话',
        count: 3,
        labels: ['原文内容'],
      ),
      ProfileStageEvent(''),
    ]) {
      expect(zh(event), isNull);
      expect(en(event), isNull);
    }
  });

  test('state sentences exist in both languages', () {
    expect(progressStatePhrase(ProgressState.later, 'zh'), '稍后接着整理');
    expect(
      progressStatePhrase(ProgressState.unfinished, 'zh'),
      '这次没整理完，下次打开接着来',
    );
    for (final state in ProgressState.values) {
      expect(progressStatePhrase(state, 'zh'), isNotEmpty);
      expect(progressStatePhrase(state, 'en'), isNotEmpty);
      expect(
        progressStatePhrase(state, 'en'),
        isNot(progressStatePhrase(state, 'zh')),
      );
    }
  });

  test('a failed round names the cause the user can act on', () {
    expect(failedRoundPhrase('model_http_429', 'zh'), contains('额度'));
    expect(failedRoundPhrase('insufficient_quota', 'zh'), contains('额度'));
    expect(failedRoundPhrase('model_http_401', 'zh'), contains('Key'));
    expect(failedRoundPhrase('model_timeout', 'zh'), contains('网络'));
    for (final code in [null, 'profile_no_progress', 'profile_run_failed']) {
      expect(
        failedRoundPhrase(code, 'zh'),
        progressStatePhrase(ProgressState.unfinished, 'zh'),
      );
    }
    for (final code in ['model_http_429', 'model_http_403', 'model_timeout']) {
      expect(
        failedRoundPhrase(code, 'en'),
        isNot(failedRoundPhrase(code, 'zh')),
      );
    }
  });

  test('stopped retries name an actionable cause and promise no retry', () {
    expect(stoppedCausePhrase('model_http_401', 'zh'), contains('Key'));
    expect(stoppedCausePhrase('model_http_429', 'en'), contains('Retry'));
    expect(stoppedCausePhrase('model_timeout', 'zh'), isNot(contains('自动')));
    expect(stoppedCausePhrase('profile_no_progress', 'zh'), isNull);
  });
}
