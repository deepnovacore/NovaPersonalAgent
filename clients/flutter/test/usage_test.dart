import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/usage/usage_ledger.dart';
import 'package:nova_mobile/usage/usage_meter.dart';
import 'package:nova_mobile/usage/usage_pricing.dart';
import 'package:nova_mobile/usage/usage_record.dart';
import 'package:nova_mobile/voice/cascaded/ports.dart';
import 'package:nova_mobile/voice/voice_settings.dart';

UsageRecord _record({
  String provider = 'deepseek',
  String host = 'api.deepseek.com',
  UsageService service = UsageService.llm,
  String model = 'deepseek-flash',
  DateTime? at,
  int? input,
  int? output,
  int? cached,
  int? audioMs,
  int? characters,
  double? cost,
  UsageBilling billing = UsageBilling.metered,
  UsageFeature feature = UsageFeature.chat,
}) => UsageRecord(
  at: at ?? DateTime.utc(2026, 12, 12, 2), // Sat 10:00 Beijing: off-peak
  provider: provider,
  host: host,
  service: service,
  model: model,
  feature: feature,
  outcome: UsageOutcome.success,
  source: UsageSource.reported,
  billing: billing,
  inputTokens: input,
  outputTokens: output,
  cachedTokens: cached,
  audioMs: audioMs,
  characters: characters,
  reportedCostUsd: cost,
);

class _Asr implements CascadeAsr {
  @override
  Stream<CascadeTranscript> transcribe(
    Uint8List pcm16,
    CascadeCancellation cancel,
  ) => Stream.fromIterable(const [
    CascadeTranscript('你好'),
    CascadeTranscript('你好呀', isFinal: true),
  ]);
}

class _Tts implements CascadeTts {
  _Tts({this.fail = false});
  final bool fail;
  @override
  Stream<CascadeAudio> synthesize(String text, CascadeCancellation cancel) =>
      fail
      ? Stream.error(const CascadeFailure('tts_http'))
      : Stream.fromIterable([
          CascadeAudio(Uint8List(48000), sampleRate: 24000),
          CascadeAudio(Uint8List(48000), sampleRate: 24000),
        ]);
}

void main() {
  late Directory dir;
  late UsageLedger ledger;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('usage');
    ledger = UsageLedger();
    await ledger.open(dir);
  });
  tearDown(() => dir.delete(recursive: true));

  group('LlmUsageMeter', () {
    UsageRecord read(LlmUsageMeter meter, {String provider = 'deepseek'}) =>
        meter.record(
          at: DateTime(2026),
          provider: provider,
          billing: UsageBilling.metered,
          host: 'h',
          model: 'm',
          feature: UsageFeature.chat,
          outcome: UsageOutcome.success,
          durationMs: 1,
        );

    test('the last usage frame wins and cache fields are read', () {
      final meter = LlmUsageMeter()
        ..add({'choices': []})
        ..add({
          'choices': [],
          'usage': {'prompt_tokens': 10, 'completion_tokens': 1},
        })
        ..add({
          'choices': [],
          'usage': {
            'prompt_tokens': 100,
            'completion_tokens': 20,
            'prompt_cache_hit_tokens': 60,
            'completion_tokens_details': {'reasoning_tokens': 5},
          },
        });
      final r = read(meter);
      expect(r.source, UsageSource.reported);
      expect([r.inputTokens, r.outputTokens, r.cachedTokens], [100, 20, 60]);
      expect(r.reasoningTokens, 5);
    });

    test('Responses usage comes from response.completed', () {
      final meter = LlmUsageMeter()
        ..add({
          'type': 'response.completed',
          'response': {
            'usage': {
              'input_tokens': 7,
              'output_tokens': 3,
              'input_tokens_details': {'cached_tokens': 2},
            },
          },
        });
      final r = read(meter);
      expect([r.inputTokens, r.outputTokens, r.cachedTokens], [7, 3, 2]);
    });

    test('nothing usable is missing, never a guess', () {
      final meter = LlmUsageMeter()
        ..add({
          'usage': {'prompt_tokens': 'x', 'completion_tokens': -1},
        });
      final r = read(meter);
      expect(r.source, UsageSource.missing);
      expect(r.inputTokens, isNull);
    });

    test('OpenRouter cost is kept only for OpenRouter', () {
      final usage = {
        'usage': {'prompt_tokens': 1, 'completion_tokens': 1, 'cost': 0.0012},
      };
      expect(
        read(
          LlmUsageMeter()..add(usage),
          provider: 'openrouter',
        ).reportedCostUsd,
        0.0012,
      );
      expect(read(LlmUsageMeter()..add(usage)).reportedCostUsd, isNull);
    });
  });

  group('what is recorded', () {
    ModelConfiguration config(String endpoint, {String model = 'm'}) =>
        ModelConfiguration(endpoint: endpoint, model: model, key: 'k');

    test('the trial service and on-device models are never recorded', () {
      expect(
        llmProvider(
          config(
            'https://api.deepnovacore.com/nearside/beta/v1',
            model: 'deepseek-flash',
          ),
        ),
        isNull,
      );
      expect(
        speechProvider(
          SpeechProvider.openaiCompatible,
          'https://api.deepnovacore.com/nearside/beta/v1',
        ),
        isNull,
      );
      expect(speechProvider(SpeechProvider.local, ''), isNull);
      expect(
        realtimeProvider(
          'wss://api.deepnovacore.com/nearside/beta/v1/realtime',
        ),
        isNull,
      );
    });

    test('plans and self-hosted services are counted, not priced', () {
      expect(
        llmProvider(config('https://open.bigmodel.cn/api/coding/paas/v4')),
        ('zhipu-coding', UsageBilling.plan),
      );
      expect(llmProvider(config('http://127.0.0.1:8080/v1')), (
        'custom',
        UsageBilling.selfHosted,
      ));
      expect(
        speechProvider(SpeechProvider.selfHosted, 'wss://asr.example/ws'),
        ('self_hosted', UsageBilling.selfHosted),
      );
      expect(
        priceUsage(_record(billing: UsageBilling.plan, input: 1, output: 1)),
        isNull,
      );
    });

    test('usage is asked for only where the option is known to work', () {
      expect(requestsUsage(config('https://api.deepseek.com')), isTrue);
      expect(
        requestsUsage(
          config('https://dashscope.aliyuncs.com/compatible-mode/v1'),
        ),
        isTrue,
      );
      expect(requestsUsage(config('https://gateway.example/v1')), isFalse);
      expect(requestsUsage(config('https://api.siliconflow.cn/v1')), isFalse);
      final body = modelRequestBody(
        config('https://gateway.example/v1'),
        const [],
        const [],
        includeUsage: requestsUsage(config('https://gateway.example/v1')),
      );
      expect(body.containsKey('stream_options'), isFalse);
    });
  });

  group('pricing', () {
    test('DeepSeek halves its price off-peak', () {
      final off = priceUsage(_record(input: 1000000, output: 1000000))!;
      expect(off.cny, closeTo(5, 1e-9)); // (2 + 8) / 2
      final peak = priceUsage(
        _record(
          at: DateTime.utc(2026, 12, 11, 2), // Fri 10:00 Beijing
          input: 1000000,
          output: 1000000,
          cached: 500000,
        ),
      )!;
      expect(peak.cny, closeTo(1 + .02 + 8, 1e-9));
    });

    test('Volcengine speech by the hour and by the character', () {
      final asr = priceUsage(
        _record(
          provider: 'volcengine',
          host: 'openspeech.bytedance.com',
          service: UsageService.asr,
          model: 'volc.seedasr.sauc.duration',
          audioMs: 3600000 * 3 + 720000,
        ),
      )!;
      expect(asr.cny, closeTo(3.2, 1e-9));
      final tts = priceUsage(
        _record(
          provider: 'volcengine',
          host: 'openspeech.bytedance.com',
          service: UsageService.tts,
          model: 'seed-tts-2.0',
          characters: 5480,
        ),
      )!;
      expect(tts.cny, closeTo(1.644, 1e-9));
    });

    test('Qwen tiers by input length; unknown models stay unpriced', () {
      final small = priceUsage(
        _record(
          provider: 'qwen',
          host: 'dashscope.aliyuncs.com',
          model: 'qwen3.7-plus',
          input: 1000000 ~/ 4,
          output: 1000,
        ),
      )!;
      expect(small.cny, closeTo(250000 * 2 / 1e6 + 1000 * 8 / 1e6, 1e-9));
      expect(
        priceUsage(
          _record(
            provider: 'moonshot-cn',
            model: 'moonshot-v1-8k',
            input: 1,
            output: 1,
          ),
        ),
        isNull,
      );
      expect(priceUsage(_record(input: null, output: null)), isNull);
    });

    test('Kimi: yuan in China, dollars abroad, cache hits cheaper', () {
      final cn = priceUsage(
        _record(
          provider: 'moonshot-cn',
          model: 'kimi-k2.6',
          input: 1000000,
          cached: 400000,
          output: 100000,
        ),
      )!;
      expect(cn.cny, closeTo(.6 * 6.5 + .4 * 1.1 + .1 * 27, 1e-9));
      expect(cn.usd, 0);
      final global = priceUsage(
        _record(
          provider: 'moonshot-global',
          model: 'kimi-k2.6',
          input: 1000000,
          output: 0,
        ),
      )!;
      expect(global.usd, closeTo(.95, 1e-9));
    });

    test('the rest of the presets: thinking, bytes, minimums, realtime', () {
      UsagePrice price(UsageRecord r) => priceUsage(r)!;
      // qwen-plus: reasoning tokens switch to the thinking output price.
      final plain = price(
        _record(
          provider: 'qwen',
          host: 'dashscope.aliyuncs.com',
          model: 'qwen-plus',
          input: 1000000 ~/ 10,
          output: 1000000,
        ),
      );
      expect(plain.cny, closeTo(.08 + 2, 1e-9));
      final thinking = price(
        UsageRecord.fromJson({
          ..._record(
            provider: 'qwen',
            host: 'dashscope.aliyuncs.com',
            model: 'qwen-plus',
            input: 100000,
            output: 1000000,
          ).toJson(),
          'reasoning': 500,
        })!,
      );
      expect(thinking.cny, closeTo(.08 + 8, 1e-9));
      // Claude Haiku's long-prompt tier.
      expect(
        price(
          _record(
            provider: 'anthropic',
            model: 'claude-haiku-5-5',
            input: 200000,
            output: 0,
          ),
        ).usd,
        closeTo(.1, 1e-9),
      );
      // SiliconFlow TTS by UTF-8 bytes, Groq's ten-second minimum.
      expect(
        price(
          UsageRecord(
            at: DateTime(2026),
            provider: 'siliconflow',
            host: 'api.siliconflow.cn',
            service: UsageService.tts,
            model: 'FunAudioLLM/CosyVoice2-0.5B',
            feature: UsageFeature.call,
            outcome: UsageOutcome.success,
            source: UsageSource.measured,
            characters: 2,
            textBytes: 6,
          ),
        ).cny,
        closeTo(6 * .05 / 1000, 1e-12),
      );
      expect(
        price(
          UsageRecord(
            at: DateTime(2026),
            provider: 'groq',
            host: 'api.groq.com',
            service: UsageService.asr,
            model: 'whisper-large-v3-turbo',
            feature: UsageFeature.call,
            outcome: UsageOutcome.success,
            source: UsageSource.measured,
            audioMs: 2000,
          ),
        ).usd,
        closeTo(10000 / 3600000 * .04, 1e-12),
      );
      // Gemini Live reports modalities; all four parts are priced.
      final dir = Directory.systemTemp.createTempSync('usage_rt');
      addTearDown(() => dir.deleteSync(recursive: true));
      final ledger = UsageLedger();
      return ledger.open(dir).then((_) async {
        recordRealtimeUsage(
          endpoint: 'wss://generativelanguage.googleapis.com/ws',
          model: 'gemini-3.8-live',
          usage: {
            'promptTokenCount': 1500000,
            'responseTokenCount': 2000000,
            'promptTokensDetails': [
              {'modality': 'TEXT', 'tokenCount': 500000},
              {'modality': 'AUDIO', 'tokenCount': 1000000},
            ],
            'responseTokensDetails': [
              {'modality': 'AUDIO', 'tokenCount': 1000000},
              {'modality': 'TEXT', 'tokenCount': 1000000},
            ],
          },
          outcome: UsageOutcome.success,
          ledger: ledger,
        );
        await ledger.settle();
        final r = (await ledger.month(DateTime.now())).single;
        expect(price(r).usd, closeTo(.375 + 3 + 4.5 + 12, 1e-9));
      });
    });

    test('OpenRouter uses its own figure, in dollars', () {
      final price = priceUsage(
        _record(provider: 'openrouter', host: 'openrouter.ai', cost: .83),
      )!;
      expect(price.usd, .83);
      expect(price.cny, 0);
    });
  });

  group('ledger', () {
    test(
      'records survive a reopen and a bad line hides nothing else',
      () async {
        ledger.record(_record(input: 1, output: 2));
        await ledger.settle();
        final file = File('${dir.path}/usage/2026-12.jsonl');
        await file.writeAsString('not json\n', mode: FileMode.append);
        ledger.record(_record(input: 3, output: 4));
        await ledger.settle();
        final reopened = UsageLedger(now: () => DateTime(2026, 12, 20));
        await reopened.open(dir);
        final rows = await reopened.month(DateTime(2026, 12));
        expect(rows.map((r) => r.inputTokens), [1, 3]);
        expect(await reopened.months(), [DateTime(2026, 12)]);
      },
    );

    test('old months are deleted when the ledger opens', () async {
      final usage = Directory('${dir.path}/usage');
      await File('${usage.path}/2025-11.jsonl').writeAsString('');
      await File('${usage.path}/2025-12.jsonl').writeAsString('');
      await UsageLedger(now: () => DateTime(2026, 11, 3)).open(dir);
      expect(await File('${usage.path}/2025-11.jsonl').exists(), isFalse);
      expect(await File('${usage.path}/2025-12.jsonl').exists(), isTrue);
    });

    test('clear can be undone, keeping calls made since', () async {
      ledger.record(_record(input: 1, output: 1));
      await ledger.settle();
      await ledger.clear();
      expect(await ledger.month(DateTime(2026, 12)), isEmpty);
      ledger.record(_record(input: 2, output: 2));
      await ledger.settle();
      await ledger.undoClear();
      final rows = await ledger.month(DateTime(2026, 12));
      expect(rows.map((r) => r.inputTokens), [1, 2]);
    });

    test('CSV export quotes what needs quoting', () async {
      ledger.record(_record(model: 'a,b', input: 1, output: 1));
      final csv = await ledger.exportCsv();
      expect(csv.split('\n').first, startsWith('time,provider'));
      expect(csv, contains('"a,b"'));
    });

    test('nothing is buffered without limit', () {
      final closed = UsageLedger();
      for (var i = 0; i < UsageLedger.maxPending + 50; i++) {
        closed.record(_record());
      }
      expect(closed.months(), completion(hasLength(1)));
    });
  });

  group('speech metering', () {
    test('recognition is measured by audio length', () async {
      final asr = MeteredAsr(
        _Asr(),
        provider: 'volcengine',
        billing: UsageBilling.metered,
        host: 'openspeech.bytedance.com',
        model: 'volc.seedasr.sauc.duration',
        feature: UsageFeature.dictation,
        ledger: ledger,
      );
      final texts = await asr
          .transcribe(Uint8List(32000), CascadeCancellation())
          .map((t) => t.text)
          .toList();
      expect(texts, ['你好', '你好呀']);
      await ledger.settle();
      final r = (await ledger.month(DateTime.now())).single;
      expect(r.audioMs, 1000);
      expect(r.service, UsageService.asr);
      expect(r.source, UsageSource.measured);
      expect(r.feature, UsageFeature.dictation);
    });

    test('synthesis counts characters; failures still record', () async {
      MeteredTts tts(bool fail) => MeteredTts(
        _Tts(fail: fail),
        provider: 'volcengine',
        billing: UsageBilling.metered,
        host: 'openspeech.bytedance.com',
        model: 'seed-tts-2.0',
        feature: UsageFeature.call,
        ledger: ledger,
      );
      await tts(false).synthesize('你好，世界', CascadeCancellation()).drain<void>();
      await expectLater(
        tts(true).synthesize('再见', CascadeCancellation()).drain<void>(),
        throwsA(isA<CascadeFailure>()),
      );
      await ledger.settle();
      final rows = await ledger.month(DateTime.now());
      expect(rows.map((r) => r.characters), [5, 2]);
      expect(rows.first.audioMs, 2000);
      expect(rows.map((r) => r.outcome), [
        UsageOutcome.success,
        UsageOutcome.error,
      ]);
    });

    test('stopping early records a cancelled call', () async {
      final tts = MeteredTts(
        _Tts(),
        provider: 'volcengine',
        billing: UsageBilling.metered,
        host: 'openspeech.bytedance.com',
        model: 'seed-tts-2.0',
        feature: UsageFeature.call,
        ledger: ledger,
      );
      await tts.synthesize('hi', CascadeCancellation()).first;
      await ledger.settle();
      expect(
        (await ledger.month(DateTime.now())).single.outcome,
        UsageOutcome.cancelled,
      );
    });

    test('errors pass through without ending the stream', () async {
      final source = StreamController<int>();
      final ends = <UsageOutcome>[];
      final got = <Object>[];
      final done = Completer<void>();
      meteredStream<int>(
        source.stream,
        onEnd: ends.add,
      ).listen(got.add, onError: got.add, onDone: done.complete);
      source
        ..add(1)
        ..addError(StateError('recoverable'))
        ..add(2);
      await source.close();
      await done.future;
      expect(got.whereType<int>(), [1, 2]);
      expect(ends, [UsageOutcome.error]);
    });

    test('a silent source can be cancelled at once', () async {
      final ends = <UsageOutcome>[];
      var sourceCancelled = false;
      final source = StreamController<int>(
        onCancel: () => sourceCancelled = true,
      );
      final sub = meteredStream<int>(
        source.stream,
        onEnd: ends.add,
      ).listen((_) {});
      await sub.cancel();
      expect(sourceCancelled, isTrue);
      expect(ends, [UsageOutcome.cancelled]);
    });

    test('a failing meter never touches the stream', () async {
      final events = await meteredStream<int>(
        Stream.fromIterable([1, 2, 3]),
        onData: (_) => throw StateError('meter'),
        onEnd: (_) => throw StateError('meter'),
      ).toList();
      expect(events, [1, 2, 3]);
      await expectLater(
        meteredStream<int>(
          Stream.error(const CascadeFailure('x')),
          onEnd: (_) => throw StateError('meter'),
        ).toList(),
        throwsA(isA<CascadeFailure>()),
      );
    });
  });

  test('a model reply is recorded with how it ended', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await utf8.decoder.bind(request).join();
      request.response.headers.contentType = ContentType(
        'text',
        'event-stream',
      );
      request.response.write(
        'data: ${jsonEncode({
          'id': 'r',
          'model': 'm',
          'choices': [
            {
              'index': 0,
              'delta': {'content': 'hi'},
              'finish_reason': 'stop',
            },
          ],
        })}\n\n'
        'data: ${jsonEncode({
          'id': 'r',
          'model': 'm',
          'choices': [],
          'usage': {'prompt_tokens': 9, 'completion_tokens': 2},
        })}\n\n'
        'data: [DONE]\n\n',
      );
      await request.response.close();
    });
    await UsageLedger.instance.open(dir);
    final config = ModelConfiguration(
      endpoint: 'http://127.0.0.1:${server.port}/v1',
      model: 'm',
      key: 'k',
    );
    final text = await ModelClient(
      usageFeature: UsageFeature.diary,
    ).stream(config, const []).map((d) => d['content'] ?? '').join();
    expect(text, 'hi');
    await UsageLedger.instance.settle();
    final r = (await UsageLedger.instance.month(DateTime.now())).last;
    expect(r.provider, 'custom');
    expect(r.billing, UsageBilling.selfHosted);
    expect(r.feature, UsageFeature.diary);
    expect(r.outcome, UsageOutcome.success);
    expect([r.inputTokens, r.outputTokens], [9, 2]);
  });
}
