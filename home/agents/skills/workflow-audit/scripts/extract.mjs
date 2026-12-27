#!/usr/bin/env node
// Read Pi session logs (and optional Paseo metadata) into a normalized dataset.
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';

const HOME = process.env.HOME || os.homedir();
const VALUE_FLAGS = new Set(['days', 'since', 'until', 'out', 'project', 'idle-minutes']);

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i++) {
    const raw = argv[i];
    if (raw === '--all') { args.all = true; continue; }
    if (raw === '--no-paseo') { args['no-paseo'] = true; continue; }
    if (raw === '--help' || raw === '-h') { args.help = true; continue; }
    if (!raw.startsWith('--')) throw new Error(`Unexpected argument: ${raw}`);
    let name = raw.slice(2);
    let value;
    const eq = name.indexOf('=');
    if (eq !== -1) { value = name.slice(eq + 1); name = name.slice(0, eq); }
    else if (VALUE_FLAGS.has(name)) {
      value = argv[++i];
      if (value === undefined) throw new Error(`Missing value for --${name}`);
    } else {
      throw new Error(`Unknown flag: --${name}`);
    }
    args[name] = value;
  }
  return args;
}

function usage() {
  return `Usage: node extract.mjs [options]

Reads ~/.pi/agent/sessions/**/*.jsonl (and optional ~/.paseo metadata), filters to
the requested window, and writes dataset.json + user-messages.tsv.

Options:
  --days N          Window is the last N days (default 30)
  --all             Entire available history
  --since YYYY-MM-DD  Start date (UTC, inclusive); overrides --days
  --until YYYY-MM-DD  End date (UTC, inclusive); default now
  --project TEXT    Only sessions whose project/cwd contains TEXT (case-insensitive)
  --out DIR         Output directory (default /tmp/workflow-audit)
  --idle-minutes N  Gap that ends an "engaged" burst (default 15)
  --no-paseo        Ignore Paseo metadata even if present
  -h, --help        Show this help
`;
}

function walkFiles(dir, suffix) {
  const out = [];
  if (!fs.existsSync(dir)) return out;
  const stack = [dir];
  while (stack.length) {
    const cur = stack.pop();
    let entries;
    try { entries = fs.readdirSync(cur, { withFileTypes: true }); } catch { continue; }
    for (const ent of entries) {
      const p = path.join(cur, ent.name);
      if (ent.isDirectory()) stack.push(p);
      else if (ent.isFile() && (!suffix || p.endsWith(suffix))) out.push(p);
    }
  }
  return out;
}

function sessionFiles(root) {
  // Pi session files live directly in <sessions>/<cwd-slug>/*.jsonl. Deeper
  // *.jsonl files are subagent transcripts/artifacts, not user conversations.
  const out = [];
  if (!fs.existsSync(root)) return out;
  let dirs;
  try { dirs = fs.readdirSync(root, { withFileTypes: true }); } catch { return out; }
  for (const d of dirs) {
    if (!d.isDirectory()) continue;
    const dp = path.join(root, d.name);
    let entries;
    try { entries = fs.readdirSync(dp, { withFileTypes: true }); } catch { continue; }
    for (const f of entries) {
      if (f.isFile() && f.name.endsWith('.jsonl')) out.push(path.join(dp, f.name));
    }
  }
  return out;
}

function parseDateStart(s) {
  const d = new Date(/^\d{4}-\d{2}-\d{2}$/.test(s) ? `${s}T00:00:00.000Z` : s);
  if (Number.isNaN(d.getTime())) throw new Error(`Invalid date: ${s}`);
  return d;
}
function parseDateEnd(s) {
  const d = new Date(/^\d{4}-\d{2}-\d{2}$/.test(s) ? `${s}T23:59:59.999Z` : s);
  if (Number.isNaN(d.getTime())) throw new Error(`Invalid date: ${s}`);
  return d;
}

function contentText(content) {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return '';
  return content
    .filter((c) => c && c.type === 'text')
    .map((c) => c.text || '')
    .join('\n');
}

function contentHasImage(content) {
  return Array.isArray(content) && content.some((c) => c && (c.type === 'image' || c.type === 'image_url'));
}

function loadPaseo() {
  const cwdWorkspace = new Map();
  const agentBySession = new Map();
  const rootProjectName = new Map();
  const projectsFile = path.join(HOME, '.paseo/projects/projects.json');
  const workspacesFile = path.join(HOME, '.paseo/projects/workspaces.v2.json');
  const projectsById = new Map();

  try {
    const projects = JSON.parse(fs.readFileSync(projectsFile, 'utf8'));
    for (const p of projects) {
      projectsById.set(p.projectId, p);
      if (p.rootPath) rootProjectName.set(p.rootPath, p.displayName || path.basename(p.rootPath));
    }
  } catch {}

  try {
    const workspaces = JSON.parse(fs.readFileSync(workspacesFile, 'utf8'));
    for (const w of workspaces) {
      const p = projectsById.get(w.projectId);
      const mainRoot = w.mainRepoRoot || w.worktreeRoot || (w.cwd?.startsWith('/home/admin/dev/') ? w.cwd : null);
      const projectName = p?.displayName || (mainRoot ? path.basename(mainRoot) : null) || w.projectId;
      if (w.cwd) {
        cwdWorkspace.set(w.cwd, {
          workspaceId: w.workspaceId,
          projectId: w.projectId,
          project: projectName,
          branch: w.branch || null,
          worktreeRoot: w.worktreeRoot || null,
          mainRepoRoot: w.mainRepoRoot || null,
          kind: w.kind || null,
          displayName: w.displayName || null,
        });
      }
    }
  } catch {}

  const agentsRoot = path.join(HOME, '.paseo/agents');
  for (const file of walkFiles(agentsRoot, '.json')) {
    let a;
    try { a = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { continue; }
    const sessionId = a.persistence?.sessionId || a.runtimeInfo?.sessionId;
    if (!sessionId) continue;
    const metrics = {};
    for (const m of a.sessionMetrics || []) if (m && m.label) metrics[m.label] = m.value;
    let costUsd = null;
    if (typeof metrics.Cost === 'string') {
      const n = Number(metrics.Cost.replace(/[^0-9.]/g, ''));
      if (!Number.isNaN(n)) costUsd = n;
    }
    let metricToolCalls = null;
    if (typeof metrics['Tool calls'] === 'string') {
      const n = parseInt(metrics['Tool calls'], 10);
      if (!Number.isNaN(n)) metricToolCalls = n;
    }
    agentBySession.set(sessionId, {
      id: a.id || null,
      title: a.title || null,
      provider: a.provider || a.runtimeInfo?.provider || null,
      model: a.runtimeInfo?.model || null,
      cwd: a.cwd || null,
      workspaceId: a.workspaceId || null,
      createdAt: a.createdAt || null,
      updatedAt: a.updatedAt || null,
      lastActivityAt: a.lastActivityAt || null,
      lastUserMessageAt: a.lastUserMessageAt || null,
      status: a.lastStatus || null,
      archivedAt: a.archivedAt || null,
      metrics,
      costUsd,
      metricToolCalls,
    });
  }

  return { cwdWorkspace, agentBySession, rootProjectName };
}

function makeProjectResolver({ cwdWorkspace, rootProjectName }) {
  const cache = new Map();
  return function projectFor(cwd) {
    if (!cwd) return 'unknown';
    if (cache.has(cwd)) return cache.get(cwd);
    let project = cwdWorkspace.get(cwd)?.project || null;
    if (!project) {
      if (cwd.startsWith('/home/admin/dev/')) {
        project = path.basename(cwd);
      } else {
        try {
          const gitFile = path.join(cwd, '.git');
          const stat = fs.statSync(gitFile);
          if (stat.isFile()) {
            const raw = fs.readFileSync(gitFile, 'utf8').trim();
            const m = raw.match(/^gitdir:\s*(.+)$/m);
            if (m) {
              const mainRoot = m[1].split('/.git/worktrees/')[0];
              project = rootProjectName.get(mainRoot) || path.basename(mainRoot);
            }
          }
        } catch {}
      }
    }
    if (!project) project = path.basename(cwd) || cwd;
    cache.set(cwd, project);
    return project;
  };
}

function median(values) {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[mid] : Math.round((sorted[mid - 1] + sorted[mid]) / 2);
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.help) { process.stdout.write(usage()); return; }

  const now = new Date();
  const until = args.until ? parseDateEnd(args.until) : now;
  let since;
  if (args.all) since = new Date(0);
  else if (args.since) since = parseDateStart(args.since);
  else {
    const days = args.days ? Number(args.days) : 30;
    if (!Number.isFinite(days) || days <= 0) throw new Error(`Invalid --days: ${args.days}`);
    since = new Date(now.getTime() - days * 24 * 60 * 60 * 1000);
  }
  if (since > until) throw new Error('since is after until');
  const sinceMs = since.getTime();
  const untilMs = until.getTime();
  const idleMinutes = args['idle-minutes'] ? Number(args['idle-minutes']) : 15;
  if (!Number.isFinite(idleMinutes) || idleMinutes <= 0) throw new Error(`Invalid --idle-minutes: ${args['idle-minutes']}`);
  const idleMs = idleMinutes * 60 * 1000;
  const outDir = path.resolve(args.out || '/tmp/workflow-audit');
  const projectFilter = args.project ? args.project.toLowerCase() : null;

  const paseo = args['no-paseo']
    ? { cwdWorkspace: new Map(), agentBySession: new Map(), rootProjectName: new Map() }
    : loadPaseo();
  const projectFor = makeProjectResolver(paseo);

  const sessionsRoot = path.join(HOME, '.pi/agent/sessions');
  const files = sessionFiles(sessionsRoot);
  const sessions = [];
  const userMessages = [];
  const seenSessionIds = new Set();

  for (const file of files) {
    let lines;
    try { lines = fs.readFileSync(file, 'utf8').split('\n'); } catch { continue; }
    let sessionId = null;
    let cwd = null;
    let model = null;
    let provider = null;
    const events = [];
    const toolCounts = {};

    for (const line of lines) {
      if (!line.trim()) continue;
      let o;
      try { o = JSON.parse(line); } catch { continue; }

      if (o.type === 'session') {
        sessionId = o.id || sessionId;
        cwd = o.cwd || cwd;
        continue;
      }
      if (o.type === 'model_change') {
        model = o.modelId || model;
        provider = o.provider || provider;
        continue;
      }
      if (o.type !== 'message') continue;
      const m = o.message || {};
      const role = m.role;
      if (!['user', 'assistant', 'toolResult'].includes(role)) continue;
      const tsMs = o.timestamp ? Date.parse(o.timestamp) : (typeof m.timestamp === 'number' ? m.timestamp : NaN);
      if (!Number.isFinite(tsMs) || tsMs < sinceMs || tsMs > untilMs) continue;

      if (role === 'user') {
        const text = contentText(m.content);
        events.push({
          tsMs, role, text,
          hasImage: contentHasImage(m.content),
        });
      } else if (role === 'assistant') {
        let textChars = 0;
        let toolCalls = 0;
        if (typeof m.content === 'string') textChars = m.content.length;
        else if (Array.isArray(m.content)) {
          for (const c of m.content) {
            if (!c) continue;
            if (c.type === 'text') textChars += (c.text || '').length;
            else if (c.type === 'toolCall' || c.type === 'tool_use') {
              toolCalls++;
              const name = c.name || c.toolName || '?';
              toolCounts[name] = (toolCounts[name] || 0) + 1;
            }
          }
        }
        events.push({ tsMs, role, textChars, toolCalls });
      } else {
        events.push({ tsMs, role });
      }
    }

    if (!sessionId) {
      const m = path.basename(file).match(/_([0-9a-f-]{36})\.jsonl$/i);
      if (m) sessionId = m[1];
    }
    if (!sessionId || seenSessionIds.has(sessionId)) continue;
    events.sort((a, b) => a.tsMs - b.tsMs);
    const userEvents = events.filter((e) => e.role === 'user');
    if (!userEvents.length) continue;

    const project = projectFor(cwd);
    if (projectFilter && !`${project} ${cwd || ''}`.toLowerCase().includes(projectFilter)) continue;
    seenSessionIds.add(sessionId);

    const turns = [];
    let cur = null;
    for (const ev of events) {
      if (ev.role === 'user') {
        cur = {
          userTs: ev.tsMs,
          lastTs: ev.tsMs,
          text: ev.text || '',
          hasImage: !!ev.hasImage,
          assistantChars: 0,
          toolCalls: 0,
        };
        turns.push(cur);
      } else if (cur) {
        if (ev.tsMs > cur.lastTs) cur.lastTs = ev.tsMs;
        if (ev.role === 'assistant') {
          cur.assistantChars += ev.textChars || 0;
          cur.toolCalls += ev.toolCalls || 0;
        }
      }
    }

    const sessionUserMessages = [];
    for (let i = 0; i < turns.length; i++) {
      const t = turns[i];
      const agentMs = Math.max(0, t.lastTs - t.userTs);
      const responseLagMs = i + 1 < turns.length ? Math.max(0, turns[i + 1].userTs - t.lastTs) : null;
      const text = t.text.trim() ? t.text : (t.hasImage ? '[image]' : '');
      const msg = {
        id: `${sessionId}:${i}`,
        sessionId,
        project,
        cwd,
        ts: new Date(t.userTs).toISOString(),
        turnIndex: i,
        text,
        chars: text.length,
        isHandoff: /^<chat-history-summary>/i.test(text.trim()),
        hasImage: t.hasImage,
        agentMs,
        responseLagMs,
        assistantChars: t.assistantChars,
        toolCalls: t.toolCalls,
      };
      sessionUserMessages.push(msg);
      userMessages.push(msg);
    }

    let engagedProxyMs = 0;
    let engagedBlocks = 1;
    let maxEventGapMs = 0;
    for (let i = 1; i < events.length; i++) {
      const gap = Math.max(0, events[i].tsMs - events[i - 1].tsMs);
      if (gap > maxEventGapMs) maxEventGapMs = gap;
      if (gap <= idleMs) engagedProxyMs += gap;
      else engagedBlocks++;
    }

    let maxUserGapMs = 0;
    for (let i = 1; i < turns.length; i++) {
      const gap = Math.max(0, turns[i].userTs - turns[i - 1].userTs);
      if (gap > maxUserGapMs) maxUserGapMs = gap;
    }

    const editCalls = (toolCounts.edit || 0) + (toolCounts.write || 0);
    const totalToolCalls = Object.values(toolCounts).reduce((a, b) => a + b, 0);
    const paseoAgent = paseo.agentBySession.get(sessionId) || null;
    const workspace = paseo.cwdWorkspace.get(cwd) || null;
    const session = {
      id: sessionId,
      file,
      cwd: cwd || null,
      project,
      model,
      provider,
      workspace,
      paseo: paseoAgent,
      firstEventAt: new Date(events[0].tsMs).toISOString(),
      lastEventAt: new Date(events[events.length - 1].tsMs).toISOString(),
      elapsedMs: Math.max(0, events[events.length - 1].tsMs - events[0].tsMs),
      engagedProxyMs,
      engagedBlocks,
      maxEventGapMs,
      maxUserGapMs,
      userTurns: turns.length,
      handoffTurns: sessionUserMessages.filter((m) => m.isHandoff).length,
      userChars: sessionUserMessages.reduce((a, m) => a + m.chars, 0),
      assistantChars: turns.reduce((a, t) => a + t.assistantChars, 0),
      toolCalls: totalToolCalls,
      toolCounts,
      editCalls,
      noEdit: editCalls === 0,
      medianTurnMs: median(turns.map((t, i) => Math.max(0, t.lastTs - t.userTs))),
    };
    sessions.push(session);
  }

  fs.mkdirSync(outDir, { recursive: true });
  const dataset = {
    meta: {
      generatedAt: new Date().toISOString(),
      window: { since: since.toISOString(), until: until.toISOString() },
      filters: { project: args.project || null },
      idleMinutes,
      all: !!args.all,
      paseoUsed: !args['no-paseo'],
      sessionsRoot,
      paseoMatchedSessions: sessions.filter((s) => s.paseo).length,
    },
    sessions,
    userMessages,
  };
  fs.writeFileSync(path.join(outDir, 'dataset.json'), JSON.stringify(dataset));

  const esc = (s) => String(s).replace(/\\/g, '\\\\').replace(/\t/g, '\\t').replace(/\r?\n/g, '\\n');
  const tsv = ['tsISO\tsessionId\tproject\tturnIndex\tchars\tisHandoff\tagentMs\tresponseLagMs\ttext'];
  for (const m of userMessages) {
    tsv.push([
      m.ts, m.sessionId, m.project, m.turnIndex, m.chars, m.isHandoff ? 1 : 0,
      m.agentMs ?? '', m.responseLagMs ?? '', esc(m.text),
    ].join('\t'));
  }
  fs.writeFileSync(path.join(outDir, 'user-messages.tsv'), tsv.join('\n') + '\n');

  const handoffs = userMessages.filter((m) => m.isHandoff).length;
  const matched = sessions.filter((s) => s.paseo).length;
  console.log(`Wrote ${sessions.length} sessions, ${userMessages.length} user messages (${handoffs} handoff payloads) to ${outDir}`);
  console.log(`Window: ${args.all ? 'all history' : since.toISOString().slice(0, 10)} → ${until.toISOString().slice(0, 10)}; Paseo metadata matched ${matched}/${sessions.length} sessions`);
}

try {
  main();
} catch (err) {
  console.error(err.message || err);
  process.exit(1);
}
