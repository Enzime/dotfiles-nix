// Loaded into the omp agents that Hermes starts, to swap messages with `__init__.py`
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

// Tern leaves the environment out when it brings a tab back, but it does bring back the same session
function findAgent(session?: string) {
	const agents = path.join(os.homedir(), ".local/state/omp-agents");
	return fs.globSync("*/session", { cwd: agents })
		.map(file => path.join(agents, file))
		.filter(file => fs.readFileSync(file, "utf8") === session)
		.map(file => path.dirname(file))[0];
}

export default function (pi: ExtensionAPI) {
	// While I'm the one talking to it, in its tab, Hermes only needs to know what was said
	let takenOver = false;
	let report: NodeJS.Timeout | undefined;
	let lastSaid = 0;

	// Its subagents load this too, and so could an omp that isn't one of Hermes's agents
	const isAgent = (ctx: ExtensionContext) => ctx.agent.kind === "main" && !!process.env.OMP_AGENT_DIR;

	// Renamed into place so that nothing reads half a file
	const put = (file: string, text: string) => {
		const dir = process.env.OMP_AGENT_DIR!;
		fs.writeFileSync(path.join(dir, "omp.draft"), text);
		fs.renameSync(path.join(dir, "omp.draft"), path.join(dir, file));
	};
	const status = (state: string) => put("status.json", JSON.stringify({ pid: process.pid, state, takenOver }));
	// `.typed` and `.reply` go straight to its Matrix thread, anything else to Hermes
	const say = (text: string, kind = "") => {
		lastSaid = Math.max(Date.now(), lastSaid + 1);
		put(`outbox/${lastSaid}${kind}`, text);
	};
	const saveSession = (_event: unknown, ctx: ExtensionContext) => {
		const session = ctx.sessionManager.getSessionFile();
		if (isAgent(ctx) && session) put("session", session);
	};
	pi.on("session_switch", saveSession);
	pi.on("session_branch", saveSession);

	pi.on("session_start", (event, ctx) => {
		if (ctx.agent.kind !== "main") return;
		const dir = process.env.OMP_AGENT_DIR || findAgent(ctx.sessionManager.getSessionFile());
		if (!dir) return;
		process.env.OMP_AGENT_DIR = dir;
		saveSession(event, ctx);
		// Still there if Tern brought it back
		const old = path.join(dir, "status.json");
		if (fs.existsSync(old)) takenOver = JSON.parse(fs.readFileSync(old, "utf8")).takenOver ?? false;
		status("idle");
		if (!ctx.models.current()) say("(omp doesn't know that model, so it can't do anything.)");

		ctx.setInterval(() => {
			for (const name of fs.readdirSync(path.join(dir, "inbox")).sort()) {
				const file = path.join(dir, "inbox", name);
				const text = fs.readFileSync(file, "utf8");
				fs.unlinkSync(file);
				takenOver = false;
				pi.sendUserMessage(text);
			}
		}, 500);
	});

	pi.on("input", (event, ctx) => {
		// Commands, such as ones changing a setting, aren't me talking to it
		if (event.source !== "interactive" || /^(\/[\w:.-]+(\s|$)|[!$])/.test(event.text) || !isAgent(ctx)) return;
		takenOver = true;
		say([event.text, event.images?.length && "(with an image)"].filter(Boolean).join(" "), ".typed");
	});

	pi.on("agent_start", (_event, ctx) => {
		if (!isAgent(ctx)) return;
		if (report) ctx.clearTimer(report);
		status("working");
	});

	pi.on("agent_end", (event, ctx) => {
		if (!isAgent(ctx) || (event.willContinue && !event.awaitingAsyncWork)) return;
		status("idle");

		const reply = event.messages.findLast(message => message.role === "assistant");
		if (reply?.role !== "assistant" || reply.stopReason === "aborted") return;
		const text = reply.content.flatMap(part => (part.type === "text" ? [part.text] : [])).join("\n");
		const kind = takenOver ? ".reply" : "";
		const send = () => say(text || reply.errorMessage || "(It finished without a reply.)", kind);

		// Background work normally wakes it again, so this only matters if that takes long
		if (event.awaitingAsyncWork) report = ctx.setTimeout(send, 10 * 60_000);
		else send();
	});

	pi.on("tool_call", event => {
		if (event.toolName !== "ask" || takenOver || !process.env.OMP_AGENT_DIR) return;
		return { block: true, reason: "Nobody would see this. Ask in your reply and end your turn, the answer will be your next message." };
	});
}
