import 'package:flutter/services.dart';

/// 15 Q15: proof that the owner is at this phone before it approves another
/// device's critical operation. iOS: `LAContext` with
/// `.deviceOwnerAuthentication` (Face ID or Touch ID, falling back to the
/// passcode), in AppDelegate. Elsewhere there is no bridge yet: `none`, and
/// the card points to another device.
class LocalAuth {
  const LocalAuth();
  static const _channel = MethodChannel('nova/local_auth/v1');

  /// `face`, `touch`, `passcode` or `none`.
  Future<String> kind() async {
    try {
      final v = await _channel.invokeMethod<String>('kind');
      return const ['face', 'touch', 'passcode'].contains(v) ? v! : 'none';
    } catch (_) {
      return 'none';
    }
  }

  Future<bool> authenticate(String reason) async {
    try {
      return await _channel.invokeMethod<bool>('authenticate', {
            'reason': reason,
          }) ==
          true;
    } catch (_) {
      return false;
    }
  }
}
