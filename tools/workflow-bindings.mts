// Generate workflow clients directly from the Rust request and reply schemas.
// Fail on shapes the codecs cannot express. Optional values retain their wire nullability.
export const workflows = [
  ['planner', 'plan-flow', 'Plan'],
  ['join', 'join', 'Join'],
  ['timeline', 'timeline', 'Timeline'],
  ['live', 'live', 'Live'],
  ['identity', 'identity', 'Identity'],
  ['station', 'station', 'Station'],
  ['feed', 'vehicle-feed', 'Feed'],
  ['map-files', 'map-files', 'MapFiles'],
  ['own', 'own', 'Own'],
  ['follow', 'follow', 'Follow'],
  ['roads', 'roads', 'Roads'],
  ['rail', 'railway', 'Rail'],
  ['tunnels', 'tunnels', 'Tunnels'],
].map(([schema, rule, name]) => ({
  schema,
  rule,
  namespace: name + 'Wire',
  files: [
    'apps/web/src/' + name.toLowerCase() + '-wire.ts',
    'apps/ios/Santiago/Kante/' + name + 'Wire.swift',
    'apps/android/app/src/main/kotlin/app/omniroute/santiago/kante/' + name + 'Wire.kt',
  ],
}));

type Schema = {
  title?: string;
  type?: string | string[];
  format?: string;
  enum?: string[];
  const?: string;
  $ref?: string;
  $defs?: Record<string, Schema>;
  properties?: Record<string, Schema>;
  required?: string[];
  additionalProperties?: boolean | Schema;
  items?: Schema;
  minItems?: number;
  maxItems?: number;
  oneOf?: Schema[];
  anyOf?: Schema[];
  default?: unknown;
};
type Bundle = { input?: Schema; output?: Schema; reconciled?: Schema; intent: Schema; actions: Record<string, Schema> };
type Host = 'kt' | 'swift' | 'ts';
const ref = (s: Schema) => s.$ref?.split('/').at(-1);
function optional(s: Schema): Schema | undefined {
  if (Array.isArray(s.type) && s.type.includes('null')) return { ...s, type: s.type.find((t) => t !== 'null') };
  if (s.anyOf?.some((t) => t.type === 'null')) return s.anyOf.find((t) => t.type !== 'null');
}
const dict = (s: Schema) => typeof s.additionalProperties === 'object' && s.additionalProperties;
const fields = (s: Schema) => Object.entries(s.properties ?? {});
// (a whole public record: the host types only what it draws)
const opaque = (s: Schema) => !s.type && !s.$ref && !s.properties && !s.enum && !s.oneOf && !s.anyOf;
const enumKey = (v: string) => v.replace(/([a-z])([A-Z])/g, '$1_$2').toUpperCase();
function type(s: Schema, h: Host): string {
  const inner = optional(s);
  if (inner) return type(inner, h) + (h === 'ts' ? ' | null' : '?');
  const name = ref(s);
  if (name) return name;
  if (s.items) {
    const t = type(s.items, h);
    if ((s.minItems != null || s.maxItems != null) && !(s.minItems === 2 && s.maxItems === 2))
      throw new Error('Unsupported fixed length or bounded collection ' + JSON.stringify(s));
    if (s.minItems === 2 && s.maxItems === 2)
      return h === 'kt'
        ? 'Pair<' + t + ', ' + t + '>'
        : h === 'swift'
          ? '(' + t + ', ' + t + ')'
          : '[' + t + ', ' + t + ']';
    return h === 'swift' ? '[' + t + ']' : h === 'kt' ? 'List<' + t + '>' : 'Array<' + t + '>';
  }
  const map = dict(s);
  if (map) {
    if (map.type !== 'string') throw new Error('Unsupported map type ' + JSON.stringify(s));
    return h === 'swift' ? '[String: String]' : h === 'kt' ? 'Map<String, String>' : '{ [key: string]: string }';
  }
  if (s.type === 'integer') {
    if (h === 'ts') return 'number';
    if (h === 'swift') return s.format === 'uint32' ? 'UInt32' : 'Int';
    return ['uint32', 'int64', 'uint64'].includes(s.format ?? '') ? 'Long' : 'Int';
  }
  if (s.type === 'number') return h === 'ts' ? 'number' : 'Double';
  if (s.type === 'string') return h === 'ts' ? 'string' : 'String';
  if (s.type === 'boolean') return h === 'ts' ? 'boolean' : h === 'kt' ? 'Boolean' : 'Bool';
  throw new Error('Unsupported workflow schema ' + JSON.stringify(s));
}
function initial(s: Schema, h: 'kt' | 'swift', required: boolean) {
  if (optional(s)) return h === 'kt' ? ' = null' : ' = nil';
  if (required) return '';
  if (s.items) return h === 'kt' ? ' = emptyList()' : ' = []';
  if (dict(s)) return h === 'kt' ? ' = emptyMap()' : ' = [:]';
  if (ref(s)) return h === 'kt' ? ' = ' + ref(s) + '()' : ' = .init()';
  if (s.type === 'boolean') return ' = ' + (s.default ?? false);
  if (s.type === 'integer') return ' = ' + (s.default ?? 0);
  if (s.type === 'number') return ' = ' + (s.default ?? 0) + '.0';
  if (s.type === 'string') return ' = ' + JSON.stringify(s.default ?? '');
  throw new Error('Unresolved default ' + JSON.stringify(s));
}
function kotlinCodec(s: Schema, v: string, encode: boolean, defs: Record<string, Schema>): string {
  const inner = optional(s);
  if (inner)
    return (
      v +
      (encode ? '' : '.takeUnless { it === JSONObject.NULL }') +
      '?.let { ' +
      kotlinCodec(inner, 'it', encode, defs) +
      ' }'
    );
  if (s.items && encode && s.items.type === 'string') return 'JSONArray(' + v + ')';
  if (s.items)
    return encode
      ? 'JSONArray(' + v + '.map { ' + kotlinCodec(s.items, 'it', true, defs) + ' })'
      : '(' +
          v +
          ' as JSONArray).let { a -> List(a.length()) { i -> ' +
          kotlinCodec(s.items, 'a.get(i)', false, defs) +
          ' } }';
  if (dict(s))
    return encode
      ? 'JSONObject(' + v + ')'
      : '(' + v + ' as JSONObject).let { o -> o.keys().asSequence().associateWith { o.getString(it) } }';
  const n = ref(s);
  if (n) {
    const e = defs[n].enum;
    return encode ? v + (e ? '.wire' : '.write()') : n + '.read(' + v + ' as ' + (e ? 'String' : 'JSONObject') + ')';
  }
  if (encode) return v;
  return s.type === 'number' || s.type === 'integer'
    ? '(' + v + ' as Number).to' + type(s, 'kt') + '()'
    : v + ' as ' + type(s, 'kt');
}
const q = JSON.stringify;
function model(name: string, s: Schema, h: Host, defs: Record<string, Schema>, output: boolean, input: boolean) {
  if (s.enum) {
    if (h === 'ts') return 'export type ' + name + ' = ' + s.enum.map((v) => q(v)).join(' | ') + ';';
    if (h === 'swift')
      return (
        'enum ' +
        name +
        ': String, Codable, Sendable { case ' +
        s.enum
          .map((v) =>
            ['public', 'repeat', 'default', 'open', 'return', 'class', 'in'].includes(v) ? '\u0060' + v + '\u0060' : v,
          )
          .join(', ') +
        ' }'
      );
    return (
      'enum class ' +
      name +
      '(val wire: String) {\n        ' +
      s.enum.map((v) => enumKey(v) + '(' + q(v) + ')').join(',\n        ') +
      ';\n        companion object { fun read(wire: String) = entries.first { it.wire == wire } }\n    }'
    );
  }
  if (!s.properties) throw new Error('Unsupported model ' + name + ' ' + q(s));
  const pairs = fields(s);
  function tsField(v: Schema) {
    const n = ref(v);
    // Input records such as preferences can omit defaulted fields. The same records are complete on output.
    if (!output && n && defs[n].properties && !defs[n].required?.length) return 'Partial<' + n + '>';
    return type(v, 'ts');
  }
  if (h === 'ts')
    return (
      'export type ' +
      name +
      ' = { ' +
      pairs.map(([k, v]) => k + (output || s.required?.includes(k) ? '' : '?') + ': ' + tsField(v)).join('; ') +
      ' };'
    );
  if (h === 'swift')
    return (
      'struct ' +
      name +
      ': Codable, Sendable {\n        ' +
      pairs
        .map(
          ([k, v]) =>
            'var ' +
            (k === 'public' ? '\u0060public\u0060' : k) +
            ': ' +
            type(v, h) +
            initial(v, h, !!s.required?.includes(k)),
        )
        .join('\n        ') +
      '\n    }'
    );
  const params = pairs.map(([k, v]) => `val ${k}: ${type(v, h)}${initial(v, h, !!s.required?.includes(k))}`);
  const methods = [];
  if (input)
    methods.push(
      'fun write(): JSONObject = JSONObject()\n            ' +
        pairs.map(([k, v]) => `.put(${q(k)}, ${kotlinCodec(v, k, true, defs)})`).join('\n            '),
    );
  if (output)
    methods.push(
      `companion object { fun read(data: JSONObject) = ${name}(\n            ${pairs.map(([k, v]) => k + ' = ' + kotlinCodec(v, 'data.get(' + q(k) + ')', false, defs)).join(',\n            ')}\n        ) }`,
    );
  return `data class ${name}(\n        ${params.join(',\n        ')}\n    ) {\n        ${methods.join('\n        ')}\n    }`;
}
export function renderWorkflow(b: Bundle, rule: string, namespace: string) {
  const inputs = new Set<string>();
  const defs: Record<string, Schema> = {};
  const outputs = new Set<string>();
  function register(s: Schema, output: boolean): Schema {
    const entries = { ...s.$defs };
    if (s.properties || s.enum) {
      if (!s.title) throw new Error('Missing schema title');
      const { $defs: _, title, ...body } = s;
      delete (body as Record<string, unknown>).$schema;
      entries[title] = body;
    }
    for (const [name, body] of Object.entries(entries)) {
      if (defs[name] && q(defs[name]) !== q(body)) throw new Error('Conflicting workflow schema ' + name);
      defs[name] = body;
      (output ? outputs : inputs).add(name);
    }
    return s.properties || s.enum ? { $ref: '#/$defs/' + s.title } : s;
  }
  if (b.input) register(b.input, false);
  register(b.intent, false);
  if (b.output) register(b.output, true);
  if (b.reconciled) register(b.reconciled, true);
  const bare = (b.intent.oneOf ?? []).flatMap((s) => (s.const ? [s.const] : (s.enum ?? [])));
  const calls = Object.entries(b.actions).map(([key, response]) => {
    const input = b.intent.oneOf?.find((s) => s.properties?.[key])?.properties?.[key];
    // (one that takes nothing is a word of its own, or shares a list with others)
    if (!input && !bare.includes(key)) throw new Error('Missing Rust action ' + key);
    const result = register(response, true);
    return { key, input, result };
  });
  if (calls.length !== bare.length + (b.intent.oneOf ?? []).filter((s) => s.properties).length)
    throw new Error('Every workflow action must have a reply schema');
  const models = (h: Host) =>
    Object.entries(defs)
      .map(([name, s]) => model(name, s, h, defs, outputs.has(name), inputs.has(name)))
      .join(h === 'ts' ? '\n' : '\n    ');
  const header = `// Generated by tools/shared.mts from the Rust ${rule} schemas.\n`;
  const stateful = !!b.input;
  const id = rule.replace(/-([a-z])/g, (_, letter: string) => letter.toUpperCase());
  const ts =
    header +
    "import type { Rules } from './rules-door.ts';\n" +
    models('ts') +
    '\n' +
    (stateful
      ? `export type Action = ${calls.map(({ key, input }) => `{ ${key}: ${input ? type(input, 'ts') : 'null'} }`).join(' | ')};
export type Decision<A extends Action> = ${calls.map(({ key, result }) => `A extends { ${key}: unknown } ? ${type(result, 'ts')} :`).join(' ')} never;
export const decide = <A extends Action>(ask: Rules, action: A) => ask<Decision<A>>('${rule}', { event: 'decide', action });
export const step = (ask: Rules, input: Question) => ask<Reply>('${rule}', input);
`
      : calls
          .map(
            ({ key, input, result }) =>
              `export const ${key} = ${opaque(result) ? '<T>' : ''}(ask: Rules${input ? `, input: ${type(input, 'ts')}` : ''}) => ask<${opaque(result) ? 'T' : type(result, 'ts')}>('${rule}', { ${key}: ${input ? 'input' : 'null'} });`,
          )
          .join('\n') + '\n');
  const swift =
    header +
    `nonisolated enum ${namespace} {
    ${models('swift')}
` +
    (stateful
      ? `    private struct Decision<T: Encodable>: Encodable { let event = "decide"; let action: [String: T] }
    static func step(_ input: Question) -> Reply? { Rules.ask(.${id}, input) }
    static func reconcile(_ input: Results) -> Reconciled? { Rules.ask(.${id}, Question(event: .reconcile, results: input)) }
`
      : '') +
    calls
      .map(({ key, input, result }) => {
        const pair = input?.minItems === 2 && input.maxItems === 2;
        const args = `[${q(key)}: ${!input ? 'nil as Bool?' : pair ? '[input.0, input.1]' : 'input'}]`;
        const reply = opaque(result) ? 'T' : type(optional(result) ?? result, 'swift');
        return `    static func ${key}${opaque(result) ? '<T: Decodable>' : ''}(${input ? '_ input: ' + type(input, 'swift') : ''}) -> ${reply}? { Rules.ask(.${id}, ${stateful ? `Decision(action: ${args})` : args}) }`;
      })
      .join('\n') +
    '\n}\n';
  const ktRule = 'RuleName.' + enumKey(id);
  const kt =
    header +
    `package app.omniroute.santiago.kante

import org.json.JSONObject
import org.json.JSONArray

internal object ${namespace} {
    ${models('kt')}
` +
    (stateful
      ? `    fun step(input: Question): Reply? = (Rules.ask(${ktRule}, input.write()) as JSONObject?)?.let { Reply.read(it) }
    fun reconcile(input: Results): Reconciled? = (Rules.ask(${ktRule}, Question(event = Event.RECONCILE, results = input).write()) as JSONObject?)?.let { Reconciled.read(it) }
`
      : '') +
    calls
      .map(({ key, input, result }) => {
        const pair = input?.minItems === 2 && input.maxItems === 2;
        const body = !input
          ? 'JSONObject.NULL'
          : pair
            ? 'JSONArray(input.toList())'
            : kotlinCodec(input, 'input', true, defs);
        const args = `JSONObject().put(${q(key)}, ${body})`;
        const wire = stateful ? `JSONObject().put("event", "decide").put("action", ${args})` : args;
        if (opaque(result))
          return `    fun ${key}(${input ? 'input: ' + type(input, 'kt') : ''}): JSONObject? = Rules.ask(${ktRule}, ${wire}) as JSONObject?`;
        const r = optional(result) ?? result;
        return `    fun ${key}(${input ? 'input: ' + type(input, 'kt') : ''}): ${type(r, 'kt')}? = Rules.ask(${ktRule}, ${wire})?.let { ${kotlinCodec(r, 'it', false, defs)} }`;
      })
      .join('\n') +
    '\n}\n';
  return [ts, swift, kt];
}
