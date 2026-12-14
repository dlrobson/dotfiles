/**
 * The "Worktrees" rule in `home/agents/rules.md`, as a gate the model cannot skip.
 *
 * Paseo gives every agent a worktree it manages and reclaims, so a second one
 * is a tree nobody removes. `ctx.ui.confirm` reaches a Paseo-launched agent's
 * user as a permission request, so an agent running headless still asks.
 */

import { type ExtensionAPI, isToolCallEventType } from "@earendil-works/pi-coding-agent";

// `git -C <path> worktree add` and paths in options both have to match, so scan
// up to the next command separator rather than for an adjacent word.
const GIT_WORKTREE_ADD = /\bgit\b[^;&|\n]*\bworktree\b[^;&|\n]*\badd\b/;
const MAX_ECHOED_COMMAND = 200;

const DECLINED =
	"The user declined a worktree. Do not create one another way; ask what they want and let them or Paseo create it.";
const NO_UI =
	"Creating a worktree needs the user's approval and this session has no one to ask. Say what you need one for and let the user or Paseo create it.";

// Type aliases, not interfaces: `isToolCallEventType`'s input parameter needs
// an implicit index signature.
type SubagentInput = { worktree?: boolean; isolation?: string };
type CreateWorkspaceInput = { isolation?: string };

export default function (pi: ExtensionAPI) {
	pi.on("tool_call", async (event, ctx) => {
		let request: string | undefined;

		if (isToolCallEventType("bash", event)) {
			const command = event.input.command;
			if (GIT_WORKTREE_ADD.test(command)) {
				const echoed =
					command.length > MAX_ECHOED_COMMAND ? `${command.slice(0, MAX_ECHOED_COMMAND)}…` : command;
				request = `\`${echoed}\` creates a worktree`;
			}
		} else if (isToolCallEventType<"subagent", SubagentInput>("subagent", event)) {
			if (event.input.worktree === true || event.input.isolation === "worktree") {
				request = "This subagent would run in a new pi-subagents worktree";
			}
		} else if (event.toolName.endsWith("create_workspace")) {
			if ((event.input as CreateWorkspaceInput).isolation === "worktree") {
				request = "Paseo would create a workspace with a new worktree";
			}
		}

		if (request === undefined) return;

		if (!ctx.hasUI) return { block: true, reason: NO_UI };

		const allowed = await ctx.ui.confirm(
			"Create a worktree?",
			`${request}.\n\nPaseo already runs this agent in a worktree it manages. Allow this one?`,
		);
		if (!allowed) return { block: true, reason: DECLINED };
	});
}
