import { expect, test } from "bun:test";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import guard from "./jj-workspace-guard";

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "guard-"));
fs.mkdirSync(path.join(tmp, "default/.jj/repo"), { recursive: true });
fs.mkdirSync(path.join(tmp, "default/src"));
fs.mkdirSync(path.join(tmp, "other/.jj"), { recursive: true });
fs.mkdirSync(path.join(tmp, "other/src"));
fs.writeFileSync(path.join(tmp, "other/.jj/repo"), "../../default/.jj/repo");
fs.symlinkSync(path.join(tmp, "default/src"), path.join(tmp, "link"));

function load() {
	const handlers: Record<string, Function> = {};
	const commands: Record<string, Function> = {};
	// Only the parts of omp's extension API that the guard uses
	const pi = {
		setLabel() {},
		on: (event: string, handler: Function) => (handlers[event] = handler),
		registerCommand: (name: string, { handler }: { handler: Function }) => (commands[name] = handler),
	};
	guard(pi as unknown as Parameters<typeof guard>[0]);
	const ctx = { cwd: tmp, ui: { notify() {} } };
	return {
		call: (toolName: string, input: object) => handlers.tool_call({ toolName, input }, ctx),
		allowDefault: () => commands["jj-default-ok"]("", ctx),
	};
}

const section = (file: string) => [`@@:open ${file}`, "@@:find", "a", "@@:rep", "b"];
const inputs = {
	edit: (...files: string[]) => ({ input: [...files.flatMap(section), ""].join("\n") }),
	write: (file: string) => ({ path: file }),
};

const refused = (reason: string) => ({ block: true, reason: expect.stringContaining(reason) });
const IN_DEFAULT = "is in the default jj workspace";

// Every way of naming `default/src/a.ts`, and the same for `other/src/a.ts`
const spellings = (workspace: string) => [
	`${workspace}/src/a.ts`,
	path.join(tmp, workspace, "src/a.ts"),
	// Bun ignores changes to $HOME, so reach `tmp` from the real home
	`~/${path.relative(os.homedir(), path.join(tmp, workspace, "src/a.ts"))}`,
	`file://${path.join(tmp, workspace, "src/a.ts")}`,
];

test.each(["edit", "write"] as const)("%s is refused in the default workspace", tool => {
	const { call } = load();
	for (const file of [...spellings("default"), "link/a.ts"]) {
		expect(call(tool, inputs[tool](file))).toEqual(refused(IN_DEFAULT));
	}
});

test.each(["edit", "write"] as const)("%s is allowed in another workspace", tool => {
	const { call } = load();
	for (const file of spellings("other")) {
		expect(call(tool, inputs[tool](file))).toBeUndefined();
	}
});

test("an edit is refused if any of its files is in the default workspace", () => {
	const { call } = load();
	expect(call("edit", inputs.edit("other/src/a.ts", "default/src/a.ts"))).toEqual(refused(IN_DEFAULT));
});

test("an edit in another format is refused", () => {
	const { call } = load();
	for (const input of [{ input: "[other/src/a.ts#1A2B]\nDEL 1\n" }, { path: "other/src/a.ts", edits: [] }]) {
		expect(call("edit", input)).toEqual(refused("only reads edits in omp's default format"));
	}
});

test("/jj-default-ok lifts the guard", async () => {
	const { call, allowDefault } = load();
	await allowDefault();
	expect(call("write", { path: "default/src/a.ts" })).toBeUndefined();
});
