"""Posts to Matrix threads as Hermes what was said in them somewhere else, without Hermes reading it

Whatever is in the outbox is still there after Hermes restarts or while Matrix is unreachable.
"""

import asyncio
import json
import re
import time

from hermes_constants import get_hermes_home

OUTBOX = get_hermes_home() / "thread-outbox"
# How many parts of a long message were already posted
sent = {}


def add(room, thread, name, text):
    # Lists, code and so on only work at the start of a line
    text = f"**{name}:**{'\n\n' if '\n' in text else ' '}{text}"
    OUTBOX.mkdir(exist_ok=True)
    draft = OUTBOX / f"{time.time_ns()}.draft"
    draft.write_text(json.dumps({"room": room, "thread": thread, "text": text}))
    draft.rename(draft.with_suffix(".json"))


def waiting():
    return [(file, json.loads(file.read_text())) for file in sorted(OUTBOX.glob("*.json"))]


async def post(matrix):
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


async def watch(matrix):
    while matrix.is_connected:
        await post(matrix)
        await asyncio.sleep(1)
