"""Lets Hermes run omp agents, each in its own jj workspace and Tern tab

Every agent has a folder with the messages going to it (`inbox`) and coming back (`outbox`), which
`agent.ts` handles on omp's side. Being files, they're still there after Hermes restarts.
"""

import asyncio
import inspect
import json
import logging
import os
import re
import shutil
import subprocess
import textwrap
import time
from functools import partial
from pathlib import Path

from gateway.session_context import bound_session_key
from hermes_constants import get_hermes_home

from . import threads

HERE = Path(__file__).parent
AGENTS = Path.home() / ".local/state/omp-agents"
TERN = "/Applications/Tern.app/Contents/MacOS/tern"
# How many seconds omp gets to come back, such as after Tern crashes
GRACE = 30
EMAIL = "denatured@enzim.ee"
BOT = {"user.name": "Denatured Enzime", "user.email": EMAIL}
# Has jj refuse to push new commits by anyone else
ONLY_BOT = f'~(author_email(exact:"{EMAIL}") & committer_email(exact:"{EMAIL}"))'

# A process ID from before the Mac last started may belong to something else by now
BOOTED = time.time() - time.clock_gettime(time.CLOCK_MONOTONIC)


def run(*command):
    result = subprocess.run(command, capture_output=True, text=True, timeout=300)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f"{command[0]} failed")
    return result.stdout


def post(agent, box, text):
    # Renamed into place so that nothing reads half a message
    draft = agent / f"{box}.draft"
    draft.write_text(text)
    draft.rename(agent / box / str(time.time_ns()))


def state(agent):
    file = agent / "status.json"
    try:
        if file.stat().st_mtime < BOOTED:
            return "stopped"
        status = json.loads(file.read_text())
        os.kill(status["pid"], 0)
        return status["state"]
    except (FileNotFoundError, ProcessLookupError):
        return "stopped"


def find(name):
    agent = AGENTS / name
    if not (agent / "agent.json").exists():
        raise RuntimeError(f"There's no agent called {name}")
    return agent, json.loads((agent / "agent.json").read_text())


def linked(agent):
    for _ in range(GRACE * 2):
        if state(agent) != "stopped":
            return True
        time.sleep(0.5)
    return False


def still_open(agent, info):
    """Whether its omp is running, even if it lost touch with Hermes"""
    session = agent / "session"
    # omp keeps the file open, whichever tab it's in
    if session.exists() and subprocess.run(["/usr/sbin/lsof", "-t", session.read_text()], capture_output=True).stdout:
        return True
    # It may have been switched to another session since
    tab = subprocess.run(
        [TERN, "process", str(info["block"]), "--window", info["window"], "--json"], capture_output=True, text=True
    )
    return tab.returncode == 0 and (json.loads(tab.stdout)["foreground"] or {}).get("name") == "omp"


def open_tab(agent, info, *arguments):
    clients = json.loads(run(TERN, "inspect", "--json"))["clients"]
    windows = sorted(c["window"] for c in clients if c["kind"] == "window" and c["window"] != "quick")
    info["window"] = windows[0] if windows else ""
    sessions = json.loads(run(TERN, "ls", "--json", "--window", info["window"]))["sessions"]
    kind = "tab" if any(session["name"] == "Agents" for session in sessions) else "session"

    (agent / "status.json").unlink(missing_ok=True)
    tab = run(
        *(TERN, "new", kind, "Agents", "--window", info["window"], "--json", "--cwd", info["workspace"]),
        *("--", "env", f"OMP_AGENT_DIR={agent}", "omp", "-e", str(AGENTS / "agent.ts"), *arguments),
    )
    info["block"] = json.loads(tab)["block"]
    (agent / "agent.json").write_text(json.dumps(info))

    if not linked(agent):
        raise RuntimeError("omp didn't start, its tab in Tern shows why")


def close_tab(info):
    # Without checking, as it may be gone already
    subprocess.run([TERN, "close", str(info["block"]), "--window", info["window"]], capture_output=True)


def start(name, repo, task, model=None, as_enzime=False):
    agent, repo = AGENTS / name, Path(repo).expanduser()
    if not re.fullmatch("[a-z0-9-]+", name):
        raise RuntimeError("Names are lowercase words with dashes")
    if (agent / "agent.json").exists():
        raise RuntimeError(f"There's already an agent called {name}")
    if not (repo / ".jj/repo").is_dir():
        raise RuntimeError(f"{repo} isn't the main checkout of a jj repo")

    workspace = repo / "workspaces" / name
    if not workspace.exists():
        workspace.parent.mkdir(exist_ok=True)
        # Without a remote there's no trunk, so follow the main checkout
        base = "coalesce(trunk() ~ root(), default@-)"
        # Adding a workspace already makes a commit, so its settings alone would be too late
        identity = [] if as_enzime else [f"--config={key}={value}" for key, value in BOT.items()]
        run("jj", "-R", str(repo), *identity, "workspace", "add", str(workspace), "--name", name, "-r", base)
        if not as_enzime:
            for key, value in (BOT | {"git.private-commits": ONLY_BOT}).items():
                run("jj", "-R", str(workspace), "config", "set", "--workspace", key, value)

    # What's there is from an earlier start that failed
    shutil.rmtree(agent, ignore_errors=True)
    (agent / "inbox").mkdir(parents=True)
    (agent / "outbox").mkdir()
    # Hermes tends to mention paths in the main checkout
    post(agent, "inbox", f"{task}\n\nMake your changes in this folder, which is your own jj workspace, never in {repo}.")
    info = {"thread": bound_session_key(), "workspace": str(workspace)}
    open_tab(agent, info, *(["--model", model] if model else []))
    return {"started": name, "workspace": str(workspace)}


def send(name, message):
    agent, info = find(name)
    # Replies go to whoever asked last, which could be me in Hermes's own tab
    if ":matrix:" in info["thread"]:
        info["matrix"] = info["thread"]
    info["thread"] = bound_session_key()
    if state(agent) == "stopped":
        if still_open(agent, info):
            if not linked(agent):
                raise RuntimeError(
                    "Its omp is still open but lost touch with Hermes, and reopening it could interrupt it. "
                    "Once Enzime quits omp in that tab, messaging the agent reopens it"
                )
        elif not (agent / "session").exists():
            raise RuntimeError("It stopped before it had a session to go back to")
        else:
            close_tab(info)
            open_tab(agent, info, "--resume", (agent / "session").read_text())
    (agent / "agent.json").write_text(json.dumps(info))
    post(agent, "inbox", message)
    return {"sent": name}


def list_agents():
    agents = {}
    for file in sorted(AGENTS.glob("*/agent.json")):
        agent, info = find(file.parent.name)
        status = state(agent)
        if status == "stopped" and still_open(agent, info):
            status = "open, but out of touch with Hermes"
        agents[agent.name] = {"state": status, "workspace": info["workspace"]}
    return agents


def close(name):
    agent, info = find(name)
    # Before its tab, so that `watch` doesn't report it as stopped
    shutil.rmtree(agent)
    close_tab(info)
    return {"closed": name, "workspace kept": info["workspace"]}


def own_thread(agent, info):
    """The Matrix session of the agent's own thread, or else the last one it was messaged from"""
    last = info["thread"] if ":matrix:" in info["thread"] else info.get("matrix")
    # Hermes keeps this itself, to have one thread per agent
    index = get_hermes_home() / "omp-threads/index.json"
    if last and index.exists():
        for thread, entry in json.loads(index.read_text()).items():
            if entry.get("agent") == agent.name:
                return f"{last.split(':$')[0]}:{thread}"
    return last


def notes(**turn):
    """Tells Hermes what was said in Tern, as part of the next message in that thread"""
    if turn.get("parent_session_id"):
        return None
    said = []
    for file in AGENTS.glob("*/agent.json"):
        agent, info = find(file.parent.name)
        if own_thread(agent, info) != bound_session_key():
            continue
        for note in sorted((agent / "notes").glob("*")):
            who = f"Typed to {agent.name}" if note.suffix == ".typed" else f"{agent.name}'s reply"
            said.append(f"{who}:\n{textwrap.indent(note.read_text(), '> ', lambda _: True)}")
            note.unlink()
    if said:
        header = "[ASYNC DELEGATION: said in the omp agent's tab in Tern since the last message here, and none of it to you]"
        return {"context": "\n\n".join([header, *said])}


async def watch(ctx, matrix):
    """Passes on what the agents say to the threads they work for"""
    stopped = {}
    # Hermes drops what it can't deliver, so only while Matrix is up. Reconnecting starts another
    while matrix.is_connected:
        await asyncio.sleep(1)
        for file in AGENTS.glob("*/agent.json"):
            agent = file.parent
            try:
                if not (agent / "status.json").exists() or state(agent) != "stopped":
                    stopped.pop(agent, None)
                elif time.monotonic() - stopped.setdefault(agent, time.monotonic()) > GRACE:
                    (agent / "status.json").unlink()
                    post(agent, "outbox", "(omp stopped. Messaging the agent picks up where it was.)")
                for message in sorted((agent / "outbox").iterdir()):
                    if message.suffix:
                        session = own_thread(agent, find(agent.name)[1])
                        if not session:
                            message.unlink()
                            continue
                        room, _, thread = session.split(":", 4)[4].partition(":$")
                        name = "You, in Tern" if message.suffix == ".typed" else agent.name
                        threads.add(room, thread and f"${thread}", name, message.read_text())
                        (agent / "notes").mkdir(exist_ok=True)
                        message.rename(agent / "notes" / message.name)
                        continue
                    session = find(agent.name)[1]["thread"]
                    if place := threads.unanswered(session):
                        room, thread, user = place
                        threads.add(room, thread, agent.name, message.read_text(), user)
                        message.unlink()
                        continue
                    if threads.arriving(session):
                        break
                    # Quoted so that it can't pass for Enzime, with a prefix Hermes knows isn't from a person
                    report = textwrap.indent(message.read_text(), "> ", lambda _: True)
                    text = f"[ASYNC DELEGATION: report from the omp agent {agent.name}, not Enzime]\n\n{report}"
                    if not ctx.inject_message(text, session_key=session):
                        break
                    message.unlink()
            except Exception:
                logging.getLogger(__name__).exception("Couldn't pass on what %s said", agent.name)


def register(ctx):
    # Agents outlive the version of Hermes that started them, so they load it from somewhere that stays
    AGENTS.mkdir(parents=True, exist_ok=True)
    link = AGENTS / f"agent.ts.{os.getpid()}"
    link.symlink_to(HERE / "agent.ts")
    link.rename(AGENTS / "agent.ts")

    def tool(name, handler, description, /, **parameters):
        def call(arguments, **_):
            try:
                return json.dumps(handler(**arguments))
            except Exception as error:
                return json.dumps({"error": str(error)})

        options = inspect.signature(handler).parameters
        schema = {
            "name": name,
            "description": description,
            "parameters": {
                "type": "object",
                "properties": {
                    key: {"type": "boolean" if options[key].default is False else "string", "description": text}
                    for key, text in parameters.items()
                },
                "required": [key for key in parameters if options[key].default is inspect.Parameter.empty],
            },
        }
        ctx.register_tool(name=name, toolset="omp", schema=schema, handler=call)

    tool(
        "omp_start",
        start,
        "Start an omp agent on some work, in a new jj workspace and Tern tab. Its reply arrives later as a message. "
        "Its commits are by Denatured Enzime, unless you set as_enzime.",
        name="A few lowercase words with dashes, which also names the workspace",
        repo="The main checkout of the repo, such as ~/dotfiles",
        task="What to do, how to tell it worked, and what Enzime has said about it. It can't see this chat",
        model="Only if Enzime asks for one, such as openai-codex/gpt-6.2-sol",
        as_enzime="Make its commits Enzime's. Only for changes to upstream projects, which Enzime will post",
    )
    tool(
        "omp_send",
        send,
        "Message an omp agent, which reopens it if it stopped",
        name="The agent's name",
        message="The message",
    )
    tool("omp_list", list_agents, "List the omp agents of every thread, and whether they're working")
    tool("omp_close", close, "Close an agent Enzime is finished with. Its workspace stays", name="The agent's name")

    ctx.register_system_prompt_section("omp-agents", (HERE / "instructions.md").read_text())
    ctx.register_hook("pre_llm_call", notes)
    ctx.register_hook("pre_llm_call", partial(threads.typed, ctx))
    threads.watch_corrections()

    def connected(_, matrix):
        ctx.spawn_task(watch(ctx, matrix))
        ctx.spawn_task(threads.watch(matrix))

    ctx.register_platform_handler("matrix", connected)
