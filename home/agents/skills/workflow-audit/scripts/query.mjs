#!/usr/bin/env node
// Search the extracted workflow-audit dataset for evidence examples.
import fs from 'node:fs';
import path from 'node:path';

const VALUE_FLAGS = new Set(['dir', 'regex', 'project', 'session', 'since', 'until', 'limit', 'max-chars', 'offset']);

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i++) {
    const raw = argv[i];
    if (raw === '--count') { args.count = true; continue; }
    if (raw === '--include-handoffs') { args['include-handoffs'] = true; continue; }
    if (raw === '--json') { args.json = true; continue; }
    if (raw === '--case-sensitive') { args['case-sensitive'] = true; continue; }
    if (raw === '--help' || raw === '-h') { args.help = true; continue; }
    if (!raw.startsWith('--')) throw new Error(`Unexpected argument: ${raw}`);
    let name = raw.slice(2);
    let value;
    const eq = name.indexOf('=');
    if (eq !== -1) { value = name.slice(eq + 1); name = name.slice(0, eq); }
    else if (VALUE_FLAGS.has(name)) { value = argv[++i]; if (value === undefined) throw new Error(`Missing value for --${name}`); }
    else throw new Error(`Unknown flag: --${name}`);
    args[name] = value;
  }
  return args;
}

function usage() {
  return `Usage: node query.mjs [options]

Filters user messages in DIR/dataset.json. Handoff payloads are excluded unless
--include-handoffs is passed.

Options:
  --dir DIR             Dataset directory (default /tmp/workflow-audit)
  --regex PATTERN       JavaScript regex (case-insensitive unless --case-sensitive)
  --project TEXT        Project/cwd substring (case-insensitive)
  --session PREFIX      Session id prefix
  --since YYYY-MM-DD    Start date (UTC)
  --until YYYY-MM-DD    End date (UTC)
  --limit N             Max rows (default 50)
  --offset N            Skip first N matches (default 0)
  --max-chars N         Truncate text in output (default 240; 0 = full)
  --count               Print only counts
  --json                Print JSON records
  --include-handoffs    Include <chat-history-summary> payloads
  --case-sensitive      Case-sensitive regex
  -h, --help            Show this help
`;
}

function parseBound(value, end) {
  if (!value) return null;
  const s = value.length === 10 ? `${value}T${end ? '23:59:59.999' : '00:00:00.000'}Z` : value;
  const d = new Date(s);
  if (Number.isNaN(d.getTime())) throw new Error(`Invalid date: ${value}`);
  return d.getTime();
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.help) { process.stdout.write(usage()); return; }
  const dir = path.resolve(args.dir || '/tmp/workflow-audit');
  const datasetPath = path.join(dir, 'dataset.json');
  if (!fs.existsSync(datasetPath)) throw new Error(`Missing ${datasetPath}; run extract.mjs first`);
  const data = JSON.parse(fs.readFileSync(datasetPath, 'utf8'));
  let msgs = data.userMessages || [];

  if (!args['include-handoffs']) msgs = msgs.filter((m) => !m.isHandoff);
  if (args.project) {
    const p = args.project.toLowerCase();
    msgs = msgs.filter((m) => `${m.project || ''} ${m.cwd || ''}`.toLowerCase().includes(p));
  }
  if (args.session) {
    const s = args.session;
    msgs = msgs.filter((m) => m.sessionId.startsWith(s));
  }
  const since = parseBound(args.since, false);
  const until = parseBound(args.until, true);
  if (since != null) msgs = msgs.filter((m) => Date.parse(m.ts) >= since);
  if (until != null) msgs = msgs.filter((m) => Date.parse(m.ts) <= until);
  if (args.regex) {
    let re;
    try { re = new RegExp(args.regex, args['case-sensitive'] ? '' : 'i'); }
    catch (err) { throw new Error(`Invalid --regex: ${err.message}`); }
    msgs = msgs.filter((m) => re.test(m.text || ''));
  }
  msgs.sort((a, b) => a.ts < b.ts ? -1 : 1);
  const total = msgs.length;

  if (args.count) {
    console.log(`${total} messages across ${new Set(msgs.map((m) => m.sessionId)).size} sessions`);
    return;
  }

  const offset = args.offset ? Number(args.offset) : 0;
  const limit = args.limit ? Number(args.limit) : 50;
  const maxChars = args['max-chars'] !== undefined ? Number(args['max-chars']) : 240;
  const rows = msgs.slice(offset, offset + limit).map((m) => {
    const text = maxChars > 0 && (m.text || '').length > maxChars
      ? `${m.text.slice(0, maxChars - 1)}…`
      : (m.text || '');
    return { ...m, displayText: text.replace(/\s+/g, ' ').trim() };
  });

  if (args.json) {
    console.log(JSON.stringify({ total, shown: rows.length, messages: rows }, null, 2));
    return;
  }
  console.log(`Showing ${rows.length} of ${total} messages (${new Set(msgs.map((m) => m.sessionId)).size} sessions)`);
  for (const m of rows) {
    console.log(`${m.ts.slice(0, 10)} ${String(m.project || '?').padEnd(18)} ${m.sessionId.slice(0, 8)} | ${m.displayText}`);
  }
}

try { main(); } catch (err) { console.error(err.message || err); process.exit(1); }
