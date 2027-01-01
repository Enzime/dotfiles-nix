// Loaded into the omp agents that Hermes starts, to swap messages with `__init__.py`
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import type { AssistantMessage } from "@oh-my-pi/pi-ai";
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

// How long it has to be idle before it closes its tab, to free the memory. `__init__.py` opens it again for a message
const IDLE = 4 * 60 * 60_000;
const TERN = "/Applications/Tern.app/Contents/MacOS/tern";

// Shared with its subagents, as I can talk to one while the main session is idle
let idleSince = Date.now();
const sessions = new Map<ExtensionAPI, ExtensionContext>();

// Tern leaves the environment out when it brings a tab back, but it does bring back the same session
function findAgent(session?: string) {
	const agents = path.join(os.homedir(), ".local/state/omp-agents");
	const found = fs.globSync("*/session", { cwd: agents })
		.map(file => path.join(agents, file))
		.filter(file => fs.readFileSync(file, "utf8") === session)
		.map(file => path.dirname(file));
	// Two can have the same one, after a `/resume` in one of their tabs
	return found.find(dir => dir === process.env.OMP_AGENT_DIR) ?? found[0];
}

const textOf = (reply: AssistantMessage) => reply.content.flatMap(part => (part.type === "text" ? [part.text] : [])).join("\n");
// Not if omp has it given again or continued, or if it's only said before a command
const isFinished = (reply: AssistantMessage) =>
	!!textOf(reply) &&
	reply.stopReason === "stop" &&
	reply.stopDetails?.type !== "pause_turn" &&
	!reply.content.some(part => part.type === "toolCall");

export default function (pi: ExtensionAPI) {
	// While I'm the one talking to it, in its tab, Hermes only needs to know what was said
	let takenOver = false;
	// Whether the reply being written is for me, as I can start typing meanwhile
	let isPrivate = false;
	let report: NodeJS.Timeout | undefined;
	let lastSaid = 0;
	// When the last reply it gave began, and whether anything has been said about that one
	let lastReply = 0;
	let passedOn = true;
	let closing = false;

	// Its subagents load this too, and so could an omp that isn't one of Hermes's agents
	const isAgent = (ctx: ExtensionContext) => ctx.agent.kind === "main" && !!process.env.OMP_AGENT_DIR;

	const inDir = (file: string) => path.join(process.env.OMP_AGENT_DIR!, file);
	// Renamed into place so that nothing reads half a file
	const put = (file: string, text: string) => {
		fs.writeFileSync(inDir("omp.draft"), text);
		fs.renameSync(inDir("omp.draft"), inDir(file));
	};
	const status = (state: string) => {
		idleSince = Date.now();
		put("status.json", JSON.stringify({ pid: process.pid, state, takenOver }));
	};
	// `.typed` and `.reply` go straight to its Matrix thread, anything else to Hermes
	const nextFile = (kind: string) => {
		lastSaid = Math.max(Date.now(), lastSaid + 1);
		return `outbox/${lastSaid}${kind}`;
	};
	const say = (text: string, kind = "") => put(nextFile(kind), text);

	// A reply that the next one may add to. It's in a file so that Hermes can send it if omp stops
	const hold = (text: string) => {
		const file = isPrivate ? "held.reply" : "held";
		const earlier = fs.existsSync(inDir(file)) ? `${fs.readFileSync(inDir(file), "utf8")}\n\n---\n\n` : "";
		put(file, earlier + text);
	};
	const sendHeld = () => {
		for (const file of ["held", "held.reply"].filter(file => fs.existsSync(inDir(file)))) {
			fs.renameSync(inDir(file), inDir(nextFile(path.extname(file))));
			passedOn = true;
		}
	};
	const saveSession = (_event: unknown, ctx: ExtensionContext) => {
		const session = ctx.sessionManager.getSessionFile();
		if (isAgent(ctx) && session) put("session", session);
		// omp doesn't say that a run ended if its session is changed meanwhile
		if (isAgent(ctx)) sendHeld();
	};
	const inUse = (dir: string, ctx: ExtensionContext) =>
		// A subagent's background job isn't in the main session's list
		[...sessions.values()].some(
			session => !session.isIdle() || session.hasPendingMessages() || session.getAsyncJobSnapshot()?.running.length,
		) ||
		ctx.getPendingPlanReview() ||
		// Has a marker for an attached image, and a space after removing one
		ctx.ui.getEditorText().trim() ||
		// Made by hand, to keep this agent open or all of them
		["keep", "../keep"].some(file => fs.existsSync(path.join(dir, file)));

	// Whether it or a subagent runs a service in its workspace that would end when omp does
	const holdsService = async (dir: string, ctx: ExtensionContext) => {
		// From the agent's own folder, so that it asks about the same services as this omp uses
		const { code, stdout } = await pi.exec("omp", ["ps", "--json", "--dir", ctx.cwd], { cwd: dir, timeout: 30_000 });
		if (code) return true;
		for (const { scope, units } of JSON.parse(stdout).reports) {
			// omp's own, some of which always have a lease
			if (scope.kind === "global") continue;
			for (const { state, leases, policy } of units) {
				// Ones that have ended keep theirs
				if (policy.hold === "leases" && leases > 0 && state !== "exited" && state !== "failed") return true;
			}
		}
		return false;
	};

	const closeIfIdle = async (dir: string, ctx: ExtensionContext) => {
		if (inUse(dir, ctx)) idleSince = Date.now();
		if (Date.now() - idleSince < IDLE) return;
		if (await holdsService(dir, ctx)) idleSince = Date.now();
		// Something may have happened meanwhile
		else if (!closing && !inUse(dir, ctx) && Date.now() - idleSince >= IDLE) {
			// Its timer may still have time left if the Mac slept
			sendHeld();
			fs.rmSync(path.join(dir, "status.json"), { force: true });
			// From here on, messages stay in the inbox for the omp that's opened next
			closing = true;
			const { code } = await pi
				.exec(TERN, ["close", process.env.TERN_PANE!], { timeout: 30_000 })
				.catch(() => ({ code: 1 }));
			if (!code) return;
			closing = false;
			status(ctx.isIdle() ? "idle" : "working");
		}
	};
	pi.on("session_switch", saveSession);
	pi.on("session_branch", saveSession);

	pi.on("session_start", (event, ctx) => {
		sessions.set(pi, ctx);
		if (ctx.agent.kind !== "main") return;
		// By its session first. A new agent's isn't known yet
		const dir = findAgent(ctx.sessionManager.getSessionFile()) || process.env.OMP_AGENT_DIR;
		if (!dir) return;
		process.env.OMP_AGENT_DIR = dir;
		saveSession(event, ctx);
		// Still there if Tern brought it back
		const old = path.join(dir, "status.json");
		if (fs.existsSync(old)) takenOver = JSON.parse(fs.readFileSync(old, "utf8")).takenOver ?? false;
		status("idle");
		if (!ctx.models.current()) say("(omp doesn't know that model, so it can't do anything.)");

		if (process.env.TERN_PANE) ctx.setInterval(() => closeIfIdle(dir, ctx), 60_000);
		ctx.setInterval(() => {
			// Or the answer to what I typed could go to Hermes
			if (closing || (takenOver && !ctx.isIdle())) return;
			for (const name of fs.readdirSync(path.join(dir, "inbox")).sort()) {
				const file = path.join(dir, "inbox", name);
				if (name.startsWith(".") || !fs.lstatSync(file).isFile()) continue;
				const text = fs.readFileSync(file, "utf8");
				fs.unlinkSync(file);
				takenOver = false;
				// omp still counts as idle until the turn starts
				idleSince = Date.now();
				pi.sendUserMessage(text);
			}
		}, 500);
	});

	pi.on("input", (event, ctx) => {
		idleSince = Date.now();
		// Commands, such as ones changing a setting, aren't me talking to it
		if (event.source !== "interactive" || /^(\/[\w:.-]+(\s|$)|[!$])/.test(event.text) || !isAgent(ctx)) return;
		takenOver = true;
		say([event.text, event.images?.length && "(with an image)"].filter(Boolean).join(" "), ".typed");
	});

	pi.on("session_shutdown", () => {
		sessions.delete(pi);
	});

	pi.on("agent_start", (_event, ctx) => {
		idleSince = Date.now();
		if (!isAgent(ctx)) return;
		if (report) ctx.clearTimer(report);
		status("working");
	});

	pi.on("turn_start", () => {
		isPrivate = takenOver;
	});

	// Every time, as omp can go on by itself, such as with a reminder of its todos or a message that came meanwhile
	pi.on("turn_end", ({ message }, ctx) => {
		if (isAgent(ctx) && message.role === "assistant" && isFinished(message)) hold(textOf(message));
	});

	pi.on("agent_end", (event, ctx) => {
		idleSince = Date.now();
		if (!isAgent(ctx) || (event.willContinue && !event.awaitingAsyncWork)) return;
		status("idle");

		const reply = event.messages.findLast(message => message.role === "assistant");
		if (reply?.role !== "assistant" || reply.stopReason === "aborted") {
			sendHeld();
			return;
		}
		// The same one ends twice if nothing makes it go on after all
		if (reply.timestamp !== lastReply) {
			lastReply = reply.timestamp;
			passedOn = false;
			const rest = !isFinished(reply) && (textOf(reply) || reply.errorMessage);
			if (rest) hold(rest);
		}
		const finish = () => {
			sendHeld();
			if (!passedOn) say("(It finished without a reply.)", isPrivate ? ".reply" : "");
			passedOn = true;
		};

		// Background work normally wakes it again, so this only matters if that takes long
		if (event.awaitingAsyncWork) report = ctx.setTimeout(finish, 10 * 60_000);
		else finish();
	});

	pi.on("tool_call", event => {
		if (event.toolName !== "ask" || takenOver || !process.env.OMP_AGENT_DIR) return;
		return { block: true, reason: "Nobody would see this. Ask in your reply and end your turn, the answer will be your next message." };
	});
}
