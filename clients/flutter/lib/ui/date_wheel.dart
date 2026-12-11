import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show DateUtils;

import 'motion.dart';
import 'theme.dart';

/// The app's one date and time wheel: an iOS [CupertinoDatePicker] in a
/// [showNovaSheet] with 取消 and 完成, the value changing only on 完成;
/// null when cancelled or dismissed.
Future<DateTime?> showNovaDateWheel(
  BuildContext context, {
  required CupertinoDatePickerMode mode,
  required DateTime initial,
  required String language,
  DateTime? minimum,
  DateTime? maximum,
  int minimumYear = 1,
  int? maximumYear,
  Key doneKey = const ValueKey('nova.wheel.done'),
}) async {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  // The wheel refuses a start outside its range.
  if (minimum != null && initial.isBefore(minimum)) initial = minimum;
  if (maximum != null && initial.isAfter(maximum)) initial = maximum;
  var picked = initial;
  final ok = await showNovaSheet<bool>(
    context,
    // Sized by its content, so a short landscape screen never cuts the
    // wheel; where even that is too tall, the wheel gives way.
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              CupertinoButton(
                key: const ValueKey('nova.wheel.cancel'),
                onPressed: () => Navigator.pop(sheet, false),
                child: Text(
                  t('取消', 'Cancel'),
                  style: TextStyle(color: Nova.secondary),
                ),
              ),
              const Spacer(),
              CupertinoButton(
                key: doneKey,
                onPressed: () => Navigator.pop(sheet, true),
                child: Text(
                  t('完成', 'Done'),
                  style: TextStyle(
                    color: Nova.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          Flexible(
            child: SizedBox(
              height: 216,
              child: CupertinoTheme(
                data: CupertinoThemeData(
                  brightness: Nova.dark ? Brightness.dark : Brightness.light,
                  primaryColor: Nova.accent,
                ),
                child: CupertinoDatePicker(
                  mode: mode,
                  use24hFormat: true,
                  initialDateTime: initial,
                  minimumDate: minimum,
                  maximumDate: maximum,
                  minimumYear: minimumYear,
                  maximumYear: maximumYear,
                  onDateTimeChanged: (value) => picked = value,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
  if (ok != true) return null;
  return mode == CupertinoDatePickerMode.date
      ? DateUtils.dateOnly(picked)
      : picked;
}
