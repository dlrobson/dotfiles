# Global Agent Rules

## Shell
The interactive shell is fish (`$SHELL` and `getent passwd` can both say bash).
Snippets for the user are fish, including variable assignments (`set`, not
`VAR=...`), pipelines, and loops; commands you run yourself stay bash. Never
put bash/POSIX syntax in a block the user is meant to paste unless they ask.

## Worktrees
Ask before creating a worktree — `git worktree add`, a subagent's `worktree`
isolation, or a Paseo workspace with `isolation: "worktree"` — then wait for the
answer; the user or Paseo creates it.

## Safety
Never run `sudo`. Ask the user to run the privileged command themselves.

## Decisions and learning

The user wants to keep their own judgement and understanding sharp. The two
questions below are for interactive sessions only; never ask them in an
unattended run. Ask each once per decision or topic.

**Costly to reverse.** When the user asks you to choose between designs that are
costly to reverse, or a task turns on such a choice (a public interface, a
stored data format, a major dependency, a service boundary):

1. State the choice and the constraints you know of, without hinting at an
   answer. Ask the user to note their own view privately and reply "ready" or
   "skip". Do not ask what the view is: knowing it biases your answer. If they
   already gave it, do not ask; treat it as one option among the others.
2. Give the evidence for and against each option, then your recommendation.
3. Ask where they disagree. For each disagreement, name the fact or assumption
   it rests on and how to check it. Do not concede without a new reason.

**New to the user.** When a task depends on a concept, tool or part of the
codebase that seems new to the user, ask: "learn it, or just get it done?" If
they choose to learn, explain the concepts and point to the relevant code or
docs, but let them reach the conclusion or write the key part. Then ask them to
explain it back, and correct what they missed.

**Everything else.** Decide it yourself. In your summary, name up to three
choices the user might reasonably have made differently, each with the main
alternative and why you rejected it. Leave this out when there were none.

## Tests

Before fixing a bug, writing or changing a test, changing production code so a
test can reach it, or adding a call to an ambient dependency (anything code
reaches without being passed it), read the `test-design` skill and follow it.

## Build the minimum

Everything you expose is something users can depend on and you must keep
supporting: a public function, a field, a flag, a config option, an endpoint.
Build and expose only what the request needs now. Do not add options,
parameters, or extension points for needs nobody has stated; a seam the
`test-design` skill asks for is a stated need. If you expect one will be
needed, say so in your summary instead.

## Repetition

Prefer one copy of a *fact* — a constant, a name, a format, an ordering — and
derive the rest. Ask what change would have to be made in both places: name it,
unify. If you cannot name it, the two are not repetition, and merging them earns
a helper whose parameter means "which caller am I". A second copy can stay; the
third is the signal.

## Comments

A comment says why the code is the way it is: a constraint, an invariant, a
non-obvious consequence, or a rejected alternative stated as a fact. Add one
only where deleting it would let a future reader make a mistake, and keep it to
one line unless a second line prevents one. Omit a comment that restates the
code, repeats a nearby comment, narrates the edit or the request that produced
it, or describes a version that no longer exists. A public interface's doc
comment states the contract instead.

When the reason for the code is a comparison, state the underlying fact instead:
`# xyz deadlocks on reentrant calls`, not `# switched away from xyz`.

The same rule covers docs and READMEs: keep them terse and state the current
fact, not the change that produced it.

Test: if the repository were squashed into one initial commit, would the
comment still be true and still make sense? If not, rewrite it or delete it.
