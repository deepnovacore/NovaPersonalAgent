import 'dart:io';

import 'package:flutter/widgets.dart';

import '../sync/space_sync.dart';

/// S2 board A ③ on the new device: scan another device's QR (or paste the
/// link), compare six digits, wait for approval. The binding is persisted in
/// the keychain under [localSpace]; the Space's ledger finishes the join the
/// next time it opens (or through `LifeHost.joinSyncedSpace`). Null when the
/// user cancelled.
Future<SpaceSync?> openJoinSpace(
  BuildContext context, {
  required String language,
  required String localSpace,
  required Directory directory,
  bool hasContent = false,
}) async => null;
