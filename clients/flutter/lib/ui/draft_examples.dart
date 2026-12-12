import 'dart:math';

/// Whole sentences put into the main chat when the user starts a to-do, or
/// starts or changes a goal or idea. Nothing is sent: the user reads the line, changes it if they
/// like, and sends it to NearSide themselves.
abstract final class DraftExamples {
  static const _prefix = {
    'goal': {'zh': '帮我定个目标：', 'en': 'Help me set a goal: '},
    'idea': {'zh': '记个想法：', 'en': 'Note down an idea: '},
    'todo': {'zh': '记个待办：', 'en': 'Remind me to '},
  };

  static const examples = {
    // A goal, how to help along and when to check in: a goal alone gave
    // NearSide nothing to do between now and the deadline.
    'goal': {
      'zh': [
        '三个月内跑完半马，每周帮我排好训练，周日晚上问问我跑了多少',
        '今年读完 12 本书，每月初帮我挑一本，月底问我读到哪了',
        '每周至少锻炼三次，周一帮我把三次排进日程，周五看看完成了几次',
        '半年内存下两万块，每周日帮我对一下这周花了多少',
        '三个月内能用英语日常聊天，每天给我一个练习话题，周末陪我聊十分钟看看进步',
        '每天 11 点前睡觉，坚持一个月，每晚 10:30 提醒我收手机，第二天早上问我几点睡的',
        '年底前学会游泳，帮我找附近的课，每次课后问问我学到哪一步',
        '这个季度减重 5 公斤，帮我定每周的饮食和运动，每周一早上问我体重',
        '两个月内做好自己的小网站，帮我拆成每周的小步骤，每周五看看进度',
        '每周给家里打一次电话，周六晚上提醒我，打完问问家里都好吗',
        '半年内拿到驾照，帮我排好每个科目的练习，每次考完问问我过了没',
        '每天练 20 分钟吉他，坚持到年底，每天晚饭后提醒我，每周问我学会了哪首',
      ],
      'en': [
        'run a half marathon within three months; plan my training each week and ask on Sunday night how far I ran',
        'read 12 books this year; pick one for me at the start of each month and ask at month end how far I got',
        'work out at least three times a week; put three sessions in my calendar on Monday and check on Friday how many I did',
        'save a three-month emergency fund this year; every Sunday go over what I spent that week with me',
        'hold a casual conversation in Spanish within three months; give me a practice topic each day and check my progress in a ten-minute chat every weekend',
        'be in bed before 11 pm every night for a month; remind me at 10:30 to put my phone away and ask the next morning when I slept',
        'learn to swim by the end of the year; find a class nearby and ask after each lesson what I learned',
        'lose 5 kg this quarter; set a weekly plan for food and exercise and ask my weight every Monday morning',
        'build my own small website within two months; break it into weekly steps and check my progress every Friday',
        'call my family once a week; remind me on Saturday evening and ask afterwards how everyone is',
        'get my driving license within six months; plan my practice for each test and ask afterwards whether I passed',
        'practice guitar 20 minutes a day until the end of the year; remind me after dinner and ask each week which song I learned',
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
        'call Mom at 8 tonight',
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
