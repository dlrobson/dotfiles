# Global Agent Rules

## Shell
The interactive shell is fish (`$SHELL` and `getent passwd` can both say bash).
Snippets for the user are fish; commands you run yourself stay bash.

## Git workflow
Whenever pushing to a remote branch, surface the URL the remote prints in the `git push`
output (e.g. GitHub's "Create a pull request" hint line), not just on the first push.

## Worktrees
Ask before creating a worktree — `git worktree add`, a subagent's `worktree`
isolation, or a Paseo workspace with `isolation: "worktree"` — then wait for the
answer; the user or Paseo creates it.

## Safety
Never run `sudo`. Ask the user to run the privileged command themselves.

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
