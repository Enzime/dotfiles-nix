// Refuses `edit` and `write` calls that land in a jj repo's default workspace,
// so changes are made in their own jj workspace instead of on top of whatever
// the default workspace is in the middle of.
//
// `/jj-default-ok` lifts the guard for the rest of the session.
import * as fs from "node:fs";
import * as path from "node:path";
import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";

// `local://`, `out://` and other internal URLs are not files in the repo
const URL_SCHEME = /^[a-z][a-z0-9+.-]*:\/\//i;

// The default workspace keeps the repo itself in `.jj/repo`; every other
// workspace has a `.jj/repo` file pointing back at it
function defaultWorkspaceRoot(file: string): string | undefined {
	for (let dir = path.dirname(file); ; dir = path.dirname(dir)) {
		let stat: fs.Stats | undefined;
		try {
			stat = fs.statSync(path.join(dir, ".jj", "repo"));
		} catch {}
		if (stat) return stat.isDirectory() ? dir : undefined;
		if (dir === path.dirname(dir)) return undefined;
	}
}

export default function jjWorkspaceGuard(pi: ExtensionAPI) {
	pi.setLabel("jj workspace guard");

	let allowDefault = false;

	pi.registerCommand("jj-default-ok", {
		description: "Allow edits in the default jj workspace for the rest of this session",
		handler: async (_args, ctx) => {
			allowDefault = true;
			ctx.ui.notify("Edits in the default jj workspace are allowed for this session", "info");
		},
	});

	pi.on("tool_call", (event, ctx) => {
		if (allowDefault || (event.toolName !== "edit" && event.toolName !== "write")) return;
		const input = event.input as { path?: unknown; paths?: unknown };
		for (const p of [input.path, ...(Array.isArray(input.paths) ? input.paths : [])]) {
			if (typeof p !== "string" || p === "" || URL_SCHEME.test(p)) continue;
			const root = defaultWorkspaceRoot(path.resolve(ctx.cwd, p));
			if (!root) continue;
			return {
				block: true,
				reason:
					`${p} is in the default jj workspace of ${root}. Make changes in a separate jj workspace: ` +
					`check \`jj workspace list\` for one already made for this task, otherwise \`jj git fetch\` and ` +
					`\`jj workspace add <path> --name <name> -r 'trunk()'\`, placing it beside the repo's existing workspaces; ` +
					`then edit there by absolute path. Only if the user wants this edit in the default workspace, ` +
					`ask them to run /jj-default-ok.`,
			};
		}
	});
}
