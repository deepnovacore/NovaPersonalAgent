import 'package:flutter/cupertino.dart';

import '../ui/theme.dart';

import 'persona.dart' show named;
import 'user_name.dart';

/// Changes or clears what the assistant calls the user. Saves on 保存;
/// 不用名字 forgets it. Returns the name now saved, or null when cancelled.
Future<String?> editUserName(
  BuildContext context, {
  required UserNameStore store,
  required String language,
}) async {
  final result = await showCupertinoDialog<String>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _UserNameDialog(name: store.name, zh: language == 'zh'),
  );
  if (result == null) return null;
  await store.set(result);
  store.receipt.value = null;
  return result;
}

/// Owns its field, so the controller outlives the closing animation.
class _UserNameDialog extends StatefulWidget {
  const _UserNameDialog({required this.name, required this.zh});
  final String name;
  final bool zh;

  @override
  State<_UserNameDialog> createState() => _UserNameDialogState();
}

class _UserNameDialogState extends State<_UserNameDialog> {
  late final _field = TextEditingController(text: widget.name);
  String? _error;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _save() {
    final value = _field.text.trim();
    if (value.isNotEmpty && !userNameValid(value)) {
      setState(
        () => _error = widget.zh
            ? '只写名字，20 个字以内'
            : 'Just the name, up to 20 characters',
      );
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    final zh = widget.zh;
    final error = _error;
    return CupertinoAlertDialog(
      title: Text(named(zh ? 'NearSide 怎么称呼你' : 'What NearSide calls you')),
      content: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CupertinoTextField(
              key: const ValueKey('userName.field'),
              controller: _field,
              autofocus: true,
              maxLength: userNameMax,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _save(),
              placeholder: zh ? '例如：小雨' : 'For example: Sam',
            ),
            if (error != null) ...[
              const SizedBox(height: 6),
              Text(
                error,
                textAlign: TextAlign.start,
                style: TextStyle(color: Nova.red, fontSize: 13),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (widget.name.isNotEmpty)
          CupertinoDialogAction(
            key: const ValueKey('userName.clear'),
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, ''),
            child: Text(zh ? '不用名字' : 'Don’t use a name'),
          ),
        CupertinoDialogAction(
          onPressed: () => Navigator.pop(context),
          child: Text(zh ? '取消' : 'Cancel'),
        ),
        CupertinoDialogAction(
          key: const ValueKey('userName.save'),
          isDefaultAction: true,
          onPressed: _save,
          child: Text(zh ? '保存' : 'Save'),
        ),
      ],
    );
  }
}
