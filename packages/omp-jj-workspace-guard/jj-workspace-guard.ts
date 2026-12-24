// Refuses `edit` and `write` calls that land in a jj repo's default workspace,
// so changes are made in their own jj workspace instead of on top of whatever
// the default workspace is in the middle of.
//
// Only omp's default edit format is read; edits in any other format are refused.
// `/jj-default-ok` lifts the guard for the rest of the session.
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";

// omp's own reader for the files an edit names. Loaded here rather than
// imported, so that if omp moves it the guard refuses every edit instead of not
// loading at all.
const helpers = await import("@oh-my-pi/pi-utils/edit-input-paths")
	.then(({ patchInputDialect, patchInputPaths }) => {
		if (typeof patchInputDialect !== "function" || typeof patchInputPaths !== "function") {
			throw new Error("an export is missing");
		}
		return { patchInputDialect, patchInputPaths };
	})
	.catch((error: unknown) => (error instanceof Error ? error : new Error(String(error))));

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

// Follows symlinks in the part of the path that exists
function realPath(file: string): string {
	const tail: string[] = [];
	for (let dir = file; ; dir = path.dirname(dir)) {
		try {
			return path.join(fs.realpathSync(dir), ...tail.reverse());
		} catch {}
		if (dir === path.dirname(dir)) return file;
		tail.push(path.basename(dir));
	}
}

// The spellings omp expands: `:/…`, `@/…`, `@~/…`, `file://…` and `~/…`
function expand(file: string): string {
	let p = file;
	if (/^:([/\\~]|\.\.?\/)/.test(p)) p = p.slice(1);
	if (/^@([/\\]|~$|~\/)/.test(p)) p = p.slice(1);
	p = p.replace(/[\u00a0\u2000-\u200a\u202f\u205f\u3000]/g, " ");
	if (/^file:\/\//i.test(p)) {
		try {
			p = decodeURIComponent(p.slice(7));
		} catch {}
	}
	return p.startsWith("~") ? path.join(os.homedir(), p.slice(1)) : p;
}

// The files a call changes, or nothing if it isn't in a format the guard reads
function targets(
	toolName: string,
	input: Record<string, unknown>,
	read: Exclude<typeof helpers, Error>,
): string[] | undefined {
	const named = typeof input.path === "string" && input.path !== "" ? input.path : undefined;
	// `write` also takes the `[path#TAG]` form
	if (toolName === "write") return named ? [/^\[(.*)#[^#\]]*\]$/.exec(named)?.[1] ?? named] : undefined;
	if (input.edits !== undefined) return undefined;
	const body = input.input ?? input._input;
	if (typeof body !== "string") return named ? [named] : undefined;
	const text = body.replace(/^\uFEFF/, "");
	// Text before the first `@@:open` still reaches omp's parser, so look past it
	const dialect = read.patchInputDialect(text) ?? (/(^|\n)@@:open /.test(text) ? "sloppy" : undefined);
	const files = dialect && [...read.patchInputPaths(text, dialect)];
	return files?.length ? files : undefined;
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

	if (helpers instanceof Error) {
		pi.on("session_start", (_event, ctx) => {
			ctx.ui.notify(`jj workspace guard can't load omp's edit reader, so it refuses every edit: ${helpers.message}`, "error");
		});
	}

	pi.on("tool_call", (event, ctx) => {
		if (allowDefault || (event.toolName !== "edit" && event.toolName !== "write")) return;
		if (helpers instanceof Error) {
			return {
				block: true,
				reason:
					`The jj workspace guard can't load omp's edit reader (${helpers.message}), so it refuses every ` +
					"edit. Tell the user; they can run /jj-default-ok to allow edits anyway.",
			};
		}
		const files = targets(event.toolName, event.input as Record<string, unknown>, helpers);
		if (!files) {
			return {
				block: true,
				reason:
					"The jj workspace guard only reads edits in omp's default format. Resend it as `@@:open <path>` " +
					"sections, with nothing before the first one.",
			};
		}
		for (const file of files) {
			if (URL_SCHEME.test(file) && !/^file:/i.test(file)) continue;
			const absolute = path.resolve(ctx.cwd, expand(file));
			const root = defaultWorkspaceRoot(absolute) ?? defaultWorkspaceRoot(realPath(absolute));
			if (!root) continue;
			return {
				block: true,
				reason:
					`${file} is in the default jj workspace of ${root}. Make changes in a separate jj workspace: ` +
					`check \`jj workspace list\` for one already made for this task, otherwise \`jj git fetch\` and ` +
					`\`jj workspace add <path> --name <name> -r 'trunk()'\`, placing it beside the repo's existing workspaces; ` +
					`then edit there by absolute path. Only if the user wants this edit in the default workspace, ` +
					`ask them to run /jj-default-ok.`,
			};
		}
	});
}
