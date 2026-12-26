"""Reads the files that a command mentions, to show them to the model

The command and the files are whatever an agent came up with, so this can't trust either, and never runs any of it. It
only gives the model something to go by: which script really runs isn't worked out here.
"""

import fcntl
import fnmatch
import functools
import itertools
import os
import pwd
import re
import stat
from pathlib import Path

from agent.file_safety import (
    credential_locations,
    deny_key,
    deny_path_under,
    get_read_block_error,
    hermes_credential_homes,
    is_credential_name,
)

MAX_FILES = 12
MAX_FOLDERS = 4
MAX_LISTED = 40
# Characters of one file, and of everything together
MAX_FILE = 12_000
MAX_TOTAL = 48_000
# Words of one text to look for, and what's found of those
MAX_WORDS = 5_000
MAX_PATHS = 100
MAX_PATH = 1_024
# Names in a command to check for secrets
MAX_NAMES = 200

SECRET = "may hold secrets"
PRIVATE = "in a private folder"
HIDDEN_KEY = "[REDACTED PRIVATE KEY]"
NEAR_SECRETS = "what happens to files that may hold secrets"

SECRET_NAMES = (
    *("*.age", "*.asc", "*.gpg", "*.jks", "*.kdbx", "*.keychain*", "*.keystore", "*.keytab", "*.ovpn", "*.p8", "keys.txt", ".htpasswd"),
    *("*.env", ".dev.vars*", ".vault_pass*", "*.tfstate*", "*.tfvars", "rclone.conf", "wg*.conf", "fish_variables*", "secrets.*"),
    *("*_history*", "*.history", "history.*", ".viminfo", "state.db*", "kubeconfig*", "service[-_]account*.json"),
    *(".authinfo*", ".s3cfg*", ".boto*"),
)
SECRET_WORD = re.compile(
    r"(^|[^a-z])(passwords?|passwd|passphrases?|secrets?|tokens?|credentials?|cookies|(api|private)[-_]?keys?|auth\.json)([^a-z]|$)",
    re.IGNORECASE,
)
SECRET_FOLDERS = (
    *(".claude", ".codex", ".m2", ".mozilla", ".omp", ".password-store", ".thunderbird", ".zsh_sessions", "Code/hypersecrets"),
    *(".local/share/atuin", ".local/share/keyrings", "Library/Keychains"),
    *(".config/" + app for app in ("age", "Bitwarden", "Bitwarden CLI", "BraveSoftware", "chromium", "clan", "github-copilot", "google-chrome")),
    *(".config/" + app for app in ("hcloud", "op", "rclone", "sops", "tea", "vivaldi", "vivaldi-snapshot", "wireguard")),
)
# The rest of Hermes's folder has its settings, and what was said and printed
HERMES_READABLE = ("cache/scratch", "hooks", "plugins", "scripts", "skills")
SYSTEM_SECRETS = ("run/secrets", "run/secrets.d", "private/var/db", "var/db", "etc/wireguard", "private/etc/wireguard")
PRIVATE_FOLDERS = ("Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", ".Trash")

# Names like rotate-token.sh are about secrets rather than being one
SCRIPT_SUFFIXES = (".sh", ".bash", ".zsh", ".fish", ".py", ".js", ".mjs", ".ts", ".rb", ".pl", ".nix", ".applescript", ".mk")
# What these run isn't on the command line
BUILD_FILES = {"make": ("GNUmakefile", "Makefile"), "just": ("justfile", ".justfile"), "npm": ("package.json",)}
# Backwards, as looking for the end of a name from every dot in it could take minutes
BACKUP = re.compile(r"(~|(kab|pukcab|dlo|giro|evas|pws|pmt|\d{1,3})\.)*+")
SEPARATORS = re.compile(r"[\s;&|<>()\"'`=,{}\[\]]+")


def elsewhere(path):
    """On a disk that could hang when it's only looked at"""
    path = os.path.normpath(path)
    return any(deny_path_under(path, folder) for folder in ("/Volumes", "/Network", "/net"))


@functools.cache
def homes():
    return {os.path.realpath(home) for home in (Path.home(), pwd.getpwuid(os.getuid()).pw_dir)}


def off_limits(path):
    """Why not to open a path"""
    path = path[: len(path) - BACKUP.match(path[::-1]).end()]
    name = os.path.basename(path).casefold()

    def under(parents, folders):
        return any(deny_path_under(path, os.path.join(parent, folder)) for parent in parents for folder in folders)

    # /System/Volumes/Data and /.vol are other ways to write any path
    if re.match(r"/+(\.|system/volumes(/|$))", path, re.IGNORECASE):
        return "an unusual way to write a path"
    if under("/", ("dev", "proc")):
        return "a device"
    if elsewhere(path):
        return "on another disk"
    files, folders = credential_locations()
    hermes = hermes_credential_homes()
    if (
        is_credential_name(name)
        or any(fnmatch.fnmatchcase(name, secret) for secret in SECRET_NAMES)
        or SECRET_WORD.search(name) and not name.endswith(SCRIPT_SUFFIXES)
        or under(homes(), SECRET_FOLDERS)
        or under(hermes, ("",)) and not under(hermes, HERMES_READABLE)
        or under("/", SYSTEM_SECRETS)
        or deny_key(path) in files
        or any(deny_path_under(path, folder) for folder in folders)
    ):
        return SECRET
    if under(homes(), PRIVATE_FOLDERS):
        return PRIVATE
    return SECRET if get_read_block_error(path) else None


def short(path):
    home = str(Path.home())
    return "~" + path[len(home) :] if path.startswith(home + "/") else path


def mentioned(text, folders):
    """The paths that a text could mean, in any of the folders"""
    # How scripts find what's next to them
    text = re.sub(r"\$\(dirname [^()\n]*\)", ".", text)
    quoted = [word for pair in re.findall(r"'([^'\n]+)'|\"([^\"\n]+)\"", text) for word in pair]
    words = dict.fromkeys([*SEPARATORS.split(text.replace("$HOME/", "~/")), *quoted])
    words = [name for word in words for name in (word.removeprefix("file://").lstrip("@"), *BUILD_FILES.get(word, ()))]
    words = [os.path.expanduser(word) for word in words[:MAX_WORDS] if 0 < len(word) < MAX_PATH and "://" not in word and "\0" not in word]

    def found(folders):
        paths = dict.fromkeys(os.path.join(folder, word) for folder in folders for word in words)
        # Not with `..`, as that goes up from where a symlink leads
        paths = dict.fromkeys(path if ".." in path else os.path.normpath(path) for path in paths)
        # One that's missing only matters if it was clearly meant as a path
        return [path for path in paths if os.path.isabs(path) and path in words or not elsewhere(path) and os.path.lexists(path)]

    paths = found(folders or ["/"])
    # The command may go to a folder first
    inside = [path for path in paths if not elsewhere(path) and os.path.isdir(path)][:MAX_FOLDERS]
    return [*dict.fromkeys(paths + found(inside))][:MAX_PATHS]


def near_secrets(words, folder):
    """What can't be told about the files that a simple command names, or nothing

    It finds secrets by name, and folders that hold the ones listed above. It doesn't look inside other folders, so it
    misses a project's `.env` when only the project is named, and some private folders, such as `~/Library/Messages`.
    """
    separators = re.compile("[@=:;,]")
    if not folder:
        return "which files these are, as the folder isn't known"
    if any(len(word) > MAX_PATH for word in words) or sum(1 + len(separators.findall(word)) for word in words) > MAX_NAMES:
        return "what all of these files are, as there are too many or their names are too long"
    if any("file:" in word.lower() for word in words):
        return "which file its address opens"
    names = {}
    for word in words:
        # Names can also be inside a word, as in body=@.env and HEAD:.env
        inside = [word[match.end() :] for match in separators.finditer(word)]
        names |= dict.fromkeys([word, *inside, *separators.split(word)])
    files, folders = credential_locations()
    places = [*files, *folders, *(f"/{place}" for place in SYSTEM_SECRETS)]
    places += [os.path.join(home, folder) for home in homes() for folder in SECRET_FOLDERS]
    for name in names:
        path = re.sub("^/+", "/", os.path.join(folder, os.path.expanduser(name)))
        # Words like `password` are only names if there's such a file
        if not name or not re.search(r"[./]", name) and not (elsewhere(path) or os.path.lexists(path)):
            continue
        why = off_limits(os.path.normpath(path))
        real = path if why else os.path.realpath(path)
        why = why or off_limits(real)
        holds_secrets = any(deny_path_under(place, end) for place in places for end in (os.path.normpath(path), real))
        if holds_secrets or why and not (why == PRIVATE and os.path.isdir(real)):
            return NEAR_SECRETS
    return ""


class Look:
    """What a command mentions, as far as it could be read. Everything in here is ready to be sent"""

    def __init__(self, command, folder, redact):
        self.redact = redact
        self.files = {}
        self.folders = {}
        self.missing = []
        # Paths that weren't read in full, and why
        self.unread = {}
        # Whether a private key was hidden in a file, so that it can't be Low
        self.hidden_key = False
        self.room = MAX_TOTAL
        self.seen = set()

        texts = [(command, [folder] if folder else [])]
        # This grows while it goes through them
        for text, folders in texts:
            for path in mentioned(text, folders):
                inner = self.open(path)
                if inner and path.endswith(SCRIPT_SUFFIXES):
                    texts.append((inner, [*folders, os.path.dirname(path)]))

    def name(self, path):
        return self.redact(short(path))

    def skip(self, path, why):
        self.unread[self.name(path)] = why

    def open(self, path):
        """Reads a file or folder, and returns the text that the model gets"""
        # Before anything that touches it, and again for where its symlinks lead
        why = off_limits(os.path.normpath(path))
        real = path if why else os.path.realpath(path)
        if real in self.seen:
            return None
        self.seen.add(real)
        why = why or off_limits(real)
        if why:
            return self.skip(path, why)
        try:
            status = os.lstat(real)
            if not stat.S_ISREG(status.st_mode) and not stat.S_ISDIR(status.st_mode):
                return self.skip(path, "not a normal file")
            # Reading it would download it from iCloud
            if status.st_flags & 0x40000000:
                return self.skip(path, "not downloaded")
            file = os.open(real, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC)
            try:
                # It may have been swapped for something else since it was checked
                opened = os.fsdecode(fcntl.fcntl(file, fcntl.F_GETPATH, b"\0" * 1024).split(b"\0")[0])
                if why := off_limits(opened):
                    return self.skip(path, why)
                if stat.S_ISDIR(os.fstat(file).st_mode):
                    return self.list(path, file)
                if len(self.files) >= MAX_FILES or self.room <= 0:
                    return self.skip(path, "too much to read")
                start = os.read(file, MAX_FILE * 2)
            finally:
                os.close(file)
        except FileNotFoundError:
            return self.missing.append(self.name(path))
        except OSError as error:
            return self.skip(path, (error.strerror or "couldn't be opened").lower())
        if b"\0" in start:
            return self.skip(path, f"a program or other binary file, {status.st_size:,} bytes")

        # Before cutting it, or half of a secret might not look like one
        text = self.redact(start.decode(errors="replace"))
        self.hidden_key = self.hidden_key or HIDDEN_KEY in text
        size = min(MAX_FILE, self.room)
        if len(start) < status.st_size or len(text) > size:
            self.skip(path, f"only read the start of its {status.st_size:,} bytes")
            text = f"{text[:size]}\n[cut short here by Hermes, there is more]"
        self.files[self.name(path)] = text
        self.room -= len(text)
        return text

    def list(self, path, file):
        if len(self.folders) >= MAX_FOLDERS:
            return self.skip(path, "too many folders to list")
        with os.scandir(file) as entries:
            names = [entry.name + ("/" if entry.is_dir(follow_symlinks=False) else "") for entry in itertools.islice(entries, 1000)]
        listed = [self.redact(name) for name in sorted(names)[:MAX_LISTED]]
        self.folders[self.name(path)] = listed + ([f"(and at least {len(names) - MAX_LISTED} more)"] if len(names) > MAX_LISTED else [])
