import { expect, test } from "bun:test";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import guard from "./jj-workspace-guard";

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "guard-"));
fs.mkdirSync(path.join(tmp, "default/.jj/repo"), { recursive: true });
fs.mkdirSync(path.join(tmp, "other/.jj"), { recursive: true });
fs.writeFileSync(path.join(tmp, "other/.jj/repo"), "../../default/.jj/repo");

function load() {
	const handlers: Record<string, Function> = {};
	const commands: Record<string, Function> = {};
	guard({
		setLabel() {},
		on: (event: string, handler: Function) => (handlers[event] = handler),
		registerCommand: (name: string, { handler }: { handler: Function }) => (commands[name] = handler),
	} as any);
	const ctx = { cwd: tmp, ui: { notify() {} } };
	return {
		call: (toolName: string, input: object) => handlers.tool_call({ toolName, input }, ctx),
		allowDefault: () => commands["jj-default-ok"]("", ctx),
	};
}

const inputs = {
	// omp adds `paths` to `hashline` edits, listing the files they name
	edit: (file: string) => ({ paths: ["other/b.ts", file] }),
	write: (file: string) => ({ path: file }),
};

test.each(["edit", "write"] as const)("%s is only refused in the default workspace", tool => {
	const { call } = load();
	expect(call(tool, inputs[tool]("default/a.ts"))?.reason).toContain("is in the default jj workspace");
	expect(call(tool, inputs[tool]("other/a.ts"))).toBeUndefined();
});

test("/jj-default-ok lifts the guard", async () => {
	const { call, allowDefault } = load();
	await allowDefault();
	expect(call("write", { path: "default/a.ts" })).toBeUndefined();
});
