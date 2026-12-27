#!/usr/bin/env node
// Compute deterministic summary metrics and candidate friction signals from a
// workflow-audit dataset.
import fs from 'node:fs';
import path from 'node:path';

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i++) {
    const raw = argv[i];
    if (raw === '--help' || raw === '-h') { args.help = true; continue; }
    if (!raw.startsWith('--')) throw new Error(`Unexpected argument: ${raw}`);
    let name = raw.slice(2);
    let value;
    const eq = name.indexOf('=');
    if (eq !== -1) { value = name.slice(eq + 1); name = name.slice(0, eq); }
    else { value = argv[++i]; if (value === undefined) throw new Error(`Missing value for --${name}`); }
    args[name] = value;
  }
  return args;
}

function usage() {
  return `Usage: node summarize.mjs [--dir DIR]

Reads dataset.json from DIR (default /tmp/workflow-audit) and writes
summary.md + summary.json with project/time breakdowns and candidate signals.

Options:
  --dir DIR   Directory containing dataset.json
  -h, --help  Show this help
`;
}

const SIGNALS = [
  ['commit/push/merge/PR instructions',
    /^(commit|push|merge)\b|(commit and push|commit.*push|push.*(to )?(main|master|branch|mr|pr)|please merge|merge (it|this|that|the|my)|create (a )?(pr|mr|pull request)|open (a )?(pr|mr)|rebase|squash)/i],
  ['manual rebuild/deploy/reboot reports',
    /\b(i('ve| have)? (rebuilt|redeployed|deployed|rebooted|restarted|did (a |the )?(rebuild|snapshot|deploy|removal|swap))|(it'?s|it has|its) been (rebuilt|deployed|redeployed)|i just rebuilt|rebuilt,? (and|now)|i did a rebuild|done the removal|i('ve| have) swapped|deployed now|deployed in infra|ok i redeployed|i redeployed|i'?ve deployed)\b/i],
  ['“I will rebuild/deploy” / planning manual step',
    /(i'?ll (rebuild|deploy|apply|run)|i will (rebuild|deploy|apply|run)|i can run|i will deploy|ill rebuild)/i],
  ['check/validate/status follow-ups',
    /(check (the )?status|check .*once it'?s done|how are things|how does .* look|is it working|please validate|can you validate|is the .* running now|take a look|what'?s the state|just probe)/i],
  ['pin/npins/dotfiles update requests',
    /(update|bump|pull|re-?pin|merge).{0,30}(dotfiles|pin|npins)|dotfiles.{0,20}(pin|bump|update)|npins (update|bump)|has that new npins/i],
  ['explicit failing/down/health triage',
    /\b(are|is|were) .{0,30}(down|healthy|unhealthy|failing|broken)|\b(services?|vm|jellyfin|komga|radarr|sonarr|wireguard|trackers)\b.{0,30}\b(failing|down|health|healthy)\b|health of|service health|how are my services|why is my .*failing|some services.*failing/i],
  ['media stack (jellyfin/arr/qbit/tdarr/immich/komga)',
    /\b(jellyfin|radarr|sonarr|bazarr|qz?bittorrent|tdarr|immich|komga|audiobookshelf|prowlarr|jellyseerr|nixflix|seeding|hardlink)\b/i],
  ['networking (tailscale/wireguard/router/nat/dns/proxy)',
    /\b(tailscale|wireguard|derp|direct connection|cgnat|holepunch|vps|router|unifi|opensense|pfsense|firewall|masquerade|\bnat\b|egress|\bdns\b|desec|reverse proxy|caddy|ipv6|pq keys|\bech\b|subnet)\b/i],
  ['backup/storage (restic/zfs/drives/smart)',
    /\b(restic|backup|zfs|raidz|\braid\b|pool|nvme|ssd|hard drive|drives?|disk|smart|scrub|storage|snapshot)\b/i],
  ['review workflow / review comments',
    /(<skill name="reviewing-changes"|reviewing-changes|review job|review attachment|address (this|that) (code )?review|address.*comments|paseo review)/i],
  ['agent harness/meta (fish, skills, rules, models, worktrees)',
    /\b(paseo|pi\b|skill|subagent|agent rule|AGENTS|CLAUDE|system prompt|harness|deepseek|opencode|worktree|context limit|reviewing-changes|writing-good-skills|plain english|simple english|fish shell|completion|model|prompt)\b/i],
  ['context handoff / repeat / find old chat',
    /(<chat-history-summary>|send that last message again|find a chat|find the ticket|chat history|summarize everything|where are we|what did we do)/i],
  ['CI failure / workflow run',
    /(actions\/runs|why fail|failing ci|ci fail|workflow|pipeline|mr.*fail|pr.*fail)/i],
  ['pasted logs/output/commands',
    /(\n|(^|\n)(warning:|error:|npm warn|❱|\$ |# |journalctl|systemctl|restarting the following units|starting the following units|activating|Dec |Sep |Oct |Nov )|(at )?[0-9]{2}:[0-9]{2}:[0-9]{2}|https?:\/\/\S+\/actions\/runs\/)/i],
  ['question / research prompt',
    /^(\s*)(what|why|how|does|do |did |is |are |can |could |would |should |where|when|which|who|explain|tell me|compare|summarize|thoughts|opinion)\b|\?/i],
];

function fmtDuration(ms) {
  if (ms == null || !Number.isFinite(ms)) return '—';
  const abs = Math.abs(ms);
  if (abs < 60000) return `${Math.round(ms / 1000)}s`;
  if (abs < 3600000) return `${(ms / 60000).toFixed(1)}m`;
  if (abs < 86400000) return `${(ms / 3600000).toFixed(1)}h`;
  return `${(ms / 86400000).toFixed(1)}d`;
}

function fmtHours(ms) {
  return `${((ms || 0) / 3600000).toFixed(1)}h`;
}

function median(values) {
  const a = values.filter((v) => Number.isFinite(v)).sort((x, y) => x - y);
  if (!a.length) return null;
  const mid = Math.floor(a.length / 2);
  return a.length % 2 ? a[mid] : (a[mid - 1] + a[mid]) / 2;
}
function percentile(values, p) {
  const a = values.filter((v) => Number.isFinite(v)).sort((x, y) => x - y);
  if (!a.length) return null;
  const idx = Math.min(a.length - 1, Math.max(0, Math.ceil(p * a.length) - 1));
  return a[idx];
}
function pct(part, total) {
  if (!total) return '0%';
  return `${Math.round((part / total) * 100)}%`;
}
function escCell(s) {
  return String(s ?? '').replace(/\|/g, '\\|').replace(/\r?\n/g, ' ').replace(/\s+/g, ' ').trim();
}
function snippet(s, max = 110) {
  const t = escCell(s);
  return t.length > max ? `${t.slice(0, max - 1)}…` : t;
}
function normalizeMessage(s) {
  return s.toLowerCase().replace(/[^a-z0-9\s]/g, ' ').replace(/\s+/g, ' ').trim();
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.help) { process.stdout.write(usage()); return; }
  const dir = path.resolve(args.dir || '/tmp/workflow-audit');
  const datasetPath = path.join(dir, 'dataset.json');
  if (!fs.existsSync(datasetPath)) throw new Error(`Missing ${datasetPath}; run extract.mjs first`);
  const data = JSON.parse(fs.readFileSync(datasetPath, 'utf8'));
  const sessions = data.sessions || [];
  const allMsgs = data.userMessages || [];
  const cleanMsgs = allMsgs.filter((m) => !m.isHandoff);
  const sessionsById = new Map(sessions.map((s) => [s.id, s]));

  const stats = {
    meta: data.meta,
    coverage: {
      sessions: sessions.length,
      userMessages: allMsgs.length,
      nonHandoffMessages: cleanMsgs.length,
      handoffMessages: allMsgs.length - cleanMsgs.length,
      handoffSessions: new Set(allMsgs.filter((m) => m.isHandoff).map((m) => m.sessionId)).size,
      activeDays: new Set(allMsgs.map((m) => m.ts.slice(0, 10))).size,
      projects: new Set(sessions.map((s) => s.project)).size,
      paseoMatchedSessions: sessions.filter((s) => s.paseo).length,
      paseoCostUsd: sessions.reduce((a, s) => a + (Number.isFinite(s.paseo?.costUsd) ? s.paseo.costUsd : 0), 0),
    },
    sessions: {},
    projects: [],
    signals: [],
    repeatedMessages: [],
    handoffs: {},
    topSessions: [],
  };

  // Session-level metrics and turn distribution.
  const turnCounts = sessions.map((s) => s.userTurns).sort((a, b) => a - b);
  const noEdit = sessions.filter((s) => s.noEdit).length;
  const spans = sessions.map((s) => s.elapsedMs);
  const engagedHours = sessions.reduce((a, s) => a + (s.engagedProxyMs || 0), 0) / 3600000;
  const turnDist = { '1': 0, '2-3': 0, '4-9': 0, '10-29': 0, '30+': 0 };
  for (const n of turnCounts) {
    if (n === 1) turnDist['1']++;
    else if (n <= 3) turnDist['2-3']++;
    else if (n <= 9) turnDist['4-9']++;
    else if (n <= 29) turnDist['10-29']++;
    else turnDist['30+']++;
  }
  stats.sessions = {
    medianTurns: median(turnCounts),
    meanTurns: turnCounts.length ? +(turnCounts.reduce((a, b) => a + b, 0) / turnCounts.length).toFixed(1) : 0,
    turnDistribution: turnDist,
    noEditSessions: noEdit,
    noEditShare: pct(noEdit, sessions.length),
    totalEngagedProxyHours: +engagedHours.toFixed(1),
    medianElapsedMs: median(spans),
    p75ElapsedMs: percentile(spans, 0.75),
    sessionsOver1h: sessions.filter((s) => s.elapsedMs > 3600000).length,
    sessionsMultiDay: sessions.filter((s) => new Date(s.firstEventAt).toDateString() !== new Date(s.lastEventAt).toDateString()).length,
    sessionsWithLongUserGap: sessions.filter((s) => (s.maxUserGapMs || 0) > 2 * 3600000).length,
  };

  // Response lag buckets and agent turn durations (excluding handoff payloads for lag).
  const lagValues = cleanMsgs.map((m) => m.responseLagMs).filter((v) => Number.isFinite(v));
  const lagBuckets = [
    ['<5m', 0], ['5–30m', 0], ['30m–2h', 0], ['2–12h', 0], ['>12h', 0],
  ];
  for (const v of lagValues) {
    if (v < 5 * 60000) lagBuckets[0][1]++;
    else if (v < 30 * 60000) lagBuckets[1][1]++;
    else if (v < 120 * 60000) lagBuckets[2][1]++;
    else if (v < 720 * 60000) lagBuckets[3][1]++;
    else lagBuckets[4][1]++;
  }
  const agentValues = allMsgs.map((m) => m.agentMs).filter((v) => Number.isFinite(v));
  stats.timing = {
    responseLagSamples: lagValues.length,
    responseLagBuckets: Object.fromEntries(lagBuckets.map(([k, v]) => [k, v])),
    responseLagMedianMs: median(lagValues),
    agentTurnSamples: agentValues.length,
    agentTurnMedianMs: median(agentValues),
    agentTurnP75Ms: percentile(agentValues, 0.75),
    agentTurnP90Ms: percentile(agentValues, 0.9),
    totalAgentTurnHours: +(agentValues.reduce((a, b) => a + b, 0) / 3600000).toFixed(1),
  };

  // Per-project rollup.
  const projectMap = new Map();
  for (const s of sessions) {
    if (!projectMap.has(s.project)) {
      projectMap.set(s.project, {
        project: s.project, sessions: 0, userMessages: 0, handoffs: 0, days: new Set(),
        noEditSessions: 0, engagedProxyMs: 0, turns: [], editSessions: 0,
      });
    }
    const p = projectMap.get(s.project);
    p.sessions++;
    if (s.noEdit) p.noEditSessions++;
    else p.editSessions++;
    p.engagedProxyMs += s.engagedProxyMs || 0;
    p.turns.push(s.userTurns);
  }
  for (const m of allMsgs) {
    if (!m.project) continue;
    if (!projectMap.has(m.project)) {
      projectMap.set(m.project, {
        project: m.project, sessions: 0, userMessages: 0, handoffs: 0, days: new Set(),
        noEditSessions: 0, engagedProxyMs: 0, turns: [], editSessions: 0,
      });
    }
    const p = projectMap.get(m.project);
    if (m.isHandoff) p.handoffs++;
    else {
      p.userMessages++;
      p.days.add(m.ts.slice(0, 10));
    }
  }
  stats.projects = [...projectMap.values()]
    .map((p) => ({
      ...p,
      days: p.days.size,
      medianTurns: median(p.turns),
      engagedProxyHours: +(p.engagedProxyMs / 3600000).toFixed(1),
      turns: undefined,
      engagedProxyMs: undefined,
    }))
    .sort((a, b) => b.userMessages - a.userMessages || b.sessions - a.sessions);

  // Candidate signals (overlapping; validate before using).
  for (const [name, re] of SIGNALS) {
    const hit = cleanMsgs.filter((m) => re.test(m.text));
    stats.signals.push({
      name,
      messages: hit.length,
      sessions: new Set(hit.map((m) => m.sessionId)).size,
      shareSessions: pct(new Set(hit.map((m) => m.sessionId)).size, sessions.length),
    });
  }

  // Repeated normalized user messages across distinct sessions.
  const repeatMap = new Map();
  for (const m of cleanMsgs) {
    const norm = normalizeMessage(m.text || '');
    if (norm.length < 8 || norm.length > 300) continue;
    if (!repeatMap.has(norm)) repeatMap.set(norm, { sessions: new Set(), count: 0, sample: m.text });
    const r = repeatMap.get(norm);
    r.sessions.add(m.sessionId);
    r.count++;
  }
  stats.repeatedMessages = [...repeatMap.values()]
    .filter((r) => r.sessions.size >= 2)
    .sort((a, b) => b.sessions.size - a.sessions.size || b.count - a.count)
    .slice(0, 25)
    .map((r) => ({ sessions: r.sessions.size, count: r.count, text: snippet(r.sample, 160) }));

  // Handoff rollup.
  const handoffMsgs = allMsgs.filter((m) => m.isHandoff);
  const handoffByMonth = {};
  for (const m of handoffMsgs) {
    const mo = m.ts.slice(0, 7);
    handoffByMonth[mo] = (handoffByMonth[mo] || 0) + 1;
  }
  const handoffSources = new Map();
  for (const m of handoffMsgs) {
    const match = m.text.match(/Source agent:\s*([^\n\[]+)/);
    const title = (match ? match[1] : 'unknown').trim().replace(/\s+/g, ' ').slice(0, 120);
    handoffSources.set(title, (handoffSources.get(title) || 0) + 1);
  }
  stats.handoffs = {
    messages: handoffMsgs.length,
    sessions: stats.coverage.handoffSessions,
    shareOfSessions: pct(stats.coverage.handoffSessions, sessions.length),
    byMonth: handoffByMonth,
    repeatedSources: [...handoffSources.entries()]
      .filter(([, n]) => n >= 2)
      .sort((a, b) => b[1] - a[1])
      .slice(0, 12)
      .map(([title, count]) => ({ title, count })),
  };

  // Top sessions by user turns.
  const msgsBySession = new Map();
  for (const m of cleanMsgs) {
    if (!msgsBySession.has(m.sessionId)) msgsBySession.set(m.sessionId, []);
    msgsBySession.get(m.sessionId).push(m);
  }
  stats.topSessions = [...sessions]
    .sort((a, b) => b.userTurns - a.userTurns)
    .slice(0, 15)
    .map((s) => {
      const msgs = (msgsBySession.get(s.id) || []).sort((a, b) => a.ts < b.ts ? -1 : 1);
      const first = msgs[0]?.text || '(no non-handoff user message)';
      return {
        id: s.id,
        date: s.firstEventAt.slice(0, 10),
        project: s.project,
        turns: s.userTurns,
        engagedProxyHours: +((s.engagedProxyMs || 0) / 3600000).toFixed(1),
        noEdit: s.noEdit,
        firstMessage: snippet(first, 110),
      };
    });

  // Write summary files.
  fs.writeFileSync(path.join(dir, 'summary.json'), JSON.stringify(stats, null, 2));

  const lines = [];
  const win = data.meta.window;
  lines.push('# Workflow audit summary');
  lines.push('');
  lines.push(`- Window: ${data.meta.all ? 'all history' : win.since.slice(0, 10)} → ${win.until.slice(0, 10)}`);
  lines.push(`- Sessions: **${stats.coverage.sessions}**, user messages: **${stats.coverage.userMessages}** (${stats.coverage.handoffMessages} handoff payloads), active days: **${stats.coverage.activeDays}**, projects: **${stats.coverage.projects}**`);
  lines.push(`- Paseo metadata matched: ${stats.coverage.paseoMatchedSessions}/${stats.coverage.sessions} sessions${stats.coverage.paseoCostUsd ? `; known cost sum $${stats.coverage.paseoCostUsd.toFixed(2)}` : ''}`);
  lines.push(`- Engaged-time proxy total: **${stats.sessions.totalEngagedProxyHours}h** (sum over sessions; may overlap across parallel sessions; gaps ≤ ${data.meta.idleMinutes}m count as engaged). **Not reading time.**`);
  lines.push('');
  lines.push('## Projects');
  lines.push('');
  lines.push('| Project | Sessions | User msgs | Handoffs | Days | No-edit sessions | Median turns | Engaged proxy |');
  lines.push('|---|---:|---:|---:|---:|---:|---:|---:|');
  for (const p of stats.projects) {
    lines.push(`| ${escCell(p.project)} | ${p.sessions} | ${p.userMessages} | ${p.handoffs} | ${p.days} | ${p.noEditSessions} | ${p.medianTurns ?? '—'} | ${p.engagedProxyHours}h |`);
  }
  lines.push('');
  lines.push('## Session shape and time proxies');
  lines.push('');
  lines.push(`- Turns per session: 1=${turnDist['1']}, 2–3=${turnDist['2-3']}, 4–9=${turnDist['4-9']}, 10–29=${turnDist['10-29']}, 30+=${turnDist['30+']}; median **${stats.sessions.medianTurns}**, mean **${stats.sessions.meanTurns}**.`);
  lines.push(`- No-edit sessions (no edit/write tool call): **${noEdit}/${sessions.length} (${stats.sessions.noEditShare})**.`);
  lines.push(`- Session elapsed: median ${fmtDuration(stats.sessions.medianElapsedMs)}, p75 ${fmtDuration(stats.sessions.p75ElapsedMs)}; >1h: ${stats.sessions.sessionsOver1h}; multi-day: ${stats.sessions.sessionsMultiDay}; with >2h user gap: ${stats.sessions.sessionsWithLongUserGap}.`);
  lines.push(`- Response lag (handoff payloads excluded): median ${fmtDuration(stats.timing.responseLagMedianMs)}; buckets ` +
    lagBuckets.map(([k, v]) => `${k} ${pct(v, stats.timing.responseLagSamples)}`).join(', ') + `.`);
  lines.push(`- Agent turn duration: median ${fmtDuration(stats.timing.agentTurnMedianMs)}, p75 ${fmtDuration(stats.timing.agentTurnP75Ms)}, p90 ${fmtDuration(stats.timing.agentTurnP90Ms)}; sum ${stats.timing.totalAgentTurnHours}h across turns.`);
  lines.push('');
  lines.push('_Response lag mixes reading, typing, manual commands, and time away; do not call it reading time._');
  lines.push('');
  lines.push('## Candidate friction signals');
  lines.push('');
  lines.push('_Overlapping regex counts; validate by sampling with `query.mjs` before drawing conclusions._');
  lines.push('');
  lines.push('| Signal | Messages | Sessions | Share of sessions |');
  lines.push('|---|---:|---:|---:|');
  for (const s of stats.signals) lines.push(`| ${escCell(s.name)} | ${s.messages} | ${s.sessions} | ${s.shareSessions} |`);
  lines.push('');
  lines.push('## Repeated messages across sessions');
  lines.push('');
  if (!stats.repeatedMessages.length) lines.push('_None._');
  else {
    lines.push('| Sessions | Count | Message |');
    lines.push('|---:|---:|---|');
    for (const r of stats.repeatedMessages) lines.push(`| ${r.sessions} | ${r.count} | ${escCell(r.text)} |`);
  }
  lines.push('');
  lines.push('## Handoffs');
  lines.push('');
  lines.push(`${stats.handoffs.messages} handoff payloads across ${stats.handoffs.sessions} sessions (${stats.handoffs.shareOfSessions} of sessions) by month: ${Object.entries(handoffByMonth).map(([k, v]) => `${k}:${v}`).join(', ') || 'none'}.`);
  if (stats.handoffs.repeatedSources.length) {
    lines.push('');
    lines.push('Repeated source topics:');
    for (const r of stats.handoffs.repeatedSources) lines.push(`- ${r.count}× ${escCell(r.title)}`);
  }
  lines.push('');
  lines.push('## Sessions with most user turns');
  lines.push('');
  lines.push('| Date | Project | Turns | Engaged | No-edit | First message | Session |');
  lines.push('|---|---|---:|---:|---|---|---|');
  for (const s of stats.topSessions) {
    lines.push(`| ${s.date} | ${escCell(s.project)} | ${s.turns} | ${s.engagedProxyHours}h | ${s.noEdit ? 'yes' : 'no'} | ${escCell(s.firstMessage)} | \`${s.id.slice(0, 8)}\` |`);
  }
  lines.push('');

  fs.writeFileSync(path.join(dir, 'summary.md'), lines.join('\n'));
  console.log(`Wrote ${path.join(dir, 'summary.md')}, ${path.join(dir, 'summary.json')}`);
}

try { main(); } catch (err) { console.error(err.message || err); process.exit(1); }
