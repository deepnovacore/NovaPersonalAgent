import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'agent_workspace.dart';

/// Upload size decides how long the user waits for a reply about a picture,
/// and every tool round sends it again: on a slow uplink a 336 KB PNG
/// screenshot took over a minute per round and the same picture as an 82 KB
/// JPEG took seconds. Pictures above this size are always made smaller.
const sendableImageBytes = 450 * 1024;

Future<Uint8List?> _nativeJpeg(Uint8List bytes) async {
  try {
    return await const MethodChannel(
      'nova/inbox/v1',
    ).invokeMethod<Uint8List>('jpeg', bytes);
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

/// A picked or shared picture made small for sending. Anything that is not
/// already a small JPEG is re-encoded as one where the platform can (a
/// screenshot shrinks about fourfold). Without that encoder a picture within
/// the limit is kept and a larger one is redrawn smaller as a PNG. Bytes that
/// are not a picture are returned untouched for the workspace to refuse.
Future<Uint8List> sendableImage(
  Uint8List bytes, {
  Future<Uint8List?> Function(Uint8List bytes) toJpeg = _nativeJpeg,
}) async {
  final type = AgentWorkspace.sniffImage(bytes);
  if (type == null) return bytes;
  final large = bytes.length > sendableImageBytes;
  if (type != 'image/jpeg' || large) {
    final encoded = await toJpeg(bytes);
    if (encoded != null &&
        encoded.isNotEmpty &&
        encoded.length <= sendableImageBytes &&
        (large || encoded.length < bytes.length)) {
      return encoded;
    }
  }
  if (!large) return bytes;
  final probe = await ui.instantiateImageCodec(bytes);
  final source = (await probe.getNextFrame()).image;
  final wide = source.width >= source.height;
  final longest = wide ? source.width : source.height;
  source.dispose();
  probe.dispose();
  for (final edge in const [1280, 1024, 768, 512, 384]) {
    final target = longest > edge ? edge : longest;
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: wide ? target : null,
      targetHeight: wide ? null : target,
    );
    final image = (await codec.getNextFrame()).image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    codec.dispose();
    if (png != null && png.lengthInBytes <= sendableImageBytes) {
      return png.buffer.asUint8List();
    }
  }
  return bytes;
}
