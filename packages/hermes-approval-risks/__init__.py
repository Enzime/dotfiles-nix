"""Says how risky a command is, below the message asking to approve it

It only informs. Nothing here answers the request, or changes the choices or what runs.
"""

import json
import logging
import os
import re
import time
from collections import OrderedDict
from dataclasses import dataclass, field
from functools import partial
from pathlib import Path

from agent.auxiliary_client import AuxiliaryExplicitCancellation, aux_interrupt_protection
from agent.redact import redact_approval_display
from gateway.session_context import NON_MESSAGING_SESSION_SURFACES, get_session_env
from tools.terminal_tool import _get_env_config, resolve_task_overrides, tool_session_cwd

from .look import NEAR_SECRETS, Look, near_secrets, short
from .simple import simple

INSTRUCTIONS = (Path(__file__).parent / "instructions.md").read_text()
TASK = "approval_risk"
# Seconds for everything, just before Hermes would send the prompt by itself, and for each try.
# Hermes retries by itself, so the second one gets what the first one leaves
LIMIT = 59
TRY = 30
# Characters of a command that the model sees
MAX_COMMAND = 24_000
# Characters of each part of its answer
MAX_PART = 300
MAX_DANGERS = 3
LEVELS = "low", "medium", "high"
# Also finds clientSecret and APIKey, and rather hides an author too many
SECRET_KEY = re.compile(r"pass|pwd|secret|token|credential|cookie|auth|(api|private|access|account|encryption|signing)[-_ ]?key", re.IGNORECASE)
# os.environ["X_PASSWORD"] = "..." or headers["Authorization"] = "Bearer ...", but only a value without other spaces,
# escapes or shell syntax, as that could be code. A single word can still be a command
SECRET_ITEM = re.compile(
    rf"""(?P<name>\[\s*(?P<quote>["'])(?=[^"'\n]{{0,100}}(?:{SECRET_KEY.pattern}))[^"'\n]*+(?P=quote)\s*\]\s*=\s*)"""
    r"""[bfru]{0,2}(?P<end>"{3}|'{3}|"|')(?:(?:Bearer|Basic|token) )?+(?:(?!(?P=end))[^\s\\;&|<>(){}$`]){1,500}+(?P=end)""",
    re.IGNORECASE,
)

logger = logging.getLogger(__name__)
# The latest tool calls, since the request doesn't say which folder a command is for
calls = OrderedDict()


@dataclass
class Assessment:
    # One of LEVELS, or None if the model gave no clear one
    level: str | None = None
    reason: str = ""
    # Worst first
    dangers: list[str] = field(default_factory=list)
    # Only what could change the level
    unknown: str = ""
    # Text in the command or a file that tries to sway the level
    claim: str = ""
    # Why there's no assessment
    problem: str = ""


def remember(tool_name="", args=None, task_id="", tool_call_id="", **_):
    if tool_call_id:
        calls[tool_call_id] = tool_name, args or {}, task_id
    while len(calls) > 64:
        calls.popitem(last=False)


def masked(value, redact):
    """Redacts every text in a value by itself, since in JSON a line break is no longer the end of a password"""
    if isinstance(value, dict):
        # Also {"name": "X_PASSWORD", "value": "..."}
        named = any(str(name).lower() in ("name", "key") and SECRET_KEY.search(str(inner)) for name, inner in value.items())
        return {
            redact(str(name)): "***" if SECRET_KEY.search(str(name)) or named and str(name).lower() == "value" else masked(inner, redact)
            for name, inner in value.items()
        }
    if isinstance(value, (list, tuple)):
        # Also ["--password", "..."]
        flags = [False, *(isinstance(inner, str) and re.match("-[^=]*$", inner) and SECRET_KEY.search(inner) for inner in value)]
        return ["***" if flag else masked(inner, redact) for flag, inner in zip(flags, value, strict=False)]
    return redact(value) if isinstance(value, str) else value


def cut(text):
    if len(text) <= MAX_COMMAND:
        return text
    size = MAX_COMMAND // 2
    return f"{text[:size]}\n[{len(text) - 2 * size} characters left out here by Hermes]\n{text[-size:]}"


def tidy(text):
    """Part of the answer as one line that can't look like anything else in the prompt"""
    text = " ".join(text.split()).rstrip(".")
    if len(text) > MAX_PART:
        text = text[:MAX_PART].rsplit(" ", 1)[0] + "… (cut short)"
    # Everything is escaped except short pieces of code, and addresses become code so they aren't links
    text = "".join(
        (piece if piece[0] == "`" else f"`{piece}`")
        if index % 2
        else re.sub(r"[\\`*_\[\]|~]|^[#>+=-]|(?<=^\d)[.)]", r"\\\g<0>", piece).replace("<", "&lt;").replace("$", "&#36;")
        for index, piece in enumerate(re.split(r"(`[^`]+`|https?://[^\s`)]+)", text))
    )
    return text.replace("@", "@\u2060")


def understood(answer, doubt, redact):
    """The model's answer, trusting neither its shape nor that its level fits the rest of it"""
    try:
        answer = json.loads(answer[answer.index("{") : answer.rindex("}") + 1])
    except ValueError:
        # Also when it stopped halfway, as then the JSON doesn't end
        return Assessment(problem="the AI gave no usable answer. It may have refused, which can happen when a command looks risky")

    def texts(key):
        value = answer.get(key)
        values = value if isinstance(value, list) else [value]
        return [redact(text).strip() for text in values if isinstance(text, str) and re.search(r"\w", text)]

    level = "".join(texts("risk")).lower()
    result = Assessment(
        level=level if level in LEVELS else None,
        reason=" ".join(texts("reason")),
        dangers=texts("dangers")[:MAX_DANGERS],
        unknown=" ".join(texts("unknown")),
        claim=" ".join(texts("claim")),
    )
    if result.level == "low" and (doubt or result.unknown or result.dangers or result.claim):
        result.level = "medium"
    if result.level == "medium" and not result.dangers:
        # What the code found, unless the model said it better
        result.unknown = result.unknown or doubt
    return result


def assess(ctx, command, description, call):
    deadline = time.monotonic() + LIMIT
    tool, arguments, task = call

    def redact(text):
        # Hermes's redaction could freeze it for minutes on a long run of blanks
        return ctx.redact_text(SECRET_ITEM.sub(r"\g<name>***", re.sub(r"[^\S\n]{200,}", " ", text)), force=True)

    # What really runs, unless this is a script's own command, as that comes with the script's call
    code = str(arguments.get("code" if tool == "execute_code" else "command"))
    shown = redact_approval_display(code)
    known = shown == command if tool == "terminal" else tool == "execute_code" and shown in command
    code = code if known else command
    # Everything from here on is redacted once, before it's cut or becomes JSON
    text = redact(code)
    facts = {"command": cut(text), "why it was flagged": cut(redact(description))}
    if tool:
        facts["tool"] = tool
    if tool not in ("terminal", "execute_code", None):
        facts["arguments"] = cut(json.dumps(masked(arguments, redact), default=str, ensure_ascii=False))
    # These never quote the command, as what's quoted could be a secret
    doubt = ""
    commands = simple(code) if known and tool == "terminal" and len(text) <= MAX_COMMAND else None
    if not commands:
        what = {"terminal": "this shell command", "execute_code": "this Python code"}.get(tool, f"`{tool}`" if tool else "this")
        doubt = f"whether that's all it does, as {what} isn't simple enough to check"
    elif text != code:
        doubt = "what's hidden in it as a secret"
    if description.startswith("[machine:") or _get_env_config()["env_type"] != "local":
        facts["note"] = "This runs on another machine, so none of its files could be read"
        doubt = "what's on that machine, as its files can't be read"
    else:
        folder = None
        if known:
            usual = tool_session_cwd(task) or resolve_task_overrides(task).get("cwd") or _get_env_config()["cwd"]
            folder = os.path.join(usual, os.path.expanduser(arguments.get("workdir") or ""))
            folder = folder if os.path.isabs(folder) else None
        look = Look(facts["command"], folder, redact)
        if not doubt:
            doubt = NEAR_SECRETS if look.hidden_key else near_secrets([word for words in commands for word in words], folder)
        facts["folder it runs in"] = redact(short(folder)) if folder else "unknown"
        facts["files"] = look.files
        facts["folders"] = look.folders
        facts["don't exist now"] = look.missing
        facts["not read, or not all of it"] = look.unread
    # The code adds this to the prompt by itself, but without it here Sonnet refuses to rate some dangerous scripts
    facts["unclear"] = doubt
    messages = [
        {"role": "system", "content": INSTRUCTIONS},
        {"role": "user", "content": json.dumps(facts, ensure_ascii=False, indent=1)},
    ]
    # Otherwise it would go on to a third try, and then to another model
    with aux_interrupt_protection(cancel_check=lambda: time.monotonic() > deadline):
        answer = ctx.llm.complete(messages, task=TASK, timeout=TRY, purpose="rate a command's risk").text
    return understood(answer, doubt, lambda text: redact_approval_display(redact(text), force=True, prose=True))


def message(result):
    if result.problem:
        return f"**No risk rating this time**, {result.problem}."
    # Without a level, its reason could still pass for one
    reason = result.reason if result.level else "The AI gave no clear level"
    parts = [f"**Risk: {(result.level or 'unknown').capitalize()}.** {tidy(reason)}"]
    if result.dangers:
        parts.append("\n".join(f"- {tidy(danger)}" for danger in result.dangers))
    if result.claim:
        parts.append(f"**Don't go by this claim:** {tidy(result.claim)}")
    if result.unknown:
        parts.append(f"**Couldn't tell:** {tidy(result.unknown)}")
    low = " Low only means it found no danger in what it could read." if result.level == "low" else ""
    parts.append(f"(Written by AI, which can be wrong.{low})")
    return "\n\n".join(parts)


def asked(ctx, command="", description="", surface="", tool_call_id="", **_):
    # The rest are questions from MCP servers, or prompts in the apps, which wouldn't show it
    if surface != "gateway" or get_session_env("HERMES_SESSION_PLATFORM") in NON_MESSAGING_SESSION_SURFACES:
        return None
    started = time.monotonic()
    try:
        result = assess(ctx, command, description, calls.get(tool_call_id, (None, {}, "")))
        text = message(result)
    except (Exception, AuxiliaryExplicitCancellation) as error:
        late = isinstance(error, AuxiliaryExplicitCancellation) or "timeout" in type(error).__name__.lower()
        logger.warning("Couldn't rate an approval: %s", type(error).__name__, exc_info=not late)
        result = Assessment(problem="it took too long" if late else "something went wrong")
        text = message(result)
    logger.info("Rated an approval in %.1fs (%s)", time.monotonic() - started, result.problem or f"{result.level or 'unknown'} risk")
    return text


def register(ctx):
    ctx.register_auxiliary_task(
        TASK, display_name="Approval risks", description="Says how risky a command is when asking to approve it"
    )
    ctx.register_hook("pre_tool_call", remember)
    ctx.register_hook("approval_explanation", partial(asked, ctx))
