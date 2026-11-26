import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import '../conversation/local_conversation_store.dart';
import 'agent_workspace.dart';
import 'model_client.dart';
import 'model_presets.dart';

/// The native transfer refuses a request above 2 MiB, so pictures travel
/// small: a few hundred kilobytes each and under one megabyte in total.
const imageAttachmentBytes = 450 * 1024;
const imageRequestBytes = 900 * 1024;
const imageRequestCount = 4;

final _visionName = RegExp(
  r'(^|[^a-z])(vl|vision|omni|qvq|4o|4v)([^a-z]|$)|gpt-[5-9]|qwen3\.(\d\d|[5-9])|qwen[4-9]|claude|gemini|pixtral|llava|grok-[4-9]',
  caseSensitive: false,
);

/// Whether [config] can be shown a picture. Bailian's older unnumbered models
/// (qwen-plus, qwen-max, qwen-flash) accept a picture and answer as if there
/// were none, so the name has to decide; qwen3.5 and later do see it. A preset or a model name that
/// says so is trusted; an address Nova knows nothing about is given the
/// picture, so its own answer decides. Only a known text-only model is
/// refused before anything is sent.
bool modelSeesImages(ModelConfiguration config) {
  if (config.isExperienceGateway) return false;
  if (_visionName.hasMatch(config.model)) return true;
  final preset = ModelPreset.forEndpoint(config.endpoint);
  return preset == null || preset.capabilities.vision;
}

String? _imageType(String path) => switch (path.split('.').last.toLowerCase()) {
  'jpg' || 'jpeg' => 'image/jpeg',
  'png' => 'image/png',
  'webp' => 'image/webp',
  _ => null,
};

/// Workspace paths of the pictures attached to one stored user message.
List<String> attachedImagePaths(Object? text) {
  if (text is! String) return const [];
  final at = text.lastIndexOf(localAttachmentHeader);
  if (at < 0) return const [];
  return [
    for (final line
        in text.substring(at + localAttachmentHeader.length).split('\n'))
      if (line.startsWith('/workspace/inbox/') && _imageType(line) != null)
        line,
  ];
}

/// [messages] with the newest attached pictures placed in front of the model.
/// Stored history keeps only paths; pictures are read for each request, newest
/// first, until the count or byte budget is spent. A picture that cannot be
/// read or does not fit stays a path the model may mention but cannot see.
Future<List<Map<String, dynamic>>> withAttachedImages(
  List<Map<String, dynamic>> messages,
  Future<Uint8List> Function(String path) read,
) async {
  final parts = <int, List<Map<String, dynamic>>>{};
  var count = 0, bytes = 0;
  for (var i = messages.length - 1; i >= 0; i--) {
    if (messages[i]['role'] != 'user') continue;
    for (final path in attachedImagePaths(messages[i]['content'])) {
      if (count >= imageRequestCount) break;
      final Uint8List data;
      try {
        data = await read(path);
      } catch (_) {
        continue;
      }
      if (data.isEmpty ||
          data.length > imageAttachmentBytes ||
          bytes + data.length > imageRequestBytes) {
        continue;
      }
      count++;
      bytes += data.length;
      (parts[i] ??= []).add({
        'type': 'image_url',
        'image_url': {
          'url': 'data:${_imageType(path)};base64,${base64Encode(data)}',
        },
      });
    }
  }
  if (parts.isEmpty) return messages;
  return [
    for (var i = 0; i < messages.length; i++)
      if (parts[i] case final images?)
        {
          ...messages[i],
          'content': [
            {'type': 'text', 'text': messages[i]['content']},
            ...images,
          ],
        }
      else
        messages[i],
  ];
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

/// A picked or shared picture made small enough to send. Upload size decides
/// how long the user waits, and every tool round sends the picture again, so
/// anything that is not already a small JPEG is re-encoded as one where the
/// platform can (a screenshot shrinks about fourfold). Without that encoder a
/// picture within the limit is kept and a larger one is redrawn smaller as a
/// PNG. Throws when the bytes are not a picture.
Future<({Uint8List bytes, String extension})> sendableImage(
  Uint8List bytes,
  String name, {
  Future<Uint8List?> Function(Uint8List bytes) toJpeg = _nativeJpeg,
}) async {
  final extension = name.split('.').last.toLowerCase();
  final jpeg = const {'jpg', 'jpeg'}.contains(extension);
  if (!jpeg || bytes.length > imageAttachmentBytes) {
    final encoded = await toJpeg(bytes);
    if (encoded != null &&
        encoded.isNotEmpty &&
        encoded.length <= imageAttachmentBytes &&
        (bytes.length > imageAttachmentBytes ||
            encoded.length < bytes.length)) {
      return (bytes: encoded, extension: 'jpg');
    }
  }
  if (bytes.length <= imageAttachmentBytes &&
      AgentWorkspace.imageExtensions.contains(extension)) {
    return (bytes: bytes, extension: extension);
  }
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
    if (png != null && png.lengthInBytes <= imageAttachmentBytes) {
      return (bytes: png.buffer.asUint8List(), extension: 'png');
    }
  }
  throw const FormatException('image_too_large');
}
