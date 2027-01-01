import { afterEach, beforeEach, expect, jest, mock, test } from "bun:test";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import agent from "./agent";

let home: string;
let dir: string;
let emit: (event: string, details?: object, kind?: string) => void;
let commands: string[];
let sent: string[];
let idle: boolean;
let replies = 0;
const turn = (text: string, details = {}, meanwhile = () => {}) => {
	emit("turn_start");
	meanwhile();
	const content = [{ type: "text", text }];
	const message = { role: "assistant", stopReason: "stop", timestamp: ++replies, content, ...details };
	emit("turn_end", { message });
	return message;
};
const end = (message: object, details = {}) => emit("agent_end", { messages: [message], ...details });
const reply = (text: string, details = {}) => end(turn(text, details), details);
// How omp marks a turn that it goes on after by itself, or once its commands end
const goingOn = { willContinue: true };
const waiting = { willContinue: true, awaitingAsyncWork: true };
// What it said, with how it was marked
const said = () =>
	fs
		.readdirSync(path.join(dir, "outbox"))
		.sort()
		.map(file => [fs.readFileSync(path.join(dir, "outbox", file), "utf8"), path.extname(file)]);

mock.module("node:os", () => ({ homedir: () => home }));

function open() {
	const handlers: Record<string, Function[]> = {};
	// Only the parts of omp's extension API that it uses
	const pi = {
		on: (event: string, handler: Function) => (handlers[event] ??= []).push(handler),
		sendUserMessage: (text: string) => sent.push(text),
		exec: async (_command: string, args: string[]) => {
			commands.push(args.join(" "));
			return { code: 0, stdout: '{"reports": []}' };
		},
	};
	agent(pi as unknown as Parameters<typeof agent>[0]);
	const ctx = {
		cwd: "/",
		isIdle: () => idle,
		hasPendingMessages: () => false,
		getAsyncJobSnapshot: () => null,
		getPendingPlanReview: () => undefined,
		ui: { getEditorText: () => "" },
		models: { current: () => "a model" },
		sessionManager: { getSessionFile: () => "/session.jsonl" },
		setInterval,
		setTimeout,
		clearTimer: clearTimeout,
	};
	emit = (event, details, kind = "main") => handlers[event]?.forEach(handler => handler(details, { ...ctx, agent: { kind } }));
	emit("session_start");
}

// As if the Mac slept for longer than it may be idle, during which timers don't run
async function sleep() {
	const awake = Date.now;
	jest.spyOn(Date, "now").mockImplementation(() => awake() + 5 * 60 * 60_000);
	jest.advanceTimersByTime(60_000);
	// Lets it get past the commands it waits for
	for (let step = 0; step < 20; step++) await Promise.resolve();
}

afterEach(() => {
	jest.restoreAllMocks();
	jest.clearAllTimers();
});

beforeEach(() => {
	jest.useFakeTimers();
	home = fs.mkdtempSync(path.join(os.tmpdir(), "home-"));
	dir = path.join(home, ".local/state/omp-agents/agent");
	fs.mkdirSync(path.join(dir, "inbox"), { recursive: true });
	fs.mkdirSync(path.join(dir, "outbox"));
	process.env.OMP_AGENT_DIR = dir;
	process.env.TERN_PANE = "1";
	commands = [];
	sent = [];
	idle = true;
	open();
});

test("a reply is passed on once its turn ends", () => {
	emit("agent_start");
	reply("done");
	expect(said()).toEqual([["done", ""]]);
});

test("an error without a reply is passed on", () => {
	reply("", { stopReason: "error", errorMessage: "overloaded" });
	expect(said()).toEqual([["overloaded", ""]]);
});

test("a reply that was cut off is passed on if nothing follows", () => {
	reply("half", { stopReason: "length" });
	expect(said()).toEqual([["half", ""]]);
});

test("a reply waits for commands that still run, but not for long", () => {
	reply("waiting", waiting);
	jest.advanceTimersByTime(9 * 60_000);
	expect(said()).toEqual([]);
	jest.advanceTimersByTime(60_000);
	expect(said()).toEqual([["waiting", ""]]);
});

test.failing("a reply that waited comes with the next one", () => {
	reply("stopped", waiting);
	emit("agent_start");
	jest.advanceTimersByTime(20 * 60_000);
	reply("done");
	expect(said()).toEqual([["stopped\n\n---\n\ndone", ""]]);
});

test.failing("a reply that waited is passed on if the next turn is interrupted", () => {
	reply("stopped", waiting);
	emit("agent_start");
	reply("d", { stopReason: "aborted" });
	expect(said()).toEqual([["stopped", ""]]);
});

test.failing("a reply that waited is passed on when omp opens again", () => {
	reply("stopped", waiting);
	jest.clearAllTimers();
	open();
	expect(said()).toEqual([["stopped", ""]]);
});

test.failing("a reply that waited is passed on if the session changes", () => {
	for (const event of ["session_switch", "session_branch"]) {
		reply("stopped", waiting);
		// A subagent's session isn't the agent's
		emit(event, {}, "sub");
		expect(said()).toEqual([]);
		emit(event);
		expect(said()).toEqual([["stopped", ""]]);
		jest.advanceTimersByTime(10 * 60_000);
		expect(said()).toEqual([["stopped", ""]]);
		fs.rmSync(path.join(dir, "outbox"), { recursive: true });
		fs.mkdirSync(path.join(dir, "outbox"));
	}
});

test.failing("a reply that waited still goes to Hermes if I start typing", () => {
	reply("stopped", waiting);
	emit("input", { source: "interactive", text: "hi" });
	emit("agent_start");
	reply("hello");
	expect(said()).toEqual([
		["hi", ".typed"],
		["stopped", ""],
		["hello", ".reply"],
	]);
});

test("a turn that ends without a reply is only mentioned if nothing follows", () => {
	reply("", waiting);
	emit("agent_start");
	reply("done");
	reply("", waiting);
	jest.advanceTimersByTime(10 * 60_000);
	expect(said()).toEqual([
		["done", ""],
		["(It finished without a reply.)", ""],
	]);
});

test.failing("a private reply that waited stays private when omp opens again", () => {
	emit("input", { source: "interactive", text: "hi" });
	reply("hello", waiting);
	jest.advanceTimersByTime(1);
	jest.clearAllTimers();
	fs.rmSync(path.join(dir, "status.json"));
	open();
	expect(said()).toEqual([
		["hi", ".typed"],
		["hello", ".reply"],
	]);
});

test.failing("a reply that waited is passed on before it closes its tab", async () => {
	reply("stopped", waiting);
	await sleep();
	expect(commands).toContain("close 1");
	expect(said()).toEqual([["stopped", ""]]);
	// Such as if its tab didn't close
	jest.advanceTimersByTime(10 * 60_000);
	expect(said()).toEqual([["stopped", ""]]);
});

test("a file called keep keeps its tab open", async () => {
	fs.writeFileSync(path.join(dir, "keep"), "");
	await sleep();
	expect(commands).toEqual([]);
});

test.failing("a reply that waited is passed on once if nothing wakes omp after all", () => {
	for (const [text, passedOn] of [
		["stopped", "stopped"],
		["", "(It finished without a reply.)"],
	]) {
		for (const wait of [0, 10 * 60_000]) {
			const message = turn(text);
			end(message, waiting);
			jest.advanceTimersByTime(wait);
			end(message);
			jest.advanceTimersByTime(20 * 60_000);
			expect(said()).toEqual([[passedOn, ""]]);
			fs.rmSync(path.join(dir, "outbox"), { recursive: true });
			fs.mkdirSync(path.join(dir, "outbox"));
		}
	}
});

test.failing("a reply comes with the next one if omp goes on by itself", () => {
	emit("agent_start");
	reply("report", goingOn);
	expect(said()).toEqual([]);
	expect(JSON.parse(fs.readFileSync(path.join(dir, "status.json"), "utf8")).state).toBe("working");
	emit("agent_start");
	reply("see above");
	expect(said()).toEqual([["report\n\n---\n\nsee above", ""]]);
});

test("a reply is passed on once if omp was going on but didn't", () => {
	const message = turn("report");
	end(message, goingOn);
	end(message);
	expect(said()).toEqual([["report", ""]]);
});

test.failing("a reply is passed on if what omp goes on with is interrupted", () => {
	reply("report", goingOn);
	emit("agent_start");
	reply("h", { stopReason: "aborted" });
	expect(said()).toEqual([["report", ""]]);
});

test.failing("a private reply stays private if omp goes on by itself", () => {
	emit("input", { source: "interactive", text: "hi" });
	reply("hello", goingOn);
	reply("done");
	expect(said()).toEqual([
		["hi", ".typed"],
		["hello\n\n---\n\ndone", ".reply"],
	]);
});

test.failing.each([
	["failed", { stopReason: "error", errorMessage: "overloaded" }],
	["was cut off", { stopReason: "length" }],
	["was interrupted", { stopReason: "aborted" }],
	["isn't finished", { stopDetails: { type: "pause_turn" } }],
	["isn't one, as a command follows", { content: [{ type: "text", text: "half" }, { type: "toolCall" }] }],
])("a reply that %s is left out if omp goes on by itself", (_, details) => {
	reply("report", goingOn);
	reply("half", { ...details, ...goingOn });
	reply("whole");
	expect(said()).toEqual([["report\n\n---\n\nwhole", ""]]);
});

const type = () => emit("input", { source: "interactive", text: "hi" });

test.failing("every reply is passed on if messages arrive while they're written", () => {
	emit("agent_start");
	turn("report");
	turn("half", { content: [{ type: "text", text: "half" }, { type: "toolCall" }] });
	turn("second");
	reply("third");
	expect(said()).toEqual([["report\n\n---\n\nsecond\n\n---\n\nthird", ""]]);
});

test.failing("a reply still goes to Hermes if I start typing while it's written", () => {
	turn("report", {}, type);
	reply("hello");
	expect(said()).toEqual([
		["hi", ".typed"],
		["report", ""],
		["hello", ".reply"],
	]);
});

const message = (text: string) => {
	fs.writeFileSync(path.join(dir, "inbox/1"), text);
	jest.advanceTimersByTime(500);
};

test.failing("a message from Hermes waits until the run I typed in ends", () => {
	idle = false;
	turn("report", {}, () => {
		type();
		message("next");
	});
	reply("hello");
	expect(sent).toEqual([]);
	idle = true;
	jest.advanceTimersByTime(500);
	expect(sent).toEqual(["next"]);
	reply("done");
	expect(said()).toEqual([
		["hi", ".typed"],
		["report", ""],
		["hello", ".reply"],
		["done", ""],
	]);
});

test("a message from Hermes doesn't wait for its own run to end", () => {
	idle = false;
	message("next");
	expect(sent).toEqual(["next"]);
});

test("a subagent's reply isn't passed on as the agent's", () => {
	const content = [{ type: "text", text: "done" }];
	emit("turn_end", { message: { role: "assistant", stopReason: "stop", content } }, "sub");
	reply("report");
	expect(said()).toEqual([["report", ""]]);
});

test("replies from before omp opened again aren't passed on again", () => {
	const old = turn("old");
	end(old);
	jest.advanceTimersByTime(1);
	open();
	emit("agent_end", { messages: [old, turn("new")] });
	expect(said()).toEqual([
		["old", ""],
		["new", ""],
	]);
});
