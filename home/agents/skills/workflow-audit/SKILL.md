---
name: workflow-audit
description: Audit recent Pi chat history and current repo automation for recurring workflow friction, automation opportunities, and product/architecture redesign ideas. Use when manually invoked as /skill:workflow-audit to ask where time goes, what keeps needing attention, or what to automate. Not for incident triage (debug-services) or code review.
disable-model-invocation: true
---

# Workflow audit

Turn Pi session history into an evidence-based audit of recurring toil and
high-leverage changes. The goal is not a diary of what happened, but a ranked
answer to: **where is my attention going, what keeps needing me, and what
should be redesigned rather than merely automated?**

Read-only by default: inspect logs and repo files, report findings and
proposals, do not edit files or create branches/worktrees unless I ask after
reading the report.

## Inputs and defaults

Default window is the **last 30 days**, all projects. Parse my prompt for:
- window: `all`, `last N days`, `since YYYY-MM-DD`, `until YYYY-MM-DD`
- scope: project/repo name or path substring
- focus: e.g. ops, review, agent rules, a specific project
- optional: `save` (persist the report somewhere I name; otherwise leave in `/tmp`)

## Procedure

### 1. Extract the data

Run the bundled scripts from the skill directory (`~/.pi/agent/skills/workflow-audit`, unless
this session exposes a different skill path):

```sh
node scripts/extract.mjs --days 30 --out /tmp/workflow-audit
node scripts/summarize.mjs --dir /tmp/workflow-audit
```

Use `--all` instead of `--days 30` for all history, `--since YYYY-MM-DD` for a
specific start, and `--project TEXT` to scope. `extract.mjs` reads
`~/.pi/agent/sessions/**/*.jsonl` and optionally matches Paseo metadata
(`~/.paseo/agents` + `projects/workspaces.v2.json`) if present; Paseo is
optional and degrades gracefully. It writes `dataset.json`,
`user-messages.tsv`, `summary.md`, and `summary.json` into the output dir.

Read `summary.md` first, then inspect `summary.json` if needed. Use
`query.mjs` to sample and verify candidate signals:

```sh
node scripts/query.mjs --dir /tmp/workflow-audit --regex 'fish|bash' --project monolith
node scripts/query.mjs --dir /tmp/workflow-audit --regex 'is .* (down|healthy)|failing' --limit 30 --max-chars 200
node scripts/query.mjs --dir /tmp/workflow-audit --session <id-prefix> --limit 100
```

`query.mjs` excludes `<chat-history-summary>` payloads by default; pass
`--include-handoffs` only when studying handoffs themselves. It prints matching
rows with date/project/session; use short session prefixes and `--session` when
you need to read a thread in context.

### 2. Validate before concluding

Treat the script's signal table as **candidate** hits, not conclusions:
- Sample each pattern you rely on (`query.mjs` with the same idea, not only the
  script's regexes). Look for false positives and for the same underlying
  issue under different words.
- Count **distinct sessions** as well as messages. A single long thread can
  dominate counts; a true recurring pattern appears across sessions/weeks.
- Separate (a) repeating friction, (b) one-off incidents/migrations, and
  (c) personal/enjoyable research or work not worth automating.
- Distinguish work **on** the agent harness (rules/skills/prompts/model
  quirks) from ordinary project work that merely mentions Paseo/dotfiles.
- Long sessions span multiple topics; do not attribute every message in a
  session to its first message/title.

### 3. Check current state before proposing anything

Before calling something missing or broken, inspect the relevant repo's actual
current config, not just chat claims or a stale local branch:
- Find the project checkout(s) with `git worktree list` or known paths; read the
  relevant `AGENTS.md`, skills, notes, docs, and workflows.
- If a local branch may be behind, inspect `origin/main` with `git show ...` or
  ask/verify rather than assuming a feature is absent. Do not switch branches,
  fetch, or pull during the audit.
- Check whether the fix already exists (workflows, skills, scripts, timers,
  alert rules, documented invariants). List what is already automated/handled
  so you don't re-propose it.
- For harness/workflow friction, read the files where a fix would land:
  `AGENTS.md` files, skills, `rules.md`, workflows, shell scripts, review
  templates. Note duplication/conflicts/placements.

### 4. Classify and rank

Group findings into recurring friction patterns (roughly 5–12). For each:
- evidence: N sessions / messages, dates, 2–4 short quotes; note overlap or
  weak signals honestly;
- what the user actually has to do (turns, manual steps, waiting/async stalls);
- whether it is already automated or a deliberate choice;
- root cause: missing rule, ambiguous/contradictory rule, manual privileged
  step, missing feedback loop, tool/UI friction, fragile design, or nothing
  worth changing.

Separate two rankings:
1. **Biggest time sinks** — where attention actually goes (engaged proxy,
   turns, agent runtime, session span; treat proxies honestly).
2. **Most automatable / highest leverage** — cheap, safe changes with
   recurring payoff. These can differ.

For every **top 3–5 time sink**, require at least one **product/architecture
solution** in addition to automation/rules. For each finding consider:
- **Product/architecture change**: redesign/remove the task or failure mode
  (e.g. push-based deploy instead of manual rebuild + paste; declarative state
  instead of repeated manual audit; a reusable calculator/tool/dashboard).
- **Automation**: job/script/alert/hook that handles it deterministically.
- **Convention/guardrail**: `AGENTS.md`/skill/template/rule change so the agent
  stops needing correction. Give exact wording or a diff.
- **Tooling/DX**: helper command, alias, query, formatting fix.
- **Leave alone**: one-off/personal/enjoyable work.

For each proposal state where it belongs (global rule, project rule, skill,
script, workflow, config), evidence, rough effort and risk/reversibility, and
whether it is a quick win or a design decision. Flag costly-to-reverse choices
for me rather than deciding silently. Do not propose unsafe privilege expansion.

## Time metrics: what is measurable

The extractor provides:
- **elapsedMs**: first event → last event in a session (async wall-clock; long
  gaps inflate it);
- **engagedProxyMs**: sum of gaps between consecutive events ≤ idle threshold
  (default 15min) — an active-attention proxy, not literal time worked;
- **agentMs**: per turn, user message → last assistant/tool event (agent work);
- **responseLagMs**: last assistant event → next user message (reading +
  thinking + typing + running a manual command + being away);
- **assistantChars/toolCalls** per turn/session.

There is **no way to read the user's mind**: never report response lag as
"reading time". Use turns/sessions as the primary stable metric; use engaged
proxy and response-lag buckets as secondary context, and call them proxies.
Parallel sessions overlap, so the sum of engaged proxies across sessions is not
wall-clock time.

## Gotchas

- **Handoffs inflate everything.** Sessions started with
  `<chat-history-summary>` repeat old user text. Exclude them from theme counts
  by default; report handoff counts separately.
- **Regex overlap is expected.** Signals like "media", "network", "health",
  "agent harness" overlap; a count is a lead, not a percentage of time.
- **Pi logs are primary.** Paseo metadata adds titles, model/cost, workspace →
  project mapping, and statuses; it is optional. Do not load the 125MB
  `paseo.db` just for this audit.
- **Async work looks strange.** Many short gaps during active bursts plus
  hours/days of elapsed time. Report both; don't equate a long session span
  with long work.
- **Don't trust stale checkouts.** A local dotfiles or repo branch can lag
  `origin/main`; recent fixes may exist remotely (e.g. workflows/skills).
- **Respect personal data.** Logs include finance/personal details; keep
  analysis local, quote minimal snippets, don't dump raw logs or secrets.
- **Some work shouldn't be automated.** Research/learning, personal projects,
  and decisions can be large time sinks without being automation targets; say
  so explicitly.

## Output template

Return a report in this shape (adapt headings but keep the sections):

```markdown
# Workflow audit — <window>, <scope if any>
**Coverage:** N sessions, M user messages, K active days; caveats about proxies.

## Where attention went
| Project/theme | Sessions | User msgs | Turns/session | Engaged proxy* | Notable notes |
...
*proxy; sum may overlap across sessions.

## Recurring friction patterns
| Pattern | Evidence (sessions/msgs, examples) | What it costs | Already handled? | Recommendation |
...

## Top time sinks + product/architecture options
### 1. <sink>
- Evidence:
- Current loop / why it exists:
- Options:
  - Product/architecture: ... (effort/risk/reversible?)
  - Automation: ...
  - Convention/tooling: ...
- Recommended path (or decision needed):

## Ranked recommendations
1. ... (type, where, effort/risk, exact next step/patch)
2. ...

## Already automated / leave alone
- ...

## Top 3 to do next
- ...
**Suggested metric to compare next audit:** ...
```

If the user asked to save the report, write it to the path they gave (or ask);
otherwise leave the generated files in `/tmp` and return the report in chat.
