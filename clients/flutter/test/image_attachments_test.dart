import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/image_attachments.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';

ModelConfiguration _model(
  String endpoint,
  String model, {
  ModelProtocol protocol = ModelProtocol.chatCompletions,
}) => ModelConfiguration(
  endpoint: endpoint,
  model: model,
  key: 'k',
  protocol: protocol,
);

String _withFiles(String text, List<String> paths) =>
    '$text\n\n$localAttachmentHeader${paths.join('\n')}';

void main() {
  test('only inbox pictures count as attached images', () {
    expect(attachedImagePaths('hello'), isEmpty);
    expect(attachedImagePaths(null), isEmpty);
    expect(
      attachedImagePaths(
        _withFiles('看看', [
          '/workspace/inbox/a/shot.PNG',
          '/workspace/inbox/a/report.pdf',
          '/workspace/outputs/x.png',
          '/workspace/inbox/b/p.jpeg',
        ]),
      ),
      ['/workspace/inbox/a/shot.PNG', '/workspace/inbox/b/p.jpeg'],
    );
  });

  test('a known text-only model is refused, an unknown one is tried', () {
    const bailian = 'https://dashscope.aliyuncs.com/compatible-mode/v1';
    expect(modelSeesImages(_model(bailian, 'qwen-plus')), isFalse);
    expect(modelSeesImages(_model(bailian, 'qwen-max')), isFalse);
    expect(modelSeesImages(_model(bailian, 'qwen3-vl-plus')), isTrue);
    expect(modelSeesImages(_model(bailian, 'qwen3.7-plus')), isTrue);
    expect(modelSeesImages(_model(bailian, 'qwen3.5-flash')), isTrue);
    expect(
      modelSeesImages(_model('https://api.deepseek.com', 'deepseek-flash')),
      isFalse,
    );
    expect(
      modelSeesImages(
        _model(
          'https://api.deepnovacore.com/novacore/beta/v1',
          'deepseek-flash',
        ),
      ),
      isFalse,
    );
    expect(
      modelSeesImages(_model('https://models.example.com/v1', 'house-model')),
      isTrue,
    );
  });

  test(
    'newest pictures are sent first within the count and byte budget',
    () async {
      final small = Uint8List.fromList(List.filled(1000, 7));
      final files = <String, Uint8List>{
        '/workspace/inbox/1/old.png': small,
        '/workspace/inbox/2/big.jpg': Uint8List(imageAttachmentBytes + 1),
        '/workspace/inbox/2/new.jpg': small,
      };
      final messages = <Map<String, dynamic>>[
        {'role': 'system', 'content': 's'},
        {
          'role': 'user',
          'content': _withFiles('旧图', [
            '/workspace/inbox/1/old.png',
            '/workspace/inbox/1/gone.png',
          ]),
        },
        {'role': 'assistant', 'content': 'ok'},
        {
          'role': 'user',
          'content': _withFiles('新图', [
            '/workspace/inbox/2/big.jpg',
            '/workspace/inbox/2/new.jpg',
          ]),
        },
      ];
      final order = <String>[];
      final sent = await withAttachedImages(messages, (path) async {
        order.add(path);
        return files[path] ?? (throw StateError('missing'));
      });
      expect(order.first, '/workspace/inbox/2/big.jpg');
      expect(sent[0], same(messages[0]));
      expect(sent[2], same(messages[2]));
      final newest = sent[3]['content'] as List;
      expect(newest, hasLength(2));
      expect(newest[0], {'type': 'text', 'text': messages[3]['content']});
      expect(
        (newest[1]['image_url'] as Map)['url'],
        'data:image/jpeg;base64,${base64Encode(small)}',
      );
      final oldest = sent[1]['content'] as List;
      expect(oldest, hasLength(2));
      expect(
        ((oldest[1]['image_url'] as Map)['url'] as String),
        startsWith('data:image/png;base64,'),
      );
      // Stored history is untouched.
      expect(messages[3]['content'], isA<String>());
    },
  );

  test('messages without pictures are passed through unchanged', () async {
    final messages = <Map<String, dynamic>>[
      {'role': 'user', 'content': 'hi'},
    ];
    expect(
      await withAttachedImages(messages, (_) async => Uint8List(1)),
      same(messages),
    );
  });

  test('no more than the request count of pictures is sent', () async {
    final messages = <Map<String, dynamic>>[
      {
        'role': 'user',
        'content': _withFiles('多图', [
          for (var i = 0; i < imageRequestCount + 2; i++)
            '/workspace/inbox/$i/p.png',
        ]),
      },
    ];
    final sent = await withAttachedImages(
      messages,
      (_) async => Uint8List.fromList([1, 2, 3]),
    );
    expect(sent.single['content'] as List, hasLength(imageRequestCount + 1));
  });

  test('picture parts reach both wire protocols', () {
    final messages = <Map<String, dynamic>>[
      {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': '看图'},
          {
            'type': 'image_url',
            'image_url': {'url': 'data:image/png;base64,AAAA'},
          },
        ],
      },
    ];
    final chat = modelRequestBody(
      _model('https://models.example.com/v1', 'm'),
      messages,
      [],
    );
    expect(
      (chat['messages'] as List).single['content'],
      messages[0]['content'],
    );
    final responses = modelRequestBody(
      _model(
        'https://models.example.com/v1',
        'm',
        protocol: ModelProtocol.responses,
      ),
      messages,
      [],
    );
    expect((responses['input'] as List).single['content'], [
      {'type': 'input_text', 'text': '看图'},
      {'type': 'input_image', 'image_url': 'data:image/png;base64,AAAA'},
    ]);
  });

  test('a picture is re-encoded as JPEG when that makes it smaller', () async {
    final png = Uint8List.fromList(List.filled(4000, 1));
    final small = Uint8List.fromList(List.filled(900, 2));
    final shrunk = await sendableImage(
      png,
      'shot.png',
      toJpeg: (_) async => small,
    );
    expect(shrunk.bytes, same(small));
    expect(shrunk.extension, 'jpg');
    // A larger result, or no encoder, leaves a picture that already fits alone.
    final kept = await sendableImage(
      png,
      'shot.png',
      toJpeg: (_) async => Uint8List(5000),
    );
    expect(kept.bytes, same(png));
    expect(kept.extension, 'png');
    expect(
      (await sendableImage(
        png,
        'shot.png',
        toJpeg: (_) async => null,
      )).extension,
      'png',
    );
    // A small JPEG is never sent through the encoder again.
    var asked = false;
    await sendableImage(
      png,
      'p.jpg',
      toJpeg: (_) async {
        asked = true;
        return small;
      },
    );
    expect(asked, isFalse);
    // Too large as it is: the JPEG is taken even though the name said JPEG.
    final big = Uint8List(imageAttachmentBytes + 1);
    expect(
      (await sendableImage(big, 'p.jpg', toJpeg: (_) async => small)).bytes,
      same(small),
    );
  });

  test('a small picture is kept as it is', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    TestWidgetsFlutterBinding.ensureInitialized();
    final kept = await sendableImage(bytes, 'a.JPG');
    expect(kept.bytes, same(bytes));
    expect(kept.extension, 'jpg');
  });
}
