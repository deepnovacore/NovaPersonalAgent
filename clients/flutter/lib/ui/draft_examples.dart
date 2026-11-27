import 'dart:math';

/// Whole sentences put into the main chat when the user starts a to-do, or
/// starts or changes a goal or idea. Nothing is sent: the user reads the line, changes it if they
/// like, and sends it to Nova themselves.
abstract final class DraftExamples {
  static const _prefix = {
    'goal': {'zh': '帮我定个目标：', 'en': 'Help me set a goal: '},
    'idea': {'zh': '记个想法：', 'en': 'Note down an idea: '},
    'todo': {'zh': '记个待办：', 'en': 'Remind me to '},
  };

  static const examples = {
    'goal': {
      'zh': [
        '三个月内跑完半马',
        '今年读完 12 本书',
        '每周至少锻炼三次',
        '半年内存下两万块',
        '三个月内能用英语日常聊天',
        '每天 11 点前睡觉，坚持一个月',
        '年底前学会游泳',
        '这个季度减重 5 公斤',
        '两个月内做好自己的小网站',
        '每周给家里打一次电话',
        '半年内拿到驾照',
        '每天练 20 分钟吉他，坚持到年底',
      ],
      'en': [
        'run a half marathon within three months',
        'read 12 books this year',
        'work out at least three times a week',
        'build a three-month emergency fund this year',
        'hold a casual conversation in Spanish within three months',
        'be in bed before 11 pm every night for a month',
        'learn to swim by the end of the year',
        'lose 5 kg this quarter',
        'build my own small website within two months',
        'call my family once a week',
        'get my driving licence within six months',
        'practise guitar 20 minutes a day until the end of the year',
      ],
    },
    'todo': {
      'zh': [
        '明天下午三点去取快递',
        '周五前交季度报告',
        '今晚八点给妈妈打电话',
        '周六上午去超市买菜',
        '下周一前续交房租',
        '明早出门前带上雨伞',
        '这周末把衣柜整理一下',
        '周三晚上去健身房',
        '月底前约牙医洗牙',
        '明天中午前回复客户邮件',
        '后天给车加油',
        '下班路上买一束花',
      ],
      'en': [
        'pick up the parcel at 3 pm tomorrow',
        'hand in the quarterly report by Friday',
        'call Mum at 8 tonight',
        'do the grocery shopping on Saturday morning',
        'pay the rent before next Monday',
        'take an umbrella when I leave tomorrow morning',
        'tidy the wardrobe this weekend',
        'go to the gym on Wednesday evening',
        'book a dental cleaning before the end of the month',
        'reply to the client email by noon tomorrow',
        'fill up the car the day after tomorrow',
        'buy flowers on the way home from work',
      ],
    },
    'idea': {
      'zh': [
        '周末试试手冲咖啡',
        '在阳台种点香草',
        '找个周末去附近爬山',
        '学做一道家乡菜',
        '把手机里的旧照片整理成相册',
        '试试每天写三行日记',
        '带爸妈去一次短途旅行',
        '给书架上没读的书列个清单',
        '学几句日语，下次旅行用',
        '周末去逛逛本地博物馆',
        '早起看一次日出',
        '给老朋友写封信',
      ],
      'en': [
        'try pour-over coffee this weekend',
        'grow some herbs on the balcony',
        'hike a nearby trail one weekend',
        'learn to cook a dish from my hometown',
        'turn my old phone photos into an album',
        'try writing three lines of journal a day',
        'take my parents on a short trip',
        'list the unread books on my shelf',
        'learn a few Japanese phrases for my next trip',
        'visit a local museum this weekend',
        'get up early to watch a sunrise',
        'write a letter to an old friend',
      ],
    },
  };

  static final _last = <String, int>{};
  static final _random = Random();

  static String _language(String language) => language == 'zh' ? 'zh' : 'en';

  /// A random example for [kind] (`todo`, `goal` or `idea`), never the one picked
  /// last time for the same kind and language.
  static String pick(String kind, String language, {Random? random}) {
    final lang = _language(language);
    final list = examples[kind]![lang]!;
    final key = '$kind:$lang', previous = _last[key];
    var index = (random ?? _random).nextInt(
      previous == null ? list.length : list.length - 1,
    );
    if (previous != null && index >= previous) index++;
    _last[key] = index;
    return '${_prefix[kind]![lang]}${list[index]}';
  }

  /// The start of a request to change [title]; the user finishes it.
  static String edit(String kind, String title, String language) =>
      _language(language) == 'zh'
      ? '把${kind == 'goal' ? '目标' : '想法'}「$title」改成：'
      : 'Change the ${kind == 'goal' ? 'goal' : 'idea'} “$title” to: ';
}
