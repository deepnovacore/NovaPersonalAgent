import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:shared_preferences/shared_preferences.dart';

import '../space/space_identity.dart';
import '../space/space_storage.dart';

/// Preference key holding what the assistant calls the user, standalone.
const userNamePreferenceKey = 'nova.user_name';
const userNameMax = 20;

bool _cjk(String char) => char.isNotEmpty && char.codeUnitAt(0) >= 0x2E80;

/// A name the user can be called by: 1–20 characters, letters (any script),
/// digits and a few joiners; never a sentence, markup or control text.
bool userNameValid(String name) {
  final value = name.trim();
  return value.isNotEmpty &&
      value.characters.length <= userNameMax &&
      RegExp(
        r"^[\p{L}\p{N}][\p{L}\p{N}\p{M} ·.'_-]*$",
        unicode: true,
      ).hasMatch(value);
}

/// What the shell in front calls the user: the standalone [UserNameStore].
/// Empty until known. Copy that is not handed a name (the 我的 tab,
/// 「关于你」) reads it.
String activeUserName = '';

/// Timeline and profile text names its owner by this token, so a new form
/// of address needs no regeneration.
const userToken = '{user}';

/// [value] with every [userToken] swapped for what the assistant calls the
/// user ([name], else [activeUserName]), or 你 when none is set. Maps and
/// lists are copied only where a string changes; a copied map is a
/// `Map<String, dynamic>`, as decoded JSON is.
T addressUser<T>(T value, [String? name]) {
  final called = (name ?? activeUserName).trim();
  final address = called.isEmpty ? '你' : called;
  Object? walk(Object? item) {
    if (item is String) {
      return item.contains(userToken)
          ? item.replaceAll(userToken, address)
          : item;
    }
    if (item is List) {
      final out = [for (final entry in item) walk(entry)];
      for (var i = 0; i < out.length; i++) {
        if (!identical(out[i], item[i])) return out;
      }
      return item;
    }
    if (item is Map) {
      var changed = false;
      final out = <String, dynamic>{};
      for (final MapEntry(:key, :value) in item.entries) {
        final next = walk(value);
        changed |= !identical(next, value);
        out['$key'] = next;
      }
      return changed ? out : item;
    }
    return item;
  }

  return walk(value) as T;
}

/// 「关于小雨」 once the user's name is known, 「关于你」 before.
String aboutUserTitle(String language, [String? name]) {
  final value = (name ?? activeUserName).trim();
  if (language != 'zh') return value.isEmpty ? 'About you' : 'About $value';
  if (value.isEmpty) return '关于你';
  return value.characters.any(_cjk) ? '关于$value' : '关于 $value';
}

/// [name] when it fits a bottom tab (up to 4 CJK characters or 8 Latin
/// ones), otherwise null and the tab keeps its own label.
String? tabUserName(String name) {
  final value = name.trim();
  if (value.isEmpty) return null;
  final chars = value.characters;
  return chars.any(_cjk)
      ? (chars.length <= 4 ? value : null)
      : (chars.length <= 8 ? value : null);
}

/// Words that follow 我是 / 我叫 without being a name; a Chinese run that
/// starts with one of these is a sentence, not a name.
const _notNames = {
  '学生',
  '老师',
  '医生',
  '程序员',
  '工程师',
  '设计师',
  '产品',
  '新人',
  '新手',
  '谁',
  '说',
  '想',
  '觉得',
  '在',
  '要',
  '不',
  '没',
  '刚',
  '来',
  '问',
  '真',
  '你',
  '他',
  '她',
  '它',
  '我',
  '这',
  '那',
  '一',
  '个',
  '男',
  '女',
  '中国',
  '本人',
  '用户',
  '客户',
  '妈妈',
  '爸爸',
  '老板',
  '同学',
  '朋友',
  '外卖',
  '车',
  'a',
  'an',
  'the',
  'not',
  'just',
  'here',
  'fine',
  'good',
  'ok',
  'okay',
  'sorry',
  'back',
  'new',
  'tired',
  'busy',
  'trying',
  'going',
  'looking',
  'from',
  'in',
  'at',
  'so',
  'really',
  'very',
  'sure',
  'done',
  'ready',
};

/// Characters a name never has but a sentence does: 我叫了外卖, 我是来问的.
final _sentence = RegExp(r'[了的吗么呢过着得地很也都就还]');

const _name = r'([\p{Script=Han}]+|[A-Za-z][A-Za-z.\-]*)';
// Not after 你/别/不要/谁 or another person: 你叫我干嘛, 别叫我宝宝 and
// 她叫我小王 are not the user naming themself.
final _zhAsk = RegExp(
  r'(?<![你别谁要用他她它们妈爸哥姐弟妹])(?:我叫|叫我|我的名字是|我的名字叫|喊我|称呼我为?)\s*' + _name,
  unicode: true,
);
final _zhIam = RegExp(
  r'^(?:嗯|好|你好|hi|hello)?[，,\s]*我是\s*' + _name,
  unicode: true,
  caseSensitive: false,
);
final _en = RegExp(
  r"(?<!don't |do not |never )\b(?:my name is|my name's|i'm called)\s+([A-Za-z][A-Za-z.\-]*)",
  caseSensitive: false,
);
// 「call me」 is also a request to phone: the name has to end the clause
// ("call me Alex", "call me Alex please"), so "call me when you arrive" is
// not one.
final _enCall = RegExp(
  r"(?<!don't |do not |never |she |he |they )\bcall me\s+([A-Za-z][A-Za-z.\-]*)\s*(?:$|[.!,;]|\s+(?:please|instead|from now on)\b)",
  caseSensitive: false,
);
final _enIam = RegExp(
  r"^(?:hi|hello|hey)?[,\s]*(?:i am|i'm)\s+([A-Za-z][A-Za-z.\-]*)\s*[.!,]?\s*$",
  caseSensitive: false,
);
const _zhTails = ['就好', '就行', '就可以', '吧', '啊', '呀', '哦', '哈', '噢'];

/// The name the user gives in [message], or null. Explicit forms only (我叫,
/// 叫我, 我的名字是, call me, my name is); a bare 我是 / I'm counts only right
/// after the assistant asked for a name ([askedName]), where it is an answer
/// rather than a description. Anything that could be a sentence is left
/// alone: a wrong name costs more than asking again.
String? userNameFrom(String message, {bool askedName = false}) {
  final text = message.trim();
  if (text.isEmpty || text.length > 120) return null;
  String? found;
  for (final pattern in [
    _zhAsk,
    _en,
    _enCall,
    if (askedName) ...[_zhIam, _enIam],
  ]) {
    final match = pattern.firstMatch(text);
    if (match != null) {
      found = match[1];
      break;
    }
  }
  if (found == null) return null;
  var name = found.trim();
  final han = name.characters.any(_cjk);
  if (han) {
    for (final tail in _zhTails) {
      if (name.length > tail.length && name.endsWith(tail)) {
        name = name.substring(0, name.length - tail.length);
        break;
      }
    }
    // Chinese names are two to four characters; a longer run runs on into
    // the sentence (我叫林小雨今天很累).
    if (name.length < 2 || name.length > 4 || _sentence.hasMatch(name)) {
      return null;
    }
    if (_notNames.any(
      (stop) => stop.characters.any(_cjk) && name.startsWith(stop),
    )) {
      return null;
    }
  } else {
    name = name.replaceAll(RegExp(r'[.\-]+$'), '');
    if (name.isEmpty ||
        name.length > userNameMax ||
        _notNames.contains(name.toLowerCase())) {
      return null;
    }
    // Names are written capitalised; "call me later" is not a name.
    name = name[0].toUpperCase() + name.substring(1);
    if (const {
      'Later',
      'Back',
      'Soon',
      'Tomorrow',
      'Now',
      'Anything',
      'Whatever',
    }.contains(name)) {
      return null;
    }
  }
  return userNameValid(name) ? name : null;
}

/// Whether [reply] asks what to call the user (the opening does). Questions
/// only: "I already know your name" asks nothing.
bool askedForUserName(String reply) => RegExp(
  r"怎么称呼你|该叫你什么|叫你什么好|你叫什么名字|what should i call you|what can i call you|what do i call you|what(?: is|’s|'s) your name",
  caseSensitive: false,
).hasMatch(reply);

/// What the assistant calls the user in the standalone Space on screen;
/// each Space keeps its own. Connected to a Space, the Host's
/// `identity.user_name` is the one that counts and this copy is not
/// consulted.
class UserNameStore extends ChangeNotifier {
  UserNameStore({Future<SharedPreferences> Function()? preferences})
    : _preferences = preferences ?? SharedPreferences.getInstance;

  static UserNameStore get shared =>
      _shared ??= UserNameStore()..load(space: SpaceStorage.active);
  static UserNameStore? _shared;
  @visibleForTesting
  static set debugShared(UserNameStore? value) => _shared = value;

  final Future<SharedPreferences> Function() _preferences;
  String _name = '';
  bool _loaded = false;
  SpaceRecord? _space;

  String get _key => spaceIdentityKey(userNamePreferenceKey, _space);
  Future<void> _tail = Future.value();

  /// Empty until the user has said what to call them.
  String get name => _name;

  /// The name a chat just saved, for the receipt under it (「以后叫你小雨 ·
  /// 改」); null once it is dismissed or the next message is sent.
  final receipt = ValueNotifier<String?>(null);

  /// The conversation the receipt belongs to; other chats do not show it.
  String? receiptConversation;

  /// Saves a name the chat found or the model was told, and shows the
  /// receipt in [conversationId] when it changed anything.
  Future<void> setFromChat(String name, {String? conversationId}) async {
    final space = _space;
    final previous = await set(name);
    // A Space switched to meanwhile shows no receipt for another's name.
    if (previous != name.trim() && space?.id == _space?.id) {
      receiptConversation = conversationId;
      receipt.value = name.trim();
    }
  }

  @override
  void dispose() {
    receipt.dispose();
    super.dispose();
  }

  bool get loaded => _loaded;

  /// Reads the name of [space] (the one already loaded when omitted).
  Future<void> load({SpaceRecord? space}) {
    if (space != null && space.id != _space?.id) {
      _space = space;
      _name = '';
      _loaded = false;
      receipt.value = null;
    }
    final scope = _space;
    final run = _tail.then((_) async {
      if (scope?.id != _space?.id) return;
      try {
        await migrateIdentityToSpace(scope);
        final saved = (await _preferences()).getString(_key);
        _name = saved != null && userNameValid(saved) ? saved.trim() : '';
      } catch (_) {
        _name = '';
      }
      _loaded = true;
      notifyListeners();
    });
    _tail = run;
    return run;
  }

  /// Saves [name] (empty clears it) and returns the one it replaced, for
  /// undo. Writes run one at a time.
  Future<String> set(String name) {
    final value = name.trim();
    if (value.isNotEmpty && !userNameValid(value)) {
      return Future.error(ArgumentError.value(name, 'name'));
    }
    // The Space on screen when asked owns the name, even if another one is
    // loaded before the write runs.
    final space = _space;
    final key = _key;
    bool current() => space?.id == _space?.id;
    final run = _tail.then((_) async {
      final previous = current() ? _name : value;
      final preferences = await _preferences();
      if (value.isEmpty) {
        await preferences.remove(key);
      } else {
        await preferences.setString(key, value);
      }
      if (current()) {
        _name = value;
        notifyListeners();
      }
      return previous;
    });
    _tail = run.then((_) {}, onError: (Object _) {});
    return run;
  }
}
