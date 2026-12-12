import 'package:flutter/material.dart';

import '../sync/device_targets.dart';
import 'device_picker_sheet.dart' show deviceIcon, devicePresence;
import 'nova_menu.dart';

export 'nova_menu.dart';

// Board task-entry-1207 G: one pull-down for "which device", in the same
// glass as the header it hangs from. The Tasks filter and a new task's
// device use it; their top row differs (全部设备 / 自动).

/// One row of [showDeviceMenu]: a [NovaMenuItem] that picks a device.
typedef DeviceMenuItem = NovaMenuItem<String>;

/// The row for another device of the Space, with its presence.
DeviceMenuItem deviceMenuItem(SpaceDevice d, String language) => DeviceMenuItem(
  value: d.device,
  icon: deviceIcon(d.kind),
  title: d.here ? (language == 'zh' ? '本机' : 'This device') : d.name,
  online: d.here ? null : deviceOnline(d),
  detail: d.here || deviceOnline(d) ? null : devicePresence(d, language),
);

/// Opens the device menu under the widget of [anchor]: [showNovaMenu] for
/// one device.
Future<String?> showDeviceMenu(
  BuildContext anchor, {
  required List<DeviceMenuItem> items,
  required String current,
  String keyPrefix = 'device-menu',
  bool alignEnd = false,
  String? title,
  String? footer,
  String? infoLabel,
  double width = 248,
  bool shrinkWrap = false,
}) => showNovaMenu<String>(
  anchor,
  items: items,
  current: current,
  keyPrefix: keyPrefix,
  alignEnd: alignEnd,
  title: title,
  footer: footer,
  infoLabel: infoLabel,
  width: width,
  shrinkWrap: shrinkWrap,
);
