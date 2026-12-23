"""Posts to Matrix threads as Hermes what was said in them somewhere else, without Hermes reading it

Whatever is in the outbox is still there after Hermes restarts or while Matrix is unreachable.
"""

import asyncio
import functools
import inspect
import json
import re
import time
from contextlib import suppress

from agent.reply_delivery import reply_admission
from gateway import session_busy_controls
from gateway.platforms.base import SendResult
from gateway.session_ingress import viewer_turn
from hermes_cli.plugin_session import _turn_authority
from hermes_constants import get_hermes_home

OUTBOX = get_hermes_home() / "thread-outbox"
CLIENTS = {
    "mobile": "in the app",
    "webapp": "in the Webapp",
    "desktop": "in the desktop app",
    "tui": "in the terminal",
}

posting = asyncio.Lock()
# How many parts of a long message were already posted
sent = {}
# The messages from other apps that Hermes has started on
elsewhere = set()
# What to post with, once it's connected
connection = None


def add(room, thread, name, text):
    # Lists, code and so on only work at the start of a line
    text = f"**{name}:**{'\n\n' if '\n' in text else ' '}{text}" if name else text
    OUTBOX.mkdir(exist_ok=True)
    draft = OUTBOX / f"{time.time_ns()}.draft"
    draft.write_text(json.dumps({"room": room, "thread": thread, "text": text}))
    draft.rename(draft.with_suffix(".json"))


def waiting():
    return [(file, json.loads(file.read_text())) for file in sorted(OUTBOX.glob("*.json"))]


async def post(matrix):
    async with posting:
        stuck = set()
        for file, message in waiting():
            place = message["room"], message["thread"]
            if place in stuck:
                continue
            metadata = {"thread_id": message["thread"]} if message["thread"] else None
            parts = matrix.truncate_message(message["text"], matrix.max_message_length, len_fn=matrix.message_len_fn)
            for part in parts[sent.get(file, 0) :]:
                # A code block doesn't end if the "(1/3)" is on the same line
                part = re.sub(r"``` (\(\d+/\d+\))$", r"```\n\1", part)
                if not (await matrix.send(message["room"], part, metadata=metadata)).success:
                    stuck.add(place)
                    break
                sent[file] = sent.get(file, 0) + 1
            else:
                file.unlink()
                sent.pop(file, None)


def in_matrix(source):
    # Once its thread has moved on to another session, a session only continues in the apps
    return source.platform.value == "matrix" and not source.detached_route


def add_typed(source, client, text, attachments):
    client = client or {}
    where = CLIENTS.get(client.get("kind")) or f"in {client.get('name', 'another app')}"
    text = " ".join(filter(None, [text, attachments and "(with an attachment)"]))
    add(source.chat_id, source.thread_id, f"You, {where}", text)


def typed(ctx, **_):
    """Before each turn, copies what started it if that was typed in another app"""
    session, message = viewer_turn.get(), reply_admission.get()
    # Subagents share the message of the turn that started them
    if not session or message in elsewhere or not in_matrix(session.source):
        return
    elsewhere.add(message)
    # As it was typed, since Hermes's hooks only get it with notes for the model added
    said = _turn_authority().persistence.admissions.get(admission_id=message).payload
    # What the app wrote itself, or a command it turned into a prompt
    if "kind" in said.get("display_v1", {}) or said["text"].startswith("[IMPORTANT: The user has invoked"):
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


async def watch(matrix):
    global connection
    connection = asyncio.get_running_loop(), matrix
    take_replies(matrix)
    while matrix.is_connected:
        await post(matrix)
        await asyncio.sleep(1)
