# Global Agent Rules

## Shell
The interactive shell is fish (`$SHELL` and `getent passwd` can both say bash).
Snippets for the user are fish; commands you run yourself stay bash.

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
non-obvious consequence, a rejected alternative stated as a fact. It does not
restate what the code does; if a reader needs that, rename or extract until
they don't. A doc comment on a public interface is the exception: it states
the contract a caller relies on.

A comment explains the code as it stands, to someone who never saw the previous
version. Do not narrate the edit, or the request that prompted it, or refer to
code that is gone — "now uses X instead of Y", "this used to fail when…",
"switched from A because A deadlocks". That version belongs in the commit message.

When the reason for the code is a comparison, state the underlying fact instead:
`# xyz deadlocks on reentrant calls`, not `# switched away from xyz`.

Test: if the repository were squashed into one initial commit, would the comment
still be true and still make sense? If not, rewrite it or delete it.
