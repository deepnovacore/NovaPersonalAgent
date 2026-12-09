import {TELEMETRY_SCHEMA} from './schema.js';

type Rule = {readonly enum?: readonly (string | number)[]; readonly pattern?: string; readonly min?: number; readonly max?: number};
export interface Envelope {v: 1; install_id: string; platform: string; app_version: string; os_major: number; lang: string; form: string; day: string}
/** One counted event: `dims` is its fields as canonical JSON (keys sorted). */
export interface TelemetryEvent {e: string; dims: string; count: number}
export class InvalidBody extends Error {}

const compiled = new Map<Rule, RegExp>();
function matches(rule: Rule, value: unknown): boolean {
  if (rule.enum) return rule.enum.includes(value as string | number);
  if (rule.pattern !== undefined) {
    if (typeof value !== 'string') return false;
    let re = compiled.get(rule);
    if (!re) compiled.set(rule, re = new RegExp(rule.pattern, 'u'));
    return re.test(value);
  }
  return Number.isSafeInteger(value) && (value as number) >= (rule.min ?? 0) && (value as number) <= (rule.max ?? 0);
}
const own = (value: object, key: string) => Object.prototype.hasOwnProperty.call(value, key);
const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value) && Object.getPrototypeOf(value) === Object.prototype;
function check(ok: boolean, code: string): asserts ok {if (!ok) throw new InvalidBody(code);}

/** A real calendar date, not just the YYYY-MM-DD shape. */
export function isCalendarDay(day: string): boolean {
  const time = Date.parse(day + 'T00:00:00Z');
  return Number.isFinite(time) && new Date(time).toISOString().slice(0, 10) === day;
}

function envelope(body: Record<string, unknown>, extra: readonly string[]): Envelope {
  const fields = TELEMETRY_SCHEMA.envelope as Record<string, Rule>;
  for (const key of Object.keys(body)) check(own(fields, key) || extra.includes(key), 'unknown_field');
  for (const [key, rule] of Object.entries(fields)) check(own(body, key) && matches(rule, body[key]), 'invalid_' + key);
  check(isCalendarDay(body.day as string), 'invalid_day');
  return body as unknown as Envelope;
}

/** `POST /v1/active`: exactly the envelope. */
export function parseActive(body: unknown): Envelope {
  check(isObject(body), 'invalid_body');
  return envelope(body, []);
}

/** `POST /v1/events`: the envelope plus 1–max_events entries, each exactly its event's fields plus `e` and `count`. */
export function parseEvents(body: unknown): {envelope: Envelope; events: TelemetryEvent[]} {
  check(isObject(body), 'invalid_body');
  const head = envelope(body, ['events']);
  const list = body.events;
  check(Array.isArray(list) && list.length >= 1 && list.length <= TELEMETRY_SCHEMA.max_events, 'invalid_events');
  const definitions = TELEMETRY_SCHEMA.events as Record<string, Record<string, Rule>>;
  const events = list.map((entry: unknown): TelemetryEvent => {
    check(isObject(entry) && typeof entry.e === 'string' && own(definitions, entry.e), 'invalid_event');
    const fields = definitions[entry.e]!;
    for (const key of Object.keys(entry)) check(key === 'e' || key === 'count' || own(fields, key), 'unknown_field');
    for (const [key, rule] of Object.entries(fields)) check(own(entry, key) && matches(rule, entry[key]), 'invalid_' + key);
    check(matches(TELEMETRY_SCHEMA.count, entry.count), 'invalid_count');
    const dims = JSON.stringify(Object.fromEntries(Object.keys(fields).sort().map(key => [key, entry[key]])));
    return {e: entry.e, dims, count: entry.count as number};
  });
  return {envelope: head, events};
}
