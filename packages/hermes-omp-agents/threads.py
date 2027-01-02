"""Posts messages to Matrix threads as Hermes without starting a turn, such as what was said somewhere else

Those with a `user` are also saved in the thread's session. Whatever is in the outbox is still there
after Hermes restarts or while Matrix is unreachable.
"""

import asyncio
import functools
import inspect
import json
import logging
import re
import time
from contextlib import suppress
from contextvars import ContextVar

from agent.reply_delivery import reply_admission
from gateway import session_busy_controls
from gateway.platforms.base import SendResult
from gateway.session_automation import wake_route_envelope
from gateway.session_controls import AuthorityConnection
from gateway.session_ingress import viewer_turn
from hermes_cli.plugin_session import _turn_authority
from hermes_constants import get_hermes_home
from persistence.conversation.messages import NewMessage
from session_rules.turns import describe_skill_invocation
from tools.clarify_tool import _clean_answer

OUTBOX = get_hermes_home() / "thread-outbox"
# Claude refuses conversations that don't start with a user message. Hermes's apps don't show this one
NOTE = (
    "[System note: The next message was posted in this thread automatically, maybe before the messages above it, "
    "and not in reply to Enzime. If it starts with an omp agent's name in bold, it's that agent's words]"
)
# How many seconds an agent's reports wait for a message that can't be saved, and at most between tries
PATIENCE = 60
CLIENTS = {
    "mobile": "in the app",
    "webapp": "in the Webapp",
    "desktop": "in the desktop app",
    "tui": "in the terminal",
}

posting = asyncio.Lock()
# While Hermes is given an answer from another app
answering = asyncio.Lock()
# Of its own, as saving can take a minute if the database is locked
saving = asyncio.Lock()
# How many parts of a long message were already posted
sent = {}
# Since when messages in a thread couldn't be saved, and when to try again
failing = {}
retry = {}
# The messages from other apps that Hermes has started on
elsewhere = set()
# What to post with, once it's connected
connection = None
# Who to show the message being sent as from, if that isn't Hermes
profile = ContextVar("profile", default=None)


def labelled(name, text):
    # Lists, code and so on only work at the start of a line
    return f"**{name}:**{'\n\n' if '\n' in text else ' '}{text}"


def add(room, thread, name, text, user=None, author=None):
    text = labelled(name, text) if name else text
    OUTBOX.mkdir(exist_ok=True)
    draft = OUTBOX / f"{time.time_ns()}.draft"
    draft.write_text(json.dumps({"room": room, "thread": thread, "text": text, "user": user, "author": author}))
    draft.rename(draft.with_suffix(".json"))


def waiting(suffix=".json"):
    return [(file, json.loads(file.read_text())) for file in sorted(OUTBOX.glob(f"*{suffix}"))]


def working(room, thread):
    """Whether Hermes is on a turn in the thread's session"""
    authority = _turn_authority()
    sessions = [session for session in authority.runner.session_store.list_sessions() if session.origin]
    here = [s.session_id for s in sessions if (s.origin.chat_id, s.origin.thread_id) == (room, thread)]
    return any(authority.logical_owner(session) in authority.executing for session in here)


async def save(matrix, name, message):
    """Adds a posted message to its thread's session, making the session if `user` hasn't written there yet"""
    room, thread, user = message["room"], message["thread"], message["user"]
    # The same as for a message from them, so that their first one continues this session
    relation = {"rel_type": "m.thread", "event_id": thread}
    *_, source = await matrix._resolve_message_context(room, user, thread, "", {}, relation)
    authority = _turn_authority()
    session = await authority.runner.async_session_store.get_or_create_session(source)
    messages = authority.persistence.aio.messages
    # Keeps a turn from starting until it's saved, as this would end up in the middle of that turn
    lease = await authority.runner._turn_leases.acquire(session.session_id, owner_key="thread-outbox", generation=0)
    try:
        # Hermes may have restarted right after saving it
        if not await messages.has_platform_message_id(session.session_id, name):
            note = NewMessage(role="user", content=NOTE, display_kind="hidden")
            posted = NewMessage(role="assistant", content=message["text"], platform_message_id=name)
            await messages.append_batch(session.session_id, [note, posted])
    finally:
        authority.runner._turn_leases.release(lease)


async def save_posted(matrix):
    async with saving:
        stuck = set()
        for file, message in waiting(".posted"):
            place = message["room"], message["thread"]
            if place in stuck:
                continue
            stuck.add(place)
            try:
                if time.monotonic() < retry.get(place, 0) or working(*place):
                    continue
                await save(matrix, file.stem, message)
            except Exception:
                # It may only be that the database is locked
                if place not in failing:
                    logging.getLogger(__name__).exception("Couldn't save a message in its thread's session yet")
                now = time.monotonic()
                retry[place] = now + min(now - failing.setdefault(place, now), PATIENCE)
            else:
                stuck.remove(place)
                failing.pop(place, None)
                file.unlink()


async def post(matrix):
    async with posting:
        stuck = set()
        for file, message in waiting():
            place = message["room"], message["thread"]
            if place in stuck:
                continue
            metadata = {"thread_id": message["thread"]} if message["thread"] else None
            name = message.get("author")
            # Each copy gets an ID of its own, as Sable shows ones with the same ID in a row under a single name
            shown = name and {"id": file.stem, "displayname": name, "has_fallback": True}
            length = matrix.max_message_length - (matrix.message_len_fn(labelled(name, "\n")) if name else 0)
            parts = matrix.truncate_message(message["text"], length, len_fn=matrix.message_len_fn)
            for part in parts[sent.get(file, 0) :]:
                # A code block doesn't end if the "(1/3)" is on the same line
                part = re.sub(r"``` (\(\d+/\d+\))$", r"```\n\1", part)
                part = labelled(name, part) if name else part
                with profile.set(shown):
                    result = await matrix.send(message["room"], part, metadata=metadata)
                if not result.success:
                    stuck.add(place)
                    break
                sent[file] = sent.get(file, 0) + 1
            else:
                if message.get("user"):
                    # So that it's saved but not posted again if Hermes restarts now
                    file.rename(file.with_suffix(".posted"))
                else:
                    file.unlink()
                sent.pop(file, None)


async def post_soon(matrix):
    # Without waiting long if Matrix is unreachable
    await asyncio.wait({asyncio.ensure_future(post(matrix))}, timeout=5)


def unsaved(session_key):
    """The room, thread and user of each message for the thread's session that isn't in it yet"""
    messages = [message for _, message in waiting() + waiting(".posted") if message.get("user")]
    places = [(message["room"], message["thread"], message["user"]) for message in messages]
    return [place for place in places if session_key.endswith(f":{place[1]}")]


def arriving(session_key):
    """Whether a message for the thread's session is still being posted or saved, unless that keeps failing"""
    now = time.monotonic()
    return any(now - failing.get((room, thread), now) < PATIENCE for room, thread, _ in unsaved(session_key))


def locate(session_key):
    """The room and thread of a session in Matrix, whether or not Hermes has it"""
    if ":matrix:" not in session_key:
        return None
    room, _, thread = session_key.split(":", 4)[4].partition(":$")
    return room, thread and f"${thread}"


def unanswered(session_key):
    """The room, thread and user of a session Hermes can't be woken in, as nobody has written there from Matrix yet"""
    authority = _turn_authority()
    session = authority.runner.session_store.lookup_by_session_key(session_key)
    if not session:
        # It may still have to be made
        return next(iter(unsaved(session_key)), None)
    source = session.origin
    if in_matrix(source) and not wake_route_envelope(authority, session):
        return source.chat_id, source.thread_id, source.user_id


def in_matrix(source):
    # Once its thread has moved on to another session, a session only continues in the apps
    return source.platform.value == "matrix" and not source.detached_route


def as_typed(text):
    """Without what the apps add for the model"""
    # The contents of files, which come along when sending a message again
    text = re.split(r"\n+--- (?:Context Warnings|Attached Context) ---\n", text)[0]
    # The prompt that a command to load a skill is turned into
    return describe_skill_invocation(text, separator=" ") or text


def add_typed(source, client, text, attachments):
    client = client or {}
    where = CLIENTS.get(client.get("kind")) or f"in {client.get('name', 'another app')}"
    text = " ".join(filter(None, [as_typed(text), attachments and "(with an attachment)"]))
    add(source.chat_id, source.thread_id, None, text, author=f"Enzime ({where})")


def typed(ctx, **_):
    """Before each turn, copies what started it if that was typed in another app"""
    session, message = viewer_turn.get(), reply_admission.get()
    # Subagents share the message of the turn that started them
    if not session or message in elsewhere or not in_matrix(session.source):
        return
    elsewhere.add(message)
    # As it was typed, since Hermes's hooks only get it with notes for the model added
    said = _turn_authority().persistence.admissions.get(admission_id=message).payload
    # What the app wrote itself
    if "kind" in said.get("display_v1", {}):
        return
    add_typed(session.source, ctx.turn_client(), said["text"], "attachments_v1" in said)
    if connection:
        # So that it's above anything Hermes says about it
        loop, matrix = connection
        with suppress(TimeoutError):
            asyncio.run_coroutine_threadsafe(post(matrix), loop).result(5)


def watch_corrections():
    """Copies what's typed in another app while Hermes is working, as that doesn't start a turn"""
    correct = inspect.unwrap(session_busy_controls.correct)

    @functools.wraps(correct)
    async def copied(app, ref, params, **options):
        result = await correct(app, ref, params, **options)
        source = app.authority.sessions[ref.session_id].source
        if result.get("status") in ("queued", "redirected") and in_matrix(source):
            add_typed(source, app.client, params["text"], params.get("attachments"))
        return result

    session_busy_controls.correct = copied


def watch_answers():
    """Copies answers to Hermes's questions from another app, as those don't start a turn either"""
    answer = AuthorityConnection.respond_clarify

    @functools.wraps(answer)
    async def copied(app, ref, params):
        app.authority.authorize(app.actor, ref, "session:respond")
        session = app.authority.sessions[ref.session_id]
        # Hermes forgets the question once it's answered
        _, prompt = session.controls.pending.get(str(params.get("prompt_id")), (None, None))
        async with answering:
            result = await answer(app, ref, params)
            taken = prompt and result["status"] == "resolved" and in_matrix(session.source)
            # A list if it takes several choices, and empty if I skipped it
            said = taken and _clean_answer(params["answer"], prompt["multi_select"])
            if said:
                add_typed(session.source, app.client, said if isinstance(said, str) else ", ".join(said), None)
        if said and connection:
            await post_soon(connection[1])
        return result

    AuthorityConnection.respond_clarify = copied


def hold_questions(matrix):
    """Keeps a question below my answer to the one before it"""

    async def send(**question):
        async with answering:
            pass
        await post_soon(matrix)
        return await type(matrix).send_clarify(matrix, **question)

    matrix.send_clarify = send


def show_names(matrix):
    """Shows copies under their own name, and marks the label that other apps show, so that Sable leaves it out"""

    async def send(room, content):
        if shown := profile.get():
            name = shown["displayname"]
            body = re.sub(rf"^\*\*{re.escape(name)}:\*\*(\n\n| )", lambda _: f"{name}: ", content["body"])
            content = content | {"body": body, "com.beeper.per_message_profile": shown}
            if "formatted_body" in content:
                # In a paragraph of its own if the text has several, which would leave an empty one
                label = rf"^(<p>)?<strong>{re.escape(name)}:</strong>(?(1)</p>)\s*"
                marked = f"<strong data-mx-profile-fallback>{name}: </strong>"
                content["formatted_body"] = re.sub(label, lambda _: marked, content["formatted_body"])
        return await type(matrix)._send_room_message(matrix, room, content)

    matrix._send_room_message = send


def take_replies(matrix):
    """Keeps replies below the messages they answer, as Hermes gives up on them after a few minutes"""

    async def send(event, session_key, text, metadata, **options):
        source = event.source
        place = source.chat_id, source.thread_id
        behind = any((message["room"], message["thread"]) == place for _, message in waiting())
        if options.get("is_ephemeral_response") or not (event.message_id in elsewhere or behind):
            return await type(matrix).send_final_ledgered(matrix, event, session_key, text, metadata, **options)
        add(*place, None, text)
        await post(matrix)
        return SendResult(success=True), matrix

    matrix.send_final_ledgered = send


async def repeat(step, matrix):
    # Matrix stays "connected" after Hermes has replaced it with a new one, which starts its own
    while matrix.is_connected and connection[1] is matrix:
        try:
            await step(matrix)
        except Exception:
            logging.getLogger(__name__).exception("Couldn't go through the messages for threads")
        await asyncio.sleep(1)


async def watch(matrix):
    global connection
    connection = asyncio.get_running_loop(), matrix
    take_replies(matrix)
    hold_questions(matrix)
    show_names(matrix)
    # Separately, so that a slow save doesn't hold up what's posted
    await asyncio.gather(repeat(post, matrix), repeat(save_posted, matrix))
