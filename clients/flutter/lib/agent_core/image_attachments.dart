import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'agent_workspace.dart';

/// Upload size decides how long the user waits for a reply about a picture,
/// and every tool round sends it again: on a slow uplink a 336 KB PNG
/// screenshot took over a minute per round and the same picture as an 82 KB
/// JPEG took seconds. Pictures above this size are always made smaller.
const sendableImageBytes = 450 * 1024;

/// Raw image bytes one request can carry (base64 adds a third): pictures
/// picked together share this, so four always fit.
const requestImageBytes = 1400 * 1024 * 3 ~/ 4;

/// The size each of [count] pictures in one message is made to fit.
int sendableImageBytesFor(int count) {
  final share = requestImageBytes ~/ (count < 1 ? 1 : count);
  return share < sendableImageBytes ? share : sendableImageBytes;
}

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
  int maxBytes = sendableImageBytes,
  Future<Uint8List?> Function(Uint8List bytes) toJpeg = _nativeJpeg,
}) async {
  final type = AgentWorkspace.sniffImage(bytes);
  if (type == null) return bytes;
  final large = bytes.length > maxBytes;
  if (type != 'image/jpeg' || large) {
    final encoded = await toJpeg(bytes);
    if (encoded != null &&
        encoded.isNotEmpty &&
        encoded.length <= maxBytes &&
        (large || encoded.length < bytes.length)) {
      return encoded;
    }
  }
  if (!large) return bytes;
  // Size from the header only: decoding a 48 MP photo just to read its size
  // would take about 190 MB.
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final bool wide;
  final int longest;
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    wide = descriptor.width >= descriptor.height;
    longest = wide ? descriptor.width : descriptor.height;
    descriptor.dispose();
  } finally {
    buffer.dispose();
  }
  // Over budget even at the smallest size: the smallest try still beats the
  // original, so the request has the best chance.
  Uint8List? smallest;
  for (final edge in const [1280, 1024, 768, 512, 384]) {
    final target = longest > edge ? edge : longest;
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: wide ? target : null,
      targetHeight: wide ? null : target,
    );
    ByteData? png;
    try {
      final image = (await codec.getNextFrame()).image;
      try {
        png = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
    } finally {
      codec.dispose();
    }
    if (png == null) continue;
    final encoded = png.buffer.asUint8List();
    if (encoded.length <= maxBytes) return encoded;
    if (smallest == null || encoded.length < smallest.length) {
      smallest = encoded;
    }
  }
  return smallest != null && smallest.length < bytes.length ? smallest : bytes;
}
