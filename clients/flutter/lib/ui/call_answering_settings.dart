import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../call/call_answering.dart';
import '../call/call_controller.dart';
import 'components.dart';
import 'theme.dart';

Future<void> showCallAnsweringSettings(
  BuildContext context,
  CallController calls, {
  required String language,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  clipBehavior: Clip.antiAlias,
  builder: (_) => FractionallySizedBox(
    heightFactor: .9,
    child: CallAnsweringSettings(calls: calls, language: language),
  ),
);

/// Letting Nova take calls for the owner. Nothing here makes Nova answer by
/// itself: each call still asks first.
class CallAnsweringSettings extends StatefulWidget {
  const CallAnsweringSettings({
    super.key,
    required this.calls,
    required this.language,
  });
  final CallController calls;
  final String language;
  @override
  State<CallAnsweringSettings> createState() => _CallAnsweringSettingsState();
}

class _CallAnsweringSettingsState extends State<CallAnsweringSettings> {
  CallAnsweringStatus? _status;
  String? _error;
  CallController get _calls => widget.calls;
  CallAnsweringConfig get _config => _calls.answering;
  String _t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final status = await _calls.platform.answeringStatus();
      if (mounted) setState(() => _status = status);
    } catch (_) {}
  }

  Future<void> _update(CallAnsweringConfig next) async {
    await _calls.setAnswering(next);
    await _refresh();
  }

  Future<void> _contacts() async {
    try {
      await _calls.platform.requestContactsPermission();
    } catch (_) {}
    await _refresh();
  }

  Future<void> _editNote() async {
    final value = await editTextSheet(
      context,
      language: widget.language,
      title: _t('代接说明', 'Standing note'),
      value: _config.note,
      hint: _t(
        '快递放门口；推销一律婉拒',
        'Leave parcels at the door; decline sales calls',
      ),
      limit: CallAnsweringConfig.maxNote,
      lines: 4,
    );
    if (value != null) await _update(_config.copyWith(note: value));
  }

  Future<void> _editName() async {
    final value = await editTextSheet(
      context,
      language: widget.language,
      title: _t('称呼', 'What to call you'),
      value: _config.ownerName,
      limit: CallAnsweringConfig.maxName,
    );
    if (value != null) await _update(_config.copyWith(ownerName: value));
  }

  Future<void> _add({required bool always}) async {
    final typed = await editTextSheet(
      context,
      language: widget.language,
      title: always
          ? _t('添加到“总是询问”', 'Add to Always ask')
          : _t('添加到“从不询问”', 'Add to Never ask'),
      hint: _t('电话号码', 'Phone number'),
      limit: 40,
    );
    if (typed == null || typed.isEmpty) return;
    final String number;
    try {
      number = await _calls.platform.validate(typed);
    } on PlatformException {
      setState(() => _error = _t('这个号码无法使用', 'That number can not be used'));
      return;
    } catch (_) {
      setState(() => _error = _t('暂时无法检查号码', 'Could not check the number'));
      return;
    }
    setState(() => _error = null);
    // A number sits in one list only.
    final mine = [...(always ? _config.always : _config.never)];
    final other = [...(always ? _config.never : _config.always)]
      ..remove(number);
    if (!mine.contains(number) &&
        mine.length < CallAnsweringConfig.maxNumbers) {
      mine.add(number);
    }
    await _update(
      always
          ? _config.copyWith(always: mine, never: other)
          : _config.copyWith(never: mine, always: other),
    );
  }

  Future<void> _remove(String number, {required bool always}) {
    List<String> without(List<String> l) => [...l]..remove(number);
    return _update(
      always
          ? _config.copyWith(always: without(_config.always))
          : _config.copyWith(never: without(_config.never)),
    );
  }

  Widget _numbers({required bool always}) {
    final list = always ? _config.always : _config.never;
    return NovaSection(
      surface: Nova.sheetCell,
      header: always ? _t('总是询问', 'Always ask') : _t('从不询问', 'Never ask'),
      footer: always
          ? _t(
              '即使在通讯录里，这些号码来电时也会询问。',
              'These numbers always ask, even if they are contacts.',
            )
          : _t(
              '这些号码来电时不会询问，照常响铃。',
              'These numbers never ask; the phone just rings.',
            ),
      children: [
        for (final n in list)
          NovaTile(
            surface: Nova.sheetCell,
            title: n,
            trailing: Icon(LucideIcons.x, size: 18, color: Nova.secondary),
            onTap: () => _remove(n, always: always),
          ),
        NovaTile(
          surface: Nova.sheetCell,
          title: _t('添加号码', 'Add a number'),
          leading: Icon(LucideIcons.plus, size: 20, color: Nova.accent),
          onTap: () => _add(always: always),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Material(
    color: Nova.sheet,
    child: Column(
      children: [
        AppBar(
          backgroundColor: Nova.sheet,
          centerTitle: true,
          automaticallyImplyLeading: false,
          title: Text(
            _t('代接来电', 'Answer calls'),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(_t('完成', 'Done')),
            ),
          ],
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: _calls,
            builder: (context, _) => ListView(
              padding: const EdgeInsets.only(top: 8, bottom: 28),
              children: [
                NovaSection(
                  surface: Nova.sheetCell,
                  footer: _t(
                    'Nova 不会自己接电话：来电时会弹出询问，你点了才接；不理会就照常响铃。',
                    'Nova never answers on its own: when a call comes in you are asked, and it only picks up if you tap. Ignore it and the phone rings as usual.',
                  ),
                  children: [
                    NovaSwitchRow(
                      surface: Nova.sheetCell,
                      title: _t(
                        '来电时询问是否让 Nova 代接',
                        'Ask to let Nova answer incoming calls',
                      ),
                      value: _config.enabled,
                      onChanged: (v) => _update(_config.copyWith(enabled: v)),
                    ),
                  ],
                ),
                NovaSection(
                  surface: Nova.sheetCell,
                  footer: _t(
                    '开启后会有一条常驻通知。重启手机后需要重新配对才能代接。',
                    'Shows a persistent notification. After a phone restart you need to pair again before Nova can answer.',
                  ),
                  children: [
                    NovaSwitchRow(
                      surface: Nova.sheetCell,
                      title: _t('常驻后台以便代接', 'Stay in the background for calls'),
                      value: _config.keepAlive,
                      onChanged: (v) => _update(_config.copyWith(keepAlive: v)),
                    ),
                  ],
                ),
                NovaSection(
                  surface: Nova.sheetCell,
                  footer: _t(
                    '只用来判断来电是不是通讯录里的人，通讯录里的来电不会询问。联系人不会发送给任何服务。',
                    'Only used to tell whether a caller is in your contacts; calls from contacts are not asked about. Contacts are never sent to any service.',
                  ),
                  children: [
                    NovaTile(
                      surface: Nova.sheetCell,
                      title: _t('通讯录', 'Contacts'),
                      subtitle: Text(
                        _status == null
                            ? ''
                            : _status!.contactsPermission
                            ? _t('已允许', 'Allowed')
                            : _t('未允许', 'Not allowed'),
                      ),
                      trailing: _status?.contactsPermission == false
                          ? CupertinoButton(
                              padding: EdgeInsets.zero,
                              minimumSize: Size.zero,
                              onPressed: _contacts,
                              child: Text(_t('允许', 'Allow')),
                            )
                          : null,
                    ),
                  ],
                ),
                NovaSection(
                  surface: Nova.sheetCell,
                  children: [
                    NovaTile(
                      surface: Nova.sheetCell,
                      title: _t('代接说明', 'Standing note'),
                      subtitle: Text(
                        _config.note.isEmpty
                            ? _t(
                                '快递放门口；推销一律婉拒',
                                'Leave parcels at the door; decline sales calls',
                              )
                            : _config.note,
                      ),
                      onTap: _editNote,
                    ),
                    NovaTile(
                      surface: Nova.sheetCell,
                      title: _t('称呼', 'What to call you'),
                      subtitle: Text(
                        _config.ownerName.isEmpty
                            ? _t('未设置', 'Not set')
                            : _config.ownerName,
                      ),
                      onTap: _editName,
                    ),
                  ],
                ),
                if (_error != null) NovaNotice(_error!),
                _numbers(always: true),
                _numbers(always: false),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
