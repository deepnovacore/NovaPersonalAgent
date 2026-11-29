import 'package:flutter/material.dart';

import 'persona.dart' show named;
import 'user_name.dart';

/// Changes or clears what the assistant calls the user. Saves on 保存;
/// 不用名字 forgets it. Returns the name now saved, or null when cancelled.
Future<String?> editUserName(
  BuildContext context, {
  required UserNameStore store,
  required String language,
}) async {
  final result = await showDialog<String>(
    context: context,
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
    return AlertDialog(
      title: Text(named(zh ? 'Nova 怎么称呼你' : 'What Nova calls you')),
      content: TextField(
        key: const ValueKey('userName.field'),
        controller: _field,
        autofocus: true,
        maxLength: userNameMax,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _save(),
        decoration: InputDecoration(
          hintText: zh ? '例如：小雨' : 'For example: Sam',
          errorText: _error,
        ),
      ),
      actions: [
        if (widget.name.isNotEmpty)
          TextButton(
            key: const ValueKey('userName.clear'),
            onPressed: () => Navigator.pop(context, ''),
            child: Text(zh ? '不用名字' : 'Don’t use a name'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(zh ? '取消' : 'Cancel'),
        ),
        FilledButton(
          key: const ValueKey('userName.save'),
          onPressed: _save,
          child: Text(zh ? '保存' : 'Save'),
        ),
      ],
    );
  }
}
