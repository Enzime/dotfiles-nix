"""Lets Hermes run omp agents, each in its own jj workspace and Tern tab

Every agent has a folder with the messages going to it (`inbox`) and coming back (`outbox`), which
`agent.ts` handles on omp's side. Being files, they're still there after Hermes restarts.
"""

import asyncio
import fcntl
import inspect
import json
import logging
import os
import re
import shutil
import signal
import subprocess
import textwrap
import time
import uuid
from contextlib import suppress
from functools import partial
from pathlib import Path
from urllib.parse import quote

from gateway.session_context import bound_session_key
from gateway.session_detached import detached_session_id, lane_source
from hermes_cli.plugin_session import _turn_authority

from . import threads

HERE = Path(__file__).parent
AGENTS = Path.home() / ".local/state/omp-agents"
TERN = "/Applications/Tern.app/Contents/MacOS/tern"
# How many seconds omp gets to come back, such as after Tern crashes
GRACE = 30
# How many seconds fetching gets. nixpkgs has taken up to 23
FETCH_LIMIT = 60
# Has git fail instead of asking for a password: in the terminal, 1Password (IdentityAgent) or Keychain
# (credential.helper)
NO_PROMPTS = {
    "GIT_TERMINAL_PROMPT": "0",
    "GIT_ASKPASS": "",
    "GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o IdentityAgent=none",
    "GIT_CONFIG_COUNT": "1",
    "GIT_CONFIG_KEY_0": "credential.helper",
    "GIT_CONFIG_VALUE_0": "",
}
EMAIL = "denatured@enzim.ee"
BOT = {"user.name": "Denatured Enzime", "user.email": EMAIL}
# Has jj refuse to push new commits by anyone else. Those in trunk are only new to a fork that's behind
ONLY_BOT = f'~::trunk() & ~(author_email(exact:"{EMAIL}") & committer_email(exact:"{EMAIL}"))'

# A process ID from before the Mac last started may belong to something else by now
BOOTED = time.time() - time.clock_gettime(time.CLOCK_MONOTONIC)

# How many times to try opening a closed agent for the same message
TRIES = 3
# For each message, how often its agent was opened for it, when to try again, and what went wrong
tried = {}


def run(*command):
    result = subprocess.run(command, capture_output=True, text=True, timeout=300)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or f"{command[0]} failed")
    return result.stdout


def lock(file):
    """Between processes too, as an old Hermes can still be running when a new one starts"""
    handle = file.open("w")
    fcntl.flock(handle, fcntl.LOCK_EX)
    return handle


def write(agent, file, text):
    # Renamed into place so that nothing reads half of it
    draft = agent / f"{uuid.uuid4()}.draft"
    draft.write_text(text)
    draft.rename(agent / file)


def post(agent, box, text, kind=""):
    write(agent, f"{box}/{time.time_ns()}-{uuid.uuid4()}{kind}", text)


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


def record(agent, new=None, **changes):
    """Changes only these in `agent.json`, since an agent can be moved while its tab opens"""
    file = agent / "agent.json"
    info = json.loads(file.read_text()) if file.exists() else new
    write(agent, file, json.dumps(info | changes))


def calling_session():
    """The session this is called from, or its thread's current one if only the apps still show this one"""
    key = bound_session_key()
    # Scheduled jobs have none, and `/bg` in the apps has one that nothing can be sent to
    if not key.startswith("agent:"):
        raise RuntimeError("This isn't running in a thread or session that an omp agent could belong to")
    if session := detached_session_id(key):
        authority = _turn_authority()
        return authority.runner._session_key_for_source(lane_source(authority.sessions[session].source))
    return key


def describe(key):
    """The thread or session, in a way Enzime can find it"""
    authority = _turn_authority()
    session = authority.runner.session_store.lookup_by_session_key(key)
    title = session and authority.persistence.sessions.get_title(session.session_id)
    # On one line, with any quotes in it escaped
    title = f"titled {json.dumps(title, ensure_ascii=False)}" if title else "without a title"
    if place := threads.locate(key):
        path = "/".join(quote(part, safe="") for part in place if part)
        return f"the thread {title}, https://matrix.to/#/{path}"
    return f"the session {title} in Hermes's own apps"


def linked(agent):
    for _ in range(GRACE * 2):
        if state(agent) != "stopped":
            return True
        time.sleep(0.5)
    return False


def owns_tab(agent, info):
    """Whether it's still the agent's tab, as Tern can give its number to another one after a restart"""
    session = (agent / "session").read_text() if (agent / "session").exists() else None
    # Fails if its window is gone
    tern = subprocess.run([TERN, "inspect", "--window", info["window"], "--json"], capture_output=True, text=True)
    for pane in json.loads(tern.stdout)["panes"] if tern.returncode == 0 else []:
        if pane["pane"] == info["block"]:
            args = " ".join(pane["args"] or [])
            if f"OMP_AGENT_DIR={agent} " in args:
                return True
            # A tab Tern brought back only has the session, and at first only in its arguments
            return bool(session) and (session in args or pane["omp_session_file"] == session)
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
    omp = tab.returncode == 0 and (json.loads(tab.stdout)["foreground"] or {}).get("name") == "omp"
    return omp and owns_tab(agent, info)


def open_tab(agent, info, *arguments):
    (agent / "status.json").unlink(missing_ok=True)
    clients = json.loads(run(TERN, "inspect", "--json"))["clients"]
    windows = sorted(c["window"] for c in clients if c["kind"] == "window" and c["window"] != "quick")
    info["window"] = windows[0] if windows else ""
    # Or several at once would each make the session
    with lock(AGENTS / "lock"):
        sessions = json.loads(run(TERN, "ls", "--json", "--window", info["window"]))["sessions"]
        kind = "tab" if any(session["name"] == "Agents" for session in sessions) else "session"
        tab = run(
            *(TERN, "new", kind, "Agents", "--window", info["window"], "--json", "--cwd", info["workspace"]),
            *("--", "env", f"OMP_AGENT_DIR={agent}", "omp", "-e", str(AGENTS / "agent.ts"), *arguments),
        )
    record(agent, info, window=info["window"], block=json.loads(tab)["block"])

    if not linked(agent):
        raise RuntimeError("omp didn't start, its tab in Tern shows why")


def close_tab(info):
    # Without checking, as it may be gone already
    subprocess.run([TERN, "close", str(info["block"]), "--window", info["window"]], capture_output=True)


class FetchError(Exception):
    """Goes to a model, so its message never quotes jj, git or the server"""


def reach_remote(command, deadline, problem):
    """Raises the problem if it fails, without letting it hang or ask for a password"""
    # In a group of its own, as stopping only jj would leave git running
    process = subprocess.Popen(
        command,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
        env=os.environ | NO_PROMPTS,
        start_new_session=True,
    )
    try:
        error = process.communicate(timeout=deadline - time.monotonic())[1]
    except subprocess.TimeoutExpired:
        # macOS doesn't permit signalling them once they've all exited
        with suppress(PermissionError):
            os.killpg(process.pid, signal.SIGTERM)
            # Lets git remove its lock files, which would make later fetches fail
            time.sleep(1)
            os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        error = "Timed out"
    if process.returncode:
        logging.getLogger(__name__).warning("%s: %s", " ".join(command), error.strip())
        raise FetchError(problem)


def fetch_trunk(repo):
    """Fetches only the branch `trunk()` stands for

    Bots force-push other branches, and fetching those can rebase commits that agents are working on.
    """
    jj = ["jj", "-R", str(repo), "--ignore-working-copy"]
    bookmarks = run(*jj, "log", "--no-graph", "-r", "trunk() ~ root()", "-T", "json(remote_bookmarks)")
    if not bookmarks or not run(*jj, "git", "remote", "list"):
        return

    # Other remotes can have a bookmark on the same commit, so only those the alias names. It either has
    # `main@origin` in it, or is jj's default, which looks for a few names on `origin` and `upstream`
    alias = run(*jj, "config", "get", 'revset-aliases."trunk()"')
    # Each match is a whole string or symbol, so that `main@origin` isn't found inside `old-main@origin`
    part = r"""("[^"]*"|'[^']*'|[\w.+*/-]+)"""
    symbols = [(name.strip("\"'"), at.strip("\"'")) for name, at in re.findall(f"{part}(?:@{part})?", alias)]
    branches = []
    for bookmark in json.loads(bookmarks):
        name, remote = bookmark["name"], bookmark["remote"]
        if (name, remote) in symbols or f'(exact:"{name}", exact:"{remote}")' in alias:
            branches.append((name, remote))
    if not branches:
        raise FetchError("it's unclear which branch its trunk() is")

    git = ["git", "--git-dir", run(*jj, "git", "root").strip()]
    # If the branch is force-pushed, commits based on it stay where they are
    fetch = [*jj, "--config=git.abandon-unreachable-commits=false", "git", "fetch"]
    deadline = time.monotonic() + FETCH_LIMIT
    for name, remote in branches:
        problem = f"fetching {name} from {remote} failed"
        # jj forgets a branch that's gone from the remote, and most of its commands fail without a trunk
        reach_remote([*git, "ls-remote", "--exit-code", remote, f"refs/heads/{name}"], deadline, problem)
        reach_remote([*fetch, "--branch", f'exact:"{name}"', "--remote", f'exact:"{remote}"'], deadline, problem)


def start(name, repo, task, model=None, as_enzime=False):
    agent, repo = AGENTS / name, Path(repo).expanduser()
    thread = calling_session()
    if not re.fullmatch("[a-z0-9-]+", name):
        raise RuntimeError("Names are lowercase words with dashes")
    if (agent / "agent.json").exists():
        raise RuntimeError(f"There's already an agent called {name}")
    if not (repo / ".jj/repo").is_dir():
        raise RuntimeError(f"{repo} isn't the main checkout of a jj repo")

    workspace = repo / "workspaces" / name
    result = {"started": name, "workspace": str(workspace)}
    if not workspace.exists():
        try:
            fetch_trunk(repo)
        except Exception as error:
            logging.getLogger(__name__).warning("Couldn't fetch in %s", repo, exc_info=True)
            problem = error if isinstance(error, FetchError) else "fetching failed"
            result["warning"] = f"Tell Enzime that its workspace may be based on an old commit, as {problem}"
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
    info = {"thread": thread, "workspace": str(workspace)}
    open_tab(agent, info, *(["--model", model] if model else []))
    return result


def reopen(agent, info):
    for _ in range(GRACE * 2):
        if state(agent) != "stopped":
            return
        if not still_open(agent, info):
            break
        # It may just be closing
        time.sleep(0.5)
    else:
        raise RuntimeError(
            "Its omp is still open but lost touch with Hermes, and reopening it could interrupt it, "
            "so Enzime has to quit omp in that tab first"
        )
    # Such as one that shows why omp didn't start
    if owns_tab(agent, info):
        close_tab(info)
    open_tab(agent, info, "--resume", (agent / "session").read_text())


def send(name, message, from_another_thread=False):
    with lock(find(name)[0] / "lock"):
        agent, info = find(name)
        home, chat = info["thread"], calling_session()
        if chat != home and threads.locate(chat) and not from_another_thread:
            raise RuntimeError(
                f"Nothing was sent, as {name} belongs to {describe(home)}. Point Enzime there, or use omp_start for a "
                "new topic. from_another_thread and omp_move are only for when Enzime asks"
            )
        # Before sending, or an error here would look like nothing was sent
        result = {"sent": name} if chat == home else {"sent": name, "it answers in": describe(home)}
        stopped = state(agent) == "stopped"
        if stopped and not (agent / "session").exists():
            raise RuntimeError("It stopped before it had a session to go back to")
        if chat != home:
            # So that its answer makes sense there
            post(agent, "outbox", message, ".sent")
        post(agent, "inbox", message)
        if stopped:
            try:
                reopen(agent, info)
            except Exception as error:
                raise RuntimeError(f"{error}. The message is kept and tried again, so don't repeat it") from error
    return result


def move(name):
    agent, info = find(name)
    result = {"moved": name, "it answered in": describe(info["thread"])}
    record(agent, thread=calling_session())
    return result


def closed(agent):
    """Its status is removed right before it closes itself, or by `watch` some time after a crash"""
    return (agent / "session").exists() and not (agent / "status.json").exists()


def newest(agent):
    """The last message waiting for it, leaving out other files such as .DS_Store"""
    files = (agent / "inbox").glob("[!.]*")
    return max((file for file in files if file.is_file() and not file.is_symlink()), default=None)


def list_agents():
    agents = {}
    for file in sorted(AGENTS.glob("*/agent.json")):
        agent, info = find(file.parent.name)
        status = state(agent)
        if status == "stopped" and still_open(agent, info):
            status = "open, but out of touch with Hermes"
        elif closed(agent):
            status = "closed"
            session = Path((agent / "session").read_text())
            if session.exists():
                # The last thing omp does is note in there that it's exiting
                status += time.strftime(" since %Y-%m-%d %H:%M", time.localtime(session.stat().st_mtime))
        agents[agent.name] = {"state": status, "workspace": info["workspace"]}
    return agents


def close(name):
    # Or it could be opened again meanwhile
    with lock(find(name)[0] / "lock"):
        agent, info = find(name)
        own = owns_tab(agent, info)
        if not own and still_open(agent, info):
            raise RuntimeError(
                "Nothing was closed, as its omp is still running but its tab couldn't be found. It may just be "
                "exiting, so try again in a few seconds. If that doesn't help, Enzime has to quit omp there first"
            )
        # Before its tab, so that `watch` doesn't report it as stopped
        shutil.rmtree(agent)
        if own:
            close_tab(info)
    return {"closed": name, "workspace kept": info["workspace"]}


def notes(**turn):
    """Tells Hermes what was said to and by its agents elsewhere, as part of the next message in their thread"""
    if turn.get("parent_session_id"):
        return None
    said = []
    for file in AGENTS.glob("*/agent.json"):
        agent, info = find(file.parent.name)
        if info["thread"] != bound_session_key():
            continue
        for note in sorted((agent / "notes").glob("*")):
            whose = {".typed": f"Typed to {agent.name}", ".sent": f"Sent to {agent.name} by you in another chat"}
            who = whose.get(note.suffix, f"{agent.name}'s reply")
            said.append(f"{who}:\n{textwrap.indent(note.read_text(), '> ', lambda _: True)}")
            note.unlink()
    if said:
        header = "[ASYNC DELEGATION: said to and by the omp agent elsewhere since the last message here, and none of it to you]"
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
                    for held in agent.glob("held*"):
                        held.rename(agent / "outbox" / f"{time.time_ns()}{held.suffix}")
                    waiting = newest(agent)
                    # `open_closed` opens it for that now, or says that it gave up
                    handled = waiting and (agent / "session").exists() and tried.get(waiting, [0])[0] <= TRIES
                    (agent / "status.json").unlink()
                    if not handled:
                        post(agent, "outbox", "(omp stopped. Messaging the agent picks up where it was.)")
                for message in sorted((agent / "outbox").iterdir()):
                    session = find(agent.name)[1]["thread"]
                    if message.suffix:
                        if place := threads.locate(session):
                            sent = f"Hermes, to {agent.name}, from another chat"
                            name = {".typed": "You, in Tern", ".sent": sent}.get(message.suffix, agent.name)
                            threads.add(*place, name, message.read_text())
                        (agent / "notes").mkdir(exist_ok=True)
                        message.rename(agent / "notes" / message.name)
                        continue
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


def open_closed():
    """Opens the closed agents that have messages waiting, whoever put them there"""
    for file in AGENTS.glob("*/agent.json"):
        agent = file.parent
        message = newest(agent)
        if not message or not closed(agent):
            continue
        tries, again, problem = tried.get(message, (0, 0, "it stops before it reads them"))
        if tries > TRIES or time.monotonic() < again:
            continue
        # Before opening it, as that can work and omp still stop before it reads the message
        tried[message] = tries + 1, time.monotonic() + GRACE, problem
        if tries == TRIES:
            notice = f"omp couldn't take its messages: {problem}. They're kept, so don't repeat them"
            post(agent, "outbox", f"({notice}. Any new message tries again.)")
            continue
        try:
            with lock(agent / "lock"):
                reopen(*find(agent.name))
        except Exception as error:
            tried[message] = tries + 1, time.monotonic() + GRACE, str(error)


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
        "Message an omp agent, which reopens it if it stopped. It answers in its own thread, where messages from "
        "outside Matrix are also posted. Other threads are refused.",
        name="The agent's name",
        message="The message",
        from_another_thread="Send it although the agent belongs to another thread, where it's also posted and "
        "answered. Only if Enzime asked for that in this thread",
    )
    tool(
        "omp_move",
        move,
        "Make an omp agent belong to this thread instead of its own, so that it answers here from now on. Only if "
        "Enzime asked for that in this thread.",
        name="The agent's name",
    )
    tool("omp_list", list_agents, "List the omp agents of every thread, and whether they're working")
    tool("omp_close", close, "Close an agent Enzime is finished with. Its workspace stays", name="The agent's name")

    ctx.register_system_prompt_section("omp-agents", (HERE / "instructions.md").read_text())
    ctx.register_hook("pre_llm_call", notes)
    ctx.register_hook("pre_llm_call", partial(threads.typed, ctx))
    threads.watch_corrections()
    threads.watch_answers()

    def connected(_, matrix):
        ctx.spawn_task(watch(ctx, matrix))
        ctx.spawn_task(threads.watch(matrix))
        # After that one, which says which connection is the current one
        ctx.spawn_task(threads.repeat(lambda _: asyncio.to_thread(open_closed), matrix))

    ctx.register_platform_handler("matrix", connected)
