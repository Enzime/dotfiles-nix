"""Knows which commands are simple enough to be Low

It only says yes to plain words, joined by ; && || | or line breaks, where each program is listed here and so is every
option. What isn't listed is at least Medium, however harmless it is. What the listed programs do to files, services or
websites isn't judged here, only that the command doesn't tell them to run something else. Some still do by themselves:
`nix build` runs build code, and Git's settings can name programs.
"""

import re
import shlex

GIT = "LUabnprsuvw --abbrev-ref --all --cached --format --graph --name-only --name-status --oneline --short --show-toplevel --since --staged --stat"
JJ = "mnprsT --from --git --ignore-working-copy --limit --message --name-only --no-graph --no-pager --revisions --stat --summary --template --to"
GH = "LRcqs --comments --jq --json --limit --log --log-failed --repo --state"

# The letters that each program's short options may have, and digits are always fine
PROGRAMS = dict(
    program.split(":")
    for program in "basename: cat:benstuv chmod:Rv cp:Rafinprv cut:bcdfs date:Ijru df:Hhik diff:Nabiqrsuwy dirname: du:acdhkmsx echo:en false: "
    "file:Lbhi head:cnq ln:fhnsv ls:AFGHLRSTUacdfghiklnoprstux mkdir:mpv mv:finv nix-collect-garbage: pgrep:afilnux ps:AMacefgjloptuvwx pwd:LP "
    "readlink:efn realpath:eqms rm:Rdfirv rmdir:pv shasum:ab sleep: sort:bcdfghiknorstuV stat:FLflnrstx tail:Fcfnqr tee:ai touch:acmt tr:Ccds "
    "true: uniq:cdfisu wc:Lclmw which:as whoami:".split()
)
# These can also have long ones
PROGRAMS |= {
    "curl": "GHILOSXdfimos --data --fail --header --location --max-time --output --request --silent",
    "fd": "EHILadegipstu --extension --glob --hidden --max-depth --no-ignore --type",
    "find": " -delete -empty -iname -maxdepth -mindepth -mmin -mtime -name -newer -not -o -path -print -prune -size -type",
    "gh api": "FHXfq --field --header --jq --method --paginate --raw-field",
    **dict.fromkeys(("grep", "egrep", "fgrep"), "ABCEFHILPRabcehilmnoqrsvwx --color --exclude --exclude-dir --include"),
    "jq": "CMRSacenrs --arg --argjson --compact-output --exit-status --raw-output --slurp",
    "kill": " -HUP -INT -KILL -TERM",
    "rg": "ABCFHILNSUceghilnoqstuvwx --color --count --files --glob --hidden --ignore-case --no-heading --no-ignore --type",
    **{f"gh {what}": GH for what in ("issue list", "issue view", "pr checks", "pr diff", "pr list", "pr view", "repo view", "run list", "run view")},
    **{f"git {what}": GIT for what in ("blame", "branch", "diff", "log", "ls-files", "rev-parse", "show", "status")},
    **{f"jj {what}": JJ for what in ("commit", "describe", "diff", "file list", "file show", "log", "new", "op log", "show", "st", "status")},
    **dict.fromkeys(("launchctl list", "launchctl print", "nix build", "nix eval", "nix flake metadata", "nix flake show", "nix log"), ""),
}
# After these, a setting that names a program could be new
WRITERS = {"cp", "curl", "ln", "mv", "sort", "tee", "uniq"}
CONFIGURABLE = {"gh", "git", "jj", "nix"}
TOKEN = re.compile(
    r"""[ \t]*+(?:(?P<end>\n|;|&&|\|\|?)|(?:2>&1|[12]?>/dev/null)(?![^\s;|])"""
    r"""|(?P<word>(?!\#)(?:[\w./:@%+,=~\#-]|'[ -&(-~\n]*'|"[ #%-\[\]-_a-~\n]*")++))""",
    re.ASCII,
)


def allowed(words):
    size = next((size for size in (1, 2, 3) if " ".join(words[:size]) in PROGRAMS), None)
    if not size:
        return False
    letters, *longer = PROGRAMS[" ".join(words[:size])].split(" ")
    options = [word for word in words[size:] if word.startswith("-") and word not in ("-", "--")]
    # Anything else is someone else's code
    if words[0] == "nix" and words[1] in ("build", "eval", "flake") and not all(word.startswith((".", "/", "~", "#", "-")) for word in words[size:]):
        return False
    # curl works these out by itself, so what it opens isn't what it says
    if words[0] == "curl" and re.search(r"[{\[]", "".join(words)):
        return False
    return all(re.fullmatch(rf"-[{letters}\d]+", option) or option.split("=")[0] in longer for option in options)


def simple(command):
    """The words of each command, or None if it isn't certain that they only run the programs listed here"""
    command, commands, position = command.strip(" \t\n"), [[]], 0
    # ~+ is the folder it runs in, and ~name is someone's home
    if re.search(r"(^|[\s=:])~[^/\s;|]", command):
        return None
    while position < len(command):
        token = TOKEN.match(command, position)
        if not token:
            return None
        position = token.end()
        if token["end"]:
            commands.append([])
        elif token["word"]:
            commands[-1] += shlex.split(token["word"])
    commands, written = [words for words in commands if words], False
    for words in commands:
        if not allowed(words) or written and words[0] in CONFIGURABLE:
            return None
        written = written or words[0] in WRITERS or words[:2] == ["jj", "new"]
    return commands or None
