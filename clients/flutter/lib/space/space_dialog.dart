import 'package:flutter/material.dart';
import '../ui/local_dialog.dart';
export '../ui/local_dialog.dart' show editedSince;

/// [showLocalDialog] inside the Space's own navigator.
Future<T?> showSpaceDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool Function()? dirty,
  String language = 'zh',
}) => showLocalDialog<T>(
  context: context,
  builder: builder,
  dirty: dirty,
  language: language,
  useRootNavigator: false,
);
