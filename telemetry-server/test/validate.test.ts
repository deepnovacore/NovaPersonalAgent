import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {TELEMETRY_SCHEMA} from '../src/schema.js';
import {parseActive, parseEvents} from '../src/validate.js';

export const envelope = {v: 1, install_id: '9c4f0e2b7a1d4c3e8f6a5b2c1d0e9f8a', platform: 'ios', app_version: '1.2.0', os_major: 18, lang: 'zh', form: 'phone', day: '2026-12-06'};

test('the server copy of the schema equals docs/telemetry/schema.json', () => {
  const doc = process.env.NOVA_TELEMETRY_SCHEMA_DOC;
  assert.ok(doc, 'run through scripts/test.mjs');
  assert.deepEqual(TELEMETRY_SCHEMA, JSON.parse(readFileSync(doc, 'utf8')));
});

test('active accepts exactly the envelope', () => {
  assert.deepEqual(parseActive({...envelope}), envelope);
  assert.throws(() => parseActive({...envelope, extra: 1}), /unknown_field/);
  assert.throws(() => parseActive({...envelope, events: []}), /unknown_field/);
  assert.throws(() => parseActive(JSON.parse(`{"__proto__":{"x":1},${JSON.stringify(envelope).slice(1)}`)), /unknown_field/);
  const {lang: _lang, ...missing} = envelope;
  assert.throws(() => parseActive(missing), /invalid_lang/);
  for (const [key, value] of Object.entries({v: 2, install_id: 'ABC', platform: 'web', app_version: '1.2', os_major: 1.5, lang: 'fr', form: 'tv', day: '2026-02-30'}))
    assert.throws(() => parseActive({...envelope, [key]: value}), /invalid_/, key);
  assert.throws(() => parseActive({...envelope, os_major: '18'}), /invalid_os_major/);
  assert.throws(() => parseActive({...envelope, app_version: 120}), /invalid_app_version/);
  for (const body of [null, [], 'x', 1]) assert.throws(() => parseActive(body), /invalid_body/);
});

test('events: every field of the event, no other, count in range', () => {
  const ok = parseEvents({...envelope, events: [
    {e: 'usage', group: 'tab', key: 'chat', count: 9},
    {e: 'model_error', provider: 'deepseek', kind: 'timeout', phase: 'stream', http_class: 'none', count: 2},
    {e: 'crash', type: 'StateError', frames: 'lib/a.dart:12;lib/b.dart:3', count: 1},
  ]});
  assert.equal(ok.events.length, 3);
  assert.equal(ok.events[1]!.dims, '{"http_class":"none","kind":"timeout","phase":"stream","provider":"deepseek"}');
  const bad = (event: object, re: RegExp) => assert.throws(() => parseEvents({...envelope, events: [event]}), re);
  bad({e: 'usage', group: 'tab', key: 'chat', count: 1, note: 'x'}, /unknown_field/);
  bad({e: 'usage', group: 'tab', count: 1}, /invalid_key/);
  bad({e: 'usage', group: 'tab', key: 'Chat', count: 1}, /invalid_key/);
  bad({e: 'nope', count: 1}, /invalid_event/);
  bad({e: 'toString', count: 1}, /invalid_event/);
  bad({e: 'sync_error', kind: 'hub', count: 0}, /invalid_count/);
  bad({e: 'sync_error', kind: 'hub', count: 100001}, /invalid_count/);
  bad({e: 'sync_error', kind: 'hub', count: 1.5}, /invalid_count/);
  bad({e: 'crash', type: 'X', frames: '/etc/passwd:1', count: 1}, /invalid_frames/);
  assert.throws(() => parseEvents({...envelope, events: []}), /invalid_events/);
  assert.throws(() => parseEvents({...envelope}), /invalid_events/);
  assert.throws(() => parseEvents({...envelope, events: Array(501).fill({e: 'sync_error', kind: 'hub', count: 1})}), /invalid_events/);
  assert.throws(() => parseEvents({...envelope, extra: 1, events: [{e: 'sync_error', kind: 'hub', count: 1}]}), /unknown_field/);
});
