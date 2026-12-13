import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart';
import 'package:nova_mobile/local_models/mirror_probe.dart';

import 'local_model_manager_test.dart' show FakeTransport;

LocalModelCatalog _catalog(List<int> weights) => LocalModelCatalog.parse(
  jsonEncode({
    'schema': 'nova.local-models',
    'version': 1,
    'models': [
      {
        'id': iosLocalLlmId,
        'stage': 'llm',
        'engine': 'mlx',
        'name': 'Test LLM',
        'tier': '0.8B',
        'languages': ['en'],
        'license': {'name': 'Apache-2.0', 'url': 'https://huggingface.co'},
        'capabilities': {
          'vision': false,
          'tools': true,
          'taskExecution': 'unsupported',
          'mobileUse': 'unsupported',
        },
        'requirements': {
          'macos': {'minRamGB': 8, 'recommendedRamGB': 8},
          'ios': {'minRamGB': 4, 'recommendedRamGB': 6},
        },
        'runtime': {'contextTokens': 4096},
        'files': [
          {
            'role': 'model',
            'name': 'model.gguf',
            'bytes': weights.length,
            'sha256': crypto.sha256.convert(weights).toString(),
            'sources': [
              'https://huggingface.co/a.gguf',
              'https://modelscope.cn/a.gguf',
            ],
          },
        ],
      },
    ],
  }),
);

void main() {
  test('prefers lower-latency mirror regardless of catalog order', () async {
    final sources = [
      'https://modelscope.cn/models/a.gguf',
      'https://huggingface.co/models/a.gguf',
    ];
    final prober = MirrorLatencyProber(
      probe: (uri, {required timeout}) async => uri.host == 'huggingface.co'
          ? const Duration(milliseconds: 45)
          : const Duration(milliseconds: 420),
    );

    // Even under zh-CN, faster HuggingFace wins over slow ModelScope.
    expect(await prober.orderSources(sources, 'zh-CN'), [
      'https://huggingface.co/models/a.gguf',
      'https://modelscope.cn/models/a.gguf',
    ]);
  });

  test(
    'places fast ModelScope ahead of slow or failed HuggingFace in en',
    () async {
      final sources = [
        'https://huggingface.co/models/a.gguf',
        'https://modelscope.cn/models/a.gguf',
      ];
      final prober = MirrorLatencyProber(
        probe: (uri, {required timeout}) async => uri.host == 'modelscope.cn'
            ? const Duration(milliseconds: 60)
            : null,
      );

      expect(await prober.orderSources(sources, 'en'), [
        'https://modelscope.cn/models/a.gguf',
        'https://huggingface.co/models/a.gguf',
      ]);
    },
  );

  test(
    'outside Chinese, a voice pack without Hugging Face starts at GitHub',
    () async {
      final sources = [
        'https://modelscope.cn/models/kokoro.tar.bz2',
        'https://github.com/k2-fsa/kokoro.tar.bz2',
      ];
      final prober = MirrorLatencyProber(
        probe: (uri, {required timeout}) async => null,
      );

      expect(await prober.orderSources(sources, 'en'), [
        'https://github.com/k2-fsa/kokoro.tar.bz2',
        'https://modelscope.cn/models/kokoro.tar.bz2',
      ]);
      expect(await prober.orderSources(sources, 'zh-CN'), sources);
    },
  );

  test('falls back to locale order when all probes fail', () async {
    final sources = [
      'https://huggingface.co/models/a.gguf',
      'https://modelscope.cn/models/a.gguf',
    ];
    final prober = MirrorLatencyProber(
      probe: (uri, {required timeout}) async => null,
    );

    expect(await prober.orderSources(sources, 'zh-CN'), [
      'https://modelscope.cn/models/a.gguf',
      'https://huggingface.co/models/a.gguf',
    ]);
    expect(await prober.orderSources(sources, 'en'), [
      'https://huggingface.co/models/a.gguf',
      'https://modelscope.cn/models/a.gguf',
    ]);
  });

  test(
    'caches per-origin probe results within TTL and refreshes after TTL',
    () async {
      var now = DateTime(2026, 11, 26, 12);
      var calls = 0;
      final prober = MirrorLatencyProber(
        clock: () => now,
        ttl: const Duration(minutes: 10),
        probe: (uri, {required timeout}) async {
          calls++;
          return uri.host == 'huggingface.co'
              ? const Duration(milliseconds: 20)
              : const Duration(milliseconds: 200);
        },
      );
      final sources = [
        'https://modelscope.cn/models/a.gguf',
        'https://huggingface.co/models/a.gguf',
      ];
      await prober.orderSources(sources, 'en');
      expect(calls, 2);

      // Within TTL (another file on same hosts): zero new probes.
      now = now.add(const Duration(minutes: 5));
      await prober.orderSources([
        'https://modelscope.cn/models/mmproj.gguf',
        'https://huggingface.co/models/mmproj.gguf',
      ], 'en');
      expect(calls, 2);

      // Past TTL: re-probes.
      now = now.add(const Duration(minutes: 6));
      await prober.orderSources(sources, 'en');
      expect(calls, 4);
    },
  );

  test('LocalModelManager downloads from fastest probed mirror', () async {
    final dir = await Directory.systemTemp.createTemp('nova-mirror-probe-');
    addTearDown(() => dir.delete(recursive: true));
    final weights = utf8.encode('weights-bytes');
    final transport = FakeTransport({
      'https://huggingface.co/a.gguf': weights,
      'https://modelscope.cn/a.gguf': weights,
    });
    final catalog = _catalog(weights);
    final manager = LocalModelManager(
      root: dir.path,
      catalog: catalog,
      transport: transport,
      ramBytes: 8 * 1024 * 1024 * 1024,
      mirrorProber: MirrorLatencyProber(
        probe: (uri, {required timeout}) async => uri.host == 'modelscope.cn'
            ? const Duration(milliseconds: 15)
            : const Duration(milliseconds: 300),
      ),
    );

    await manager.download(iosLocalLlmId);
    expect(transport.fetches, ['https://modelscope.cn/a.gguf']);
  });

  test(
    'respects locale preference when latency difference is within margin',
    () async {
      final sources = [
        'https://modelscope.cn/models/a.gguf',
        'https://huggingface.co/models/a.gguf',
      ];
      final prober = MirrorLatencyProber(
        overrideMargin: const Duration(milliseconds: 100),
        probe: (uri, {required timeout}) async => uri.host == 'huggingface.co'
            ? const Duration(milliseconds: 30)
            : const Duration(milliseconds: 60),
      );
      // 30ms difference is within 100ms margin, so zh-TW still keeps ModelScope first.
      expect(await prober.orderSources(sources, 'zh-TW'), [
        'https://modelscope.cn/models/a.gguf',
        'https://huggingface.co/models/a.gguf',
      ]);
    },
  );

  test('deduplicates concurrent probes and penalizes failed mirrors', () async {
    var probeCalls = 0;
    final prober = MirrorLatencyProber(
      probe: (uri, {required timeout}) async {
        probeCalls++;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        return uri.host == 'huggingface.co'
            ? const Duration(milliseconds: 20)
            : const Duration(milliseconds: 300);
      },
    );
    final sources = [
      'https://huggingface.co/a.gguf',
      'https://modelscope.cn/a.gguf',
    ];
    await Future.wait([
      prober.orderSources(sources, 'en'),
      prober.orderSources(sources, 'en'),
    ]);
    expect(probeCalls, 2);

    prober.recordFailure('https://huggingface.co/a.gguf');
    expect(await prober.orderSources(sources, 'en'), [
      'https://modelscope.cn/a.gguf',
      'https://huggingface.co/a.gguf',
    ]);
  });

  test('probe stops at headers when a mirror ignores Range', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var bodyBytesSent = 0;
    server.listen((request) async {
      // Ignores Range: answers 200 and keeps streaming a large body.
      request.response.statusCode = HttpStatus.ok;
      final chunk = List<int>.filled(64 * 1024, 0);
      try {
        for (var i = 0; i < 200; i++) {
          request.response.add(chunk);
          await request.response.flush();
          bodyBytesSent += chunk.length;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await request.response.close();
      } catch (_) {
        // The probe dropped the connection, as it should.
      }
    });
    addTearDown(() => server.close(force: true));

    final stopwatch = Stopwatch()..start();
    final latency = await httpRangeMirrorProbe(
      Uri.parse('http://127.0.0.1:${server.port}/model.gguf'),
      timeout: const Duration(seconds: 3),
    );
    stopwatch.stop();

    expect(latency, isNotNull);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 1)));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(bodyBytesSent, lessThan(4 * 1024 * 1024));
  });

  test(
    'a resumed download stays on the mirror that wrote its kept bytes',
    () async {
      final dir = await Directory.systemTemp.createTemp('nova-mirror-resume-');
      addTearDown(() => dir.delete(recursive: true));
      final weights = utf8.encode('weights-bytes');
      final transport = FakeTransport({
        'https://huggingface.co/a.gguf': weights,
        'https://modelscope.cn/a.gguf': weights,
      });
      final manager = LocalModelManager(
        root: dir.path,
        catalog: _catalog(weights),
        transport: transport,
        ramBytes: 8 * 1024 * 1024 * 1024,
        mirrorProber: MirrorLatencyProber(
          probe: (uri, {required timeout}) async => uri.host == 'modelscope.cn'
              ? const Duration(milliseconds: 15)
              : const Duration(milliseconds: 300),
        ),
      );
      final part = File(
        '${manager.partialDirectory(iosLocalLlmId)}/model.gguf.${crypto.sha256.convert(weights).toString().substring(0, 12)}.part',
      );
      await part.create(recursive: true);
      await part.writeAsBytes(weights.sublist(0, 4));
      await File(
        '${part.path}.source',
      ).writeAsString('https://huggingface.co/a.gguf');

      await manager.download(iosLocalLlmId);
      expect(transport.fetches, ['https://huggingface.co/a.gguf']);
    },
  );

  test('a final status a download rejects is not a reachable mirror', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));

    expect(
      await httpRangeMirrorProbe(
        Uri.parse('http://127.0.0.1:${server.port}/model.gguf'),
        timeout: const Duration(seconds: 3),
      ),
      isNull,
    );
  });
}
