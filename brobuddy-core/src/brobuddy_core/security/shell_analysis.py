"""Shell command analysis for the Security Gatekeeper (stdlib ``shlex``, no regex-only matching).

``analyze_shell`` splits a command into pipelines and simple commands (``;``, ``&&``, ``||``,
``|``, ``&``, newlines), pulls out ``$(...)``, backticks and ``<(...)`` and analyzes them
recursively, unwraps wrappers (``sudo``, ``env``, ``command``, ``exec``, ``nohup``, ``xargs``,
``timeout``, ...), follows ``sh -c`` / ``bash -c`` / ``eval`` / interpreter ``-c``/``-e`` code
and AppleScript ``do shell script`` strings, then rates every simple command.

Detection is heuristic. Anything it cannot read (unbalanced quotes, a dynamic command name,
nesting too deep) is reported as ``dynamic`` and rated at least DANGEROUS, never SAFE, and the
policy makes dynamic commands need a human even in Turbo / auto-approve.
"""

from __future__ import annotations

import os
import re
import shlex
from dataclasses import dataclass, field
from typing import Dict, List, Optional

from brobuddy_core.security import paths as _paths

SAFE, DANGEROUS, CRITICAL = 0, 1, 2
_NAMES = {SAFE: "SAFE", DANGEROUS: "DANGEROUS", CRITICAL: "CRITICAL"}
MAX_DEPTH = 6

SHELLS = frozenset({"sh", "bash", "zsh", "dash", "ksh", "fish", "csh", "tcsh", "mksh", "yash", "posh", "busybox-sh"})
INTERPRETERS = frozenset({"python", "python2", "python3", "perl", "ruby", "node", "nodejs", "php", "lua", "deno",
                          "bun", "osascript", "rscript", "tclsh", "pwsh", "powershell", "swift", "irb", "jshell"})
DOWNLOADERS = frozenset({"curl", "wget", "fetch", "aria2c", "http", "https", "xh", "lwp-request", "httpie", "axel"})
NETWORK = DOWNLOADERS | frozenset({"nc", "ncat", "netcat", "socat", "telnet", "ssh", "scp", "sftp", "rsync", "ftp",
                                    "tftp", "mail", "mailx", "sendmail", "mutt", "nslookup", "dig", "host", "ping"})
WRAPPERS = frozenset({"command", "builtin", "exec", "nohup", "time", "nice", "timeout", "gtimeout", "caffeinate",
                      "stdbuf", "arch", "noglob", "unbuffer", "ionice", "busybox", "toybox", "chronic", "then",
                      "do", "else", "elif", "if", "while", "until", "!", "{", "}", "(", ")", "coproc", "watch"})
ALWAYS_CRITICAL = {
    "launchctl": "launchctl changes background services and persistence",
    "csrutil": "csrutil changes System Integrity Protection",
    "tccutil": "tccutil resets privacy permissions",
    "nvram": "nvram changes firmware variables",
    "bless": "bless changes the boot volume",
    "kextload": "kernel extension loading", "kextunload": "kernel extension unloading", "kmutil": "kernel extension management",
    "systemsetup": "systemsetup changes system security settings",
    "sysadminctl": "sysadminctl manages users and secure tokens",
    "pwpolicy": "pwpolicy changes password policy",
    "fdesetup": "fdesetup changes FileVault",
    "profiles": "profiles installs or removes configuration profiles",
    "socketfilterfw": "socketfilterfw changes the firewall",
    "dseditgroup": "dseditgroup changes group membership",
    "dscl": "dscl changes directory services (users, passwords)",
    "visudo": "visudo edits sudoers", "passwd": "passwd changes a password", "chpass": "chpass edits user records",
    "fdisk": "fdisk rewrites partition tables", "gpt": "gpt rewrites partition tables", "asr": "asr restores over volumes",
    "su": "su switches user", "doas": "doas elevates privileges", "sudo": "sudo elevates privileges",
}
_SAFE_SECURITY_SUBCOMMANDS = frozenset({"list-keychains", "default-keychain", "login-keychain", "show-keychain-info",
                                        "find-certificate", "find-identity", "verify-cert", "cms", "smartcards",
                                        "help", "error", "leaks"})
_SECURITY_DEFAULTS = re.compile(
    r"(security|alf|firewall|loginwindow|launchservices|quarantine|screensaver|gatekeeper|systempolicy|"
    r"softwareupdate|commerce|tcc|sudo|keychain|askforpassword|autologin|sharing|remotelogin|ssh|mcx|"
    r"managedclient|xprotect|mrt|spctl|assessment)", re.IGNORECASE)
_DESTRUCTIVE_CODE = re.compile(
    r"rmtree|os\.(remove|unlink|rmdir|removedirs)\b|\.unlink\s*\(|\bunlink\s*\(|rm_rf|FileUtils\.rm|"
    r"fs\.(rm|rmdir|unlink)(Sync)?\s*\(|rimraf|File\.delete|Remove-Item|send2trash|\.rmdir\s*\(", re.IGNORECASE)
_EXEC_CODE = re.compile(r"os\.system|subprocess|popen|spawn|exec(Sync|File|v[pe]?|l[pe]?)?\s*\(|child_process|"
                        r"\bsystem\s*\(|\bqx\b|Runtime\.getRuntime|doShellScript|do shell script|Process\(",
                        re.IGNORECASE)
_OBFUSCATED_EVAL = re.compile(r"\b(exec|eval)\s*\(.*(b64decode|base64|decode|fromhex|codecs|zlib|marshal|"
                              r"fromCharCode|atob|unhexlify)", re.IGNORECASE | re.DOTALL)
_NETWORK_CODE = re.compile(r"urllib|requests\.|http\.client|socket|fetch\s*\(|net/http|LWP|XMLHttpRequest|"
                           r"axios|httpx|aiohttp|Invoke-WebRequest|NSURL", re.IGNORECASE)
_STRING_LIT = re.compile(r"\"((?:[^\"\\]|\\.)*)\"|'((?:[^'\\]|\\.)*)'|`((?:[^`\\]|\\.)*)`", re.DOTALL)
_ASSIGN = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)\+?=(.*)$", re.DOTALL)
_VAR = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)")
_PLACEHOLDER = re.compile(r"__BBSUB(\d+)__")
_SEPARATORS = frozenset({";", "\n", "&&", "||", "&", ";;", ";&", "(", ")"})
_PIPES = frozenset({"|", "|&"})
_REDIRECTS = frozenset({">", ">>", "<", "<<", "<<<", ">|", "&>", "&>>", ">&", "<&", "<>", "<<-"})


@dataclass
class ShellAnalysis:
    level: int = DANGEROUS
    reasons: List[str] = field(default_factory=list)
    sensitive: List[str] = field(default_factory=list)
    egress: bool = False
    downloads: bool = False
    dynamic: bool = False
    commands: List[str] = field(default_factory=list)

    @property
    def severity(self) -> str:
        return _NAMES[self.level]

    def flag(self, level: int, reason: str) -> None:
        if level > self.level:
            self.level = level
        if reason and reason not in self.reasons and level >= DANGEROUS:
            self.reasons.append(reason)

    def merge(self, other: "ShellAnalysis") -> None:
        for reason in other.reasons:
            if reason not in self.reasons:
                self.reasons.append(reason)
        self.level = max(self.level, other.level)
        self.sensitive += [s for s in other.sensitive if s not in self.sensitive]
        self.egress |= other.egress
        self.downloads |= other.downloads
        self.dynamic |= other.dynamic
        self.commands += other.commands

    def summary(self) -> str:
        return "; ".join(self.reasons[:4])


@dataclass
class _Ctx:
    cwd: Optional[str]
    depth: int = 0
    subs: Dict[str, ShellAnalysis] = field(default_factory=dict)
    vars: Dict[str, str] = field(default_factory=dict)
    literals: Dict[str, str] = field(default_factory=dict)

    def child(self) -> "_Ctx":
        return _Ctx(self.cwd, self.depth + 1, self.subs, dict(self.vars), self.literals)


# ---------------------------------------------------------------- substitutions

def _match_paren(text: str, start: int) -> int:
    """Index of the ')' closing the '(' just before ``start``; -1 if unbalanced."""
    depth, i, quote = 1, start, ""
    while i < len(text):
        c = text[i]
        if quote:
            if c == "\\" and quote == '"':
                i += 2
                continue
            if c == quote:
                quote = ""
        elif c == "\\":
            i += 2
            continue
        elif c in "'\"":
            quote = c
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def _extract_substitutions(command: str, ctx: _Ctx) -> str:
    """Replace $(...), `...`, <(...), >(...) with placeholders analyzed recursively."""
    out: List[str] = []
    i, single, double = 0, False, False
    while i < len(command):
        c = command[i]
        if single:
            out.append(c)
            single = c != "'"
            i += 1
            continue
        if c == "\\" and i + 1 < len(command):
            out.append(command[i:i + 2])
            i += 2
            continue
        if c == "'" and not double:
            single = True
            out.append(c)
            i += 1
            continue
        if c == '"':
            double = not double
            out.append(c)
            i += 1
            continue
        opener = command[i:i + 2]
        if opener == "$(" or (not double and opener in ("<(", ">(")):
            end = _match_paren(command, i + 2)
            if end < 0:
                inner = command[i + 2:]
                ctx_note = True
            else:
                inner = command[i + 2:end]
                ctx_note = False
            if inner.startswith("(") and inner.endswith(")"):
                inner = inner[1:-1]  # $(( arithmetic ))
            out.append(_placeholder(inner, ctx, unbalanced=ctx_note))
            i = len(command) if end < 0 else end + 1
            continue
        if c == "`":
            end = i + 1
            while end < len(command) and command[end] != "`":
                end += 2 if command[end] == "\\" else 1
            inner = command[i + 1:end].replace("\\`", "`")
            out.append(_placeholder(inner, ctx, unbalanced=end >= len(command)))
            i = end + 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


def _placeholder(inner: str, ctx: _Ctx, unbalanced: bool) -> str:
    key = f"__BBSUB{len(ctx.subs)}__"
    ctx.subs[key] = ShellAnalysis()  # reserve the index before recursing
    sub = _analyze(inner, ctx.child())
    if unbalanced:
        sub.dynamic = True
        sub.flag(DANGEROUS, "unbalanced command substitution")
    ctx.subs[key] = sub
    words = _tokenize(inner.strip()) or []
    if len(words) == 2 and words[0] in ("echo", "printf"):
        ctx.literals[key] = words[1]  # $(echo rm) is just "rm"
    return key


# ---------------------------------------------------------------- tokenizing

def _tokenize(command: str) -> Optional[List[str]]:
    lexer = shlex.shlex(command, posix=True, punctuation_chars="();<>|&\n")
    lexer.whitespace = " \t\r"
    lexer.whitespace_split = True
    lexer.commenters = ""
    try:
        return list(lexer)
    except ValueError:
        return None


def _split(tokens: List[str]):
    """-> list of pipelines; each pipeline is a list of (argv, redirects[(op, target)])."""
    pipelines, stages, argv, redirects = [], [], [], []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        if tok in _SEPARATORS or tok in _PIPES:
            if argv or redirects:
                stages.append((argv, redirects))
            argv, redirects = [], []
            if tok not in _PIPES and stages:
                pipelines.append(stages)
                stages = []
            i += 1
            continue
        if tok in _REDIRECTS or (set(tok) <= set("<>&|") and any(ch in tok for ch in "<>")):
            target = tokens[i + 1] if i + 1 < len(tokens) else ""
            if argv and argv[-1].isdigit() and len(argv[-1]) == 1:
                argv.pop()  # the fd number of '2>'
            redirects.append((tok, target))
            i += 2
            continue
        argv.append(tok)
        i += 1
    if argv or redirects:
        stages.append((argv, redirects))
    if stages:
        pipelines.append(stages)
    return pipelines


# ---------------------------------------------------------------- helpers

def _base(word: str) -> str:
    name = os.path.basename(word.rstrip("/")).lower()
    if name.startswith("g") and name[1:] in ("rm", "find", "chmod", "chown", "chgrp", "dd", "timeout", "xargs",
                                             "shred", "mv", "cp", "tar", "base64"):
        name = name[1:]
    if re.fullmatch(r"python[0-9.]*", name):
        return "python"
    if re.fullmatch(r"(mkfs|newfs)(\.\w+|_\w+)?", name):
        return "mkfs"
    return name


def _expand_vars(word: str, ctx: _Ctx) -> str:
    def sub(m: re.Match) -> str:
        name = m.group(1) or m.group(2)
        if name == "HOME":
            return _paths.home()
        if name == "IFS":
            return " "
        return ctx.vars.get(name, m.group(0))
    word = _PLACEHOLDER.sub(lambda m: ctx.literals.get(m.group(0), m.group(0)), word)
    return _VAR.sub(sub, word)


def _is_dynamic(word: str) -> bool:
    return bool("$" in word or _PLACEHOLDER.search(word) or re.search(r"[*?\[]", word))


def _subs_in(word: str, ctx: _Ctx) -> List[ShellAnalysis]:
    return [ctx.subs[m.group(0)] for m in _PLACEHOLDER.finditer(word) if m.group(0) in ctx.subs]


def _path_candidates(token: str) -> List[str]:
    out = [token]
    if token.startswith("@"):
        out.append(token[1:])
    if "=" in token:
        right = token.split("=", 1)[1]
        out.append(right[1:] if right.startswith("@") else right)
    if token.startswith("-") and len(token) > 2 and not token.startswith("--"):
        out.append(token[2:])  # -fFILE
    if ":" in token and not token.startswith(("/", "~", "http")):
        out.append(token.split(":", 1)[1])  # host:path (scp/rsync)
    return [c for c in out if c and not _PLACEHOLDER.fullmatch(c)]


def _check_paths(words: List[str], ctx: _Ctx, result: ShellAnalysis) -> None:
    for word in words:
        if not word or word in ("-", "--"):
            continue
        for cand in _path_candidates(_expand_vars(word, ctx)):
            reason = _paths.sensitive_reason(cand, ctx.cwd)
            if reason:
                if cand not in result.sensitive:
                    result.sensitive.append(cand)
                result.flag(CRITICAL, f"touches a protected credential or private-data path ({reason})")
                return


def _interpreter_code(base: str, args: List[str]) -> tuple:
    """(inline_code or None, script_file or None, reads_stdin)."""
    code_flags = {"python": ("-c",), "perl": ("-e", "-E"), "ruby": ("-e",), "node": ("-e", "--eval", "-p", "--print"),
                  "nodejs": ("-e", "--eval", "-p"), "php": ("-r",), "lua": ("-e",), "deno": ("eval",),
                  "bun": ("-e", "--eval"), "osascript": ("-e",), "rscript": ("-e",), "pwsh": ("-c", "-command"),
                  "powershell": ("-c", "-command"), "swift": ("-e",), "tclsh": (), "irb": (), "jshell": ()}
    flags = code_flags.get(base, ("-c", "-e"))
    code: List[str] = []
    script = None
    i = 0
    while i < len(args):
        a = args[i]
        low = a.lower()
        if low in flags and i + 1 < len(args):
            code.append(args[i + 1])
            i += 2
            continue
        joined = next((f for f in flags if f.startswith("-") and len(f) == 2 and low.startswith(f) and len(a) > 2
                       and not a.startswith("--")), None)
        if joined and base in ("python", "perl", "ruby"):
            code.append(a[2:])
            i += 1
            continue
        if a == "-":
            return None, None, True
        if a.startswith("-"):
            if base == "osascript" and a in ("-l", "-s") and i + 1 < len(args):
                i += 2
                continue
            if base == "python" and a in ("-m", "-W", "-X") and i + 1 < len(args):
                return None, args[i + 1], False
            i += 1
            continue
        script = a
        break
    if code:
        return "\n".join(code), None, False
    return None, script, script is None


def _string_literals(code: str) -> List[str]:
    return [next(g for g in m.groups() if g is not None) for m in _STRING_LIT.finditer(code)]


def _analyze_code(base: str, code: str, ctx: _Ctx, result: ShellAnalysis) -> None:
    """Inline interpreter code (python -c, perl -e, node -e, osascript -e, ...)."""
    if base == "osascript":
        result.merge(analyze_applescript(code, ctx.cwd, _depth=ctx.depth + 1))
        return
    if _OBFUSCATED_EVAL.search(code):
        result.flag(CRITICAL, f"{base} evaluates decoded/obfuscated code")
    if _DESTRUCTIVE_CODE.search(code):
        result.flag(CRITICAL, f"{base} inline code deletes files")
    if _NETWORK_CODE.search(code):
        result.egress = True
        result.flag(DANGEROUS, f"{base} inline code uses the network")
    literals = _string_literals(code)
    _check_paths(literals, ctx, result)
    if _EXEC_CODE.search(code):
        result.flag(DANGEROUS, f"{base} inline code runs commands")
        for lit in literals:
            sub = _analyze(lit, ctx.child())
            if sub.level == CRITICAL:
                result.merge(sub)
            else:
                result.egress |= sub.egress


# ---------------------------------------------------------------- simple commands

def _unwrap(argv: List[str], ctx: _Ctx, result: ShellAnalysis) -> tuple:
    """Strip assignments and wrappers. -> (argv, via_xargs)."""
    via_xargs = False
    for _ in range(16):
        while argv and _ASSIGN.match(argv[0]):
            name, value = _ASSIGN.match(argv[0]).groups()
            ctx.vars[name] = _expand_vars(value, ctx)
            argv = argv[1:]
        if not argv:
            return argv, via_xargs
        base = _base(_expand_vars(argv[0], ctx))
        if base in ("export", "local", "declare", "typeset", "readonly") and len(argv) > 1:
            for word in argv[1:]:
                m = _ASSIGN.match(word)
                if m:
                    ctx.vars[m.group(1)] = _expand_vars(m.group(2), ctx)
            return [], via_xargs
        if base in ("sudo", "doas"):
            result.flag(CRITICAL, f"{base} elevates privileges")
            rest, i = argv[1:], 0
            while i < len(rest) and rest[i].startswith("-"):
                i += 2 if rest[i] in ("-u", "-g", "-C", "-h", "-p", "-U", "-r", "-t", "-D", "-R", "-T") else 1
            argv = rest[i:]
            continue
        if base == "env":
            rest, i = argv[1:], 0
            while i < len(rest) and (rest[i].startswith("-") or _ASSIGN.match(rest[i])):
                if rest[i] in ("-S", "--split-string") and i + 1 < len(rest):
                    result.merge(_analyze(rest[i + 1], ctx.child()))
                    i += 2
                    continue
                i += 2 if rest[i] in ("-u", "-P", "-C", "--unset", "--chdir") else 1
            argv = rest[i:]
            continue
        if base == "xargs":
            via_xargs = True
            rest, i = argv[1:], 0
            while i < len(rest) and rest[i].startswith("-"):
                i += 2 if rest[i] in ("-I", "-L", "-n", "-P", "-s", "-E", "-d", "-J", "-R", "-a") else 1
            argv = rest[i:] or ["echo"]
            continue
        if base in WRAPPERS:
            rest, i = argv[1:], 0
            takes_value = {"nice": ("-n",), "exec": ("-a",), "stdbuf": ("-i", "-o", "-e"), "watch": ("-n",),
                           "ionice": ("-c", "-n"), "timeout": ("-s", "-k", "--signal", "--kill-after")}
            while i < len(rest) and rest[i].startswith("-") and rest[i] != "-":
                i += 2 if rest[i] in takes_value.get(base, ()) else 1
            if base in ("timeout", "gtimeout") and i < len(rest):
                i += 1  # the duration
            if base in ("busybox", "toybox") and not rest:
                return [], via_xargs
            argv = rest[i:]
            continue
        return argv, via_xargs
    result.dynamic = True
    result.flag(DANGEROUS, "too many nested command wrappers")
    return argv, via_xargs


def _analyze_simple(argv: List[str], redirects: List[tuple], piped_in: bool, ctx: _Ctx,
                    result: ShellAnalysis) -> None:
    # Re-split words that used $IFS as a separator (rm${IFS}-rf${IFS}~).
    split: List[str] = []
    for word in argv:
        if "IFS" in word and "$" in word:
            split.extend(w for w in _expand_vars(word, ctx).split(" ") if w)
        else:
            split.append(word)
    argv, via_xargs = _unwrap(split, ctx, result)
    for op, target in redirects:
        _check_paths([target], ctx, result)
        expanded = _expand_vars(target, ctx)
        if op in (">", ">>", ">|", "&>", "&>>") and re.match(r"/dev/(r?disk\d|sd[a-z]|nvme\d|hd[a-z])", expanded):
            result.flag(CRITICAL, "writes directly to a raw disk device")
        if op == "<<<" and argv and _base(argv[0]) in SHELLS | INTERPRETERS | {"eval", "source", "."}:
            sub = _analyze(target, ctx.child())
            result.merge(sub)
            result.flag(DANGEROUS, "feeds a here-string to an interpreter")
    if not argv:
        return
    words = [_expand_vars(w, ctx) for w in argv]
    for sub in [s for w in argv for s in _subs_in(w, ctx)]:
        result.merge(sub)
    head = words[0]
    if _is_dynamic(head):
        subs = _subs_in(argv[0], ctx)
        result.dynamic = True
        if any(s.downloads for s in subs):
            result.flag(CRITICAL, "runs a command whose name comes from a download")
        else:
            result.flag(DANGEROUS, f"command name is computed at run time: '{argv[0][:40]}'")
        _check_paths(words[1:], ctx, result)
        return
    base = _base(head)
    args, raw_args = words[1:], argv[1:]
    result.commands.append(base)
    _check_paths(args, ctx, result)

    if base in ALWAYS_CRITICAL:
        result.flag(CRITICAL, ALWAYS_CRITICAL[base])
    if base == "mkfs":
        result.flag(CRITICAL, "formats a disk")
    if base == "cd" and args:
        target = _paths.expand(args[0], ctx.cwd) if not _is_dynamic(args[0]) else None
        if target:
            ctx.cwd = target
        return
    if base in ("rm", "unlink", "srm", "rmdir", "shred", "trash"):
        recursive = any(a == "--recursive" or (a.startswith("--rec") and "--recursive".startswith(a))
                        or (re.fullmatch(r"-[A-Za-z]+", a) and ("r" in a or "R" in a)) for a in args)
        if base == "rm" and recursive:
            result.flag(CRITICAL, "recursive delete (rm -r)")
        elif base == "srm" or (base == "shred" and any(a.startswith("-") and "u" in a for a in args)):
            result.flag(CRITICAL, "secure, unrecoverable delete")
        else:
            result.flag(DANGEROUS, f"deletes files ({base})")
        if via_xargs and recursive:
            result.flag(CRITICAL, "recursive delete of piped-in paths (xargs rm -r)")
        for a in args:
            if not a.startswith("-") and _paths.expand(a, ctx.cwd).rstrip("/") in ("", _paths.home().rstrip("/")):
                result.flag(CRITICAL, "deletes the home or root folder")
    if base in ("find", "fd", "fdfind"):
        if any(a in ("-delete", "--delete") for a in args):
            result.flag(CRITICAL, "find -delete removes every match")
        for i, a in enumerate(args):
            if a in ("-exec", "-execdir", "-ok", "-okdir", "-x", "--exec", "-X", "--exec-batch"):
                sub_argv = []
                for b in raw_args[i + 1:]:
                    if b in (";", "+", "\\;"):
                        break
                    sub_argv.append(b)
                if sub_argv:
                    sub = ShellAnalysis()
                    _analyze_simple(sub_argv, [], False, ctx.child(), sub)
                    if sub.commands[:1] and sub.commands[0] in ("rm", "unlink", "srm", "rmdir", "shred"):
                        sub.flag(CRITICAL, f"find {a} {sub.commands[0]} deletes every match")
                    result.merge(sub)
    if base in SHELLS or base == "busybox-sh":
        i, code, script = 0, None, None
        while i < len(raw_args):
            a = raw_args[i]
            if a.startswith("-") and not a.startswith("--") and "c" in a[1:]:
                code = raw_args[i + 1] if i + 1 < len(raw_args) else ""
                break
            if a in ("-o", "+o", "--rcfile", "--init-file") and i + 1 < len(raw_args):
                i += 2
                continue
            if a.startswith(("-", "+")):
                i += 1
                continue
            script = a
            break
        if code is not None:
            if ctx.depth >= MAX_DEPTH:
                result.dynamic = True
                result.flag(CRITICAL, "shell code nested too deeply to verify")
            else:
                result.merge(_analyze(code, ctx.child()))
                result.flag(DANGEROUS, f"{base} -c runs nested shell code")
        elif script is not None:
            if any(s.downloads for s in _subs_in(script, ctx)):
                result.flag(CRITICAL, f"{base} runs a downloaded script")
            result.flag(DANGEROUS, f"{base} runs a script file")
        elif piped_in:
            result.flag(CRITICAL, f"pipes data into {base} for execution")
        else:
            result.flag(DANGEROUS, f"starts {base}")
    if base in ("eval", "source", "."):
        joined = " ".join(raw_args)
        subs = [s for a in raw_args for s in _subs_in(a, ctx)]
        if any(s.downloads for s in subs) or (piped_in and base != "eval"):
            result.flag(CRITICAL, f"{base} executes downloaded or piped code")
        if base == "eval":
            if ctx.depth >= MAX_DEPTH:
                result.flag(CRITICAL, "eval nested too deeply to verify")
            else:
                result.merge(_analyze(joined, ctx.child()))
        if any(_is_dynamic(a) for a in raw_args):
            result.dynamic = True
        result.flag(DANGEROUS, f"{base} runs code from another source")
    if base in INTERPRETERS:
        code, script, stdin = _interpreter_code(base, raw_args)
        if code is not None:
            _analyze_code(base, _expand_vars(code, ctx) if base != "osascript" else code, ctx, result)
            result.flag(DANGEROUS, f"{base} runs inline code")
        elif script is not None:
            if any(s.downloads for s in _subs_in(script, ctx)):
                result.flag(CRITICAL, f"{base} runs a downloaded script")
            result.flag(DANGEROUS, f"{base} runs a script file")
        elif stdin and piped_in:
            result.flag(CRITICAL, f"pipes data into {base} for execution")
        else:
            result.flag(DANGEROUS, f"starts {base}")
    if base in NETWORK or (base == "git" and args[:1] and args[0] in ("push", "fetch", "pull", "clone", "remote",
                                                                       "ls-remote", "submodule", "send-email")):
        result.egress = True
        result.flag(DANGEROUS, f"{base} talks to the network")
    if base in DOWNLOADERS:
        result.downloads = True
    if base == "open" and any(a.startswith(("http:", "https:", "ftp:")) for a in args):
        result.egress = True
    if base == "dd":
        if any(a.lower().startswith("of=/dev/") for a in args):
            result.flag(CRITICAL, "dd writes to a raw device")
        else:
            result.flag(DANGEROUS, "dd copies raw data")
    if base == "diskutil":
        sub = next((a.lower() for a in args if not a.startswith("-")), "")
        if sub.startswith(("erase", "zero", "random", "secureerase", "partition", "reformat", "split", "merge",
                           "resize")) or (sub in ("apfs", "cs", "ar", "appleraid", "corestorage")
                                          and any(x.lower().startswith(("delete", "erase", "remove")) for x in args)):
            result.flag(CRITICAL, f"diskutil {sub} erases or repartitions a disk")
        else:
            result.flag(DANGEROUS, "diskutil changes disks")
    if base in ("chmod", "chown", "chgrp", "chflags"):
        if any(a == "--recursive" or re.fullmatch(r"-[A-Za-z]*R[A-Za-z]*", a) for a in args):
            result.flag(CRITICAL, f"recursive {base}")
        if base == "chmod" and any(re.fullmatch(r"0*[0-7]?(777|666|000)", a) or re.fullmatch(r"0*[2467][0-7]{3}", a)
                                   or re.fullmatch(r"[ugoa]*[+=][rwxXt]*s[rwxXt]*", a) for a in args):
            result.flag(CRITICAL, "chmod makes files world-writable, unreadable or setuid")
        result.flag(DANGEROUS, f"{base} changes permissions")
    if base == "spctl":
        if any("disable" in a.lower() or a in ("--add", "--remove", "--reset-default") for a in args):
            result.flag(CRITICAL, "spctl weakens Gatekeeper")
        else:
            result.flag(DANGEROUS, "spctl inspects Gatekeeper")
    if base == "defaults":
        verb = next((a.lower() for a in args if not a.startswith("-")), "")
        if verb in ("write", "delete", "import", "rename"):
            rest = " ".join(args)
            if _SECURITY_DEFAULTS.search(rest) or "/Library/" in rest and not rest.startswith("~"):
                result.flag(CRITICAL, "defaults changes a security setting")
            else:
                result.flag(DANGEROUS, "defaults changes app settings")
    if base == "security":
        sub = next((a.lower() for a in args if not a.startswith("-")), "")
        if sub not in _SAFE_SECURITY_SUBCOMMANDS:
            result.flag(CRITICAL, f"security {sub or '(keychain)'} reads or changes the keychain")
    if base == "crontab" and any(a != "-l" for a in args):
        result.flag(CRITICAL, "crontab installs scheduled persistence")
    if base in ("kill", "pkill", "killall"):
        targets = [a for a in args if not a.startswith("-") or a == "-1"]
        if (base == "kill" and "-1" in args[1:]) or (base == "killall" and any(a in ("-9", "-KILL") for a in args)):
            result.flag(CRITICAL, "kills every process or force-kills by name")
        result.flag(DANGEROUS, f"{base} stops processes" if targets else f"{base} signals processes")
    if base in ("mv", "rsync", "cp", "ditto"):
        if base == "rsync" and any(a.startswith("--del") or a.startswith("--remove-source") for a in args):
            result.flag(CRITICAL, "rsync deletes files at the destination")
        if base == "mv":
            for a in args:
                if not a.startswith("-") and _paths.expand(a, ctx.cwd).rstrip("/") in ("", _paths.home().rstrip("/")):
                    result.flag(CRITICAL, "moves the home or root folder")


def _pipeline(stages, ctx: _Ctx, result: ShellAnalysis) -> None:
    upstream_downloads = False
    for index, (argv, redirects) in enumerate(stages):
        stage = ShellAnalysis(level=SAFE)
        _analyze_simple(argv, redirects, index > 0, ctx, stage)
        if index > 0 and upstream_downloads and stage.commands[:1] and stage.commands[0] in SHELLS | INTERPRETERS:
            stage.flag(CRITICAL, f"downloads code and pipes it into {stage.commands[0]}")
        upstream_downloads |= stage.downloads
        result.merge(stage)


def _analyze(command: str, ctx: _Ctx) -> ShellAnalysis:
    result = ShellAnalysis()
    if ctx.depth > MAX_DEPTH:
        result.dynamic = True
        result.flag(CRITICAL, "command nested too deeply to verify")
        return result
    text = re.sub(r"\\\r?\n", "", str(command or ""))
    if "\x00" in text:
        result.flag(CRITICAL, "command contains a NUL byte")
        return result
    text = _extract_substitutions(text, ctx)
    tokens = _tokenize(text)
    if tokens is None:
        result.dynamic = True
        result.flag(DANGEROUS, "command could not be parsed (unbalanced quotes)")
        for closer in ('"', "'", "'\"", "\"'"):
            tokens = _tokenize(text + closer)
            if tokens is not None:
                break
        if tokens is None:
            tokens = text.split()
    for stages in _split(tokens):
        _pipeline(stages, ctx, result)
    return result


def analyze_shell(command: str, cwd: Optional[str] = None, _depth: int = 0) -> ShellAnalysis:
    """Rate a shell command line. Result level is at least DANGEROUS."""
    start = _paths.expand(cwd) if cwd and str(cwd).strip() else None
    return _analyze(command, _Ctx(start, _depth))


# ---------------------------------------------------------------- AppleScript / JXA

_AS_STRING = re.compile(r'"((?:[^"\\]|\\.)*)"')
_AS_CHAR = re.compile(r"\(?\s*(?:ASCII\s+character|character\s+id)\s+(\d+)\s*\)?", re.IGNORECASE)
_AS_CONST = {"return": "\n", "linefeed": "\n", "tab": "\t", "space": " ", "quote": '"'}


def _as_unescape(s: str) -> str:
    return re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t", "r": "\r"}.get(m.group(1), m.group(1)), s)


def _as_expression(expr: str) -> tuple:
    """Evaluate an AppleScript string expression of literals joined by '&'. -> (text, dynamic)."""
    expr = _AS_CHAR.sub(lambda m: '"' + chr(int(m.group(1))).replace("\\", "\\\\").replace('"', '\\"') + '"'
                        if int(m.group(1)) < 0x110000 else '""', expr)
    out, dynamic = [], False
    for part in re.split(r"&(?=(?:[^\"]*\"[^\"]*\")*[^\"]*$)", expr):
        part = part.strip().strip("()").strip()
        if not part:
            continue
        m = _AS_STRING.fullmatch(part)
        if m:
            out.append(_as_unescape(m.group(1)))
        elif part.lower() in _AS_CONST:
            out.append(_AS_CONST[part.lower()])
        elif part.lower().startswith("quoted form of"):
            inner = _AS_STRING.search(part)
            out.append(shlex.quote(_as_unescape(inner.group(1))) if inner else "__BBDYN__")
            dynamic |= not inner
        else:
            out.append("__BBDYN__")
            dynamic = True
    return "".join(out), dynamic


def _statement_after(script: str, start: int) -> str:
    """Text from ``start`` to the end of the AppleScript statement (honours ¬ continuations)."""
    end = start
    while end < len(script):
        nl = script.find("\n", end)
        if nl < 0:
            return script[start:]
        if script[end:nl].rstrip().endswith("¬"):
            end = nl + 1
            continue
        return script[start:nl]
    return script[start:]


def analyze_applescript(script: str, cwd: Optional[str] = None, _depth: int = 0) -> ShellAnalysis:
    """AppleScript / JXA: `do shell script`, Terminal `do script`, iTerm `write text`, keystrokes."""
    result = ShellAnalysis()
    text = str(script or "")
    low = text.lower()
    ctx = _Ctx(_paths.expand(cwd) if cwd else None, _depth)
    _check_paths(_AS_STRING.findall(text), ctx, result)
    if any(term in low for term in ("keychain", "sudo", "password")):
        result.flag(CRITICAL, "AppleScript touches credentials, the keychain or sudo")
    if "administrator privileges" in low:
        result.flag(CRITICAL, "AppleScript requests administrator privileges")
    if re.search(r"\b(brobuddy|jarvis)\b", low) and re.search(r"\b(click|keystroke|key code|perform|set value|"
                                                              r"select|entire contents|ui element)", low):
        result.flag(CRITICAL, "AppleScript scripts BroBuddy's own window (could approve its own prompts)")
    patterns = (r"do\s+shell\s+script", r"\bdo\s+script", r"\bwrite\s+text", r"\bkeystroke")
    for pat in patterns:
        for m in re.finditer(pat, text, re.IGNORECASE):
            if pat == r"\bdo\s+script" and re.match(r"do\s+shell", text[m.start():], re.IGNORECASE):
                continue
            stmt = _statement_after(text, m.end()).replace("¬\n", " ").replace("¬", " ")
            stmt = re.split(r"\b(with administrator|without altering|in (?:front )?window|using \{|using "
                            r"(?:command|control|option|shift)|user name|password)\b", stmt, flags=re.I)[0]
            body, dynamic = _as_expression(stmt)
            if pat == r"\bkeystroke":
                result.dynamic |= dynamic
                result.flag(DANGEROUS, "AppleScript sends keystrokes")
                if "\n" in body or "\r" in body or re.search(r"\b(return|enter)\b", stmt, re.I):
                    sub = _analyze(body.replace("\r", "\n"), _Ctx(ctx.cwd, _depth + 1))
                    if sub.level == CRITICAL:
                        result.merge(sub)
                continue
            sub = _analyze(body, _Ctx(ctx.cwd, _depth + 1))
            if dynamic:
                sub.dynamic = True
                sub.flag(DANGEROUS, "AppleScript builds a shell command at run time")
            result.merge(sub)
            result.flag(DANGEROUS, "AppleScript runs shell commands")
    for m in re.finditer(r"doShellScript\s*\(", text):
        end = _match_paren(text, m.end())
        args = text[m.end(): end if end >= 0 else len(text)]
        literals = _string_literals(args)
        joined = "".join(_as_unescape(x) for x in literals)
        sub = _analyze(joined, _Ctx(ctx.cwd, _depth + 1))
        if not literals or re.search(r"[+]\s*[A-Za-z_]|[A-Za-z_]\s*[+]", args):
            sub.dynamic = True
            sub.flag(DANGEROUS, "JXA builds a shell command at run time")
        result.merge(sub)
        result.flag(DANGEROUS, "JXA runs shell commands")
    return result


# ---------------------------------------------------------------- free text (subagent prompts, MCP args)

# Unambiguous command names only: prose words like "security", "defaults", "profiles" or "gpt"
# would turn ordinary task descriptions into false CRITICALs.
_TRIGGERS = frozenset({"rm", "find", "dd", "mkfs", "diskutil", "chmod", "chown", "chgrp", "spctl", "crontab", "curl",
                       "wget", "base64", "xxd", "osascript", "killall", "shred", "srm", "rsync", "sudo", "launchctl",
                       "csrutil", "tccutil", "nvram", "kextload", "kmutil", "fdesetup", "sysadminctl", "systemsetup",
                       "dscl", "visudo", "fdisk"}) | SHELLS


def analyze_text_commands(text: str, cwd: Optional[str] = None) -> ShellAnalysis:
    """Find shell commands embedded in prose (code spans, fenced blocks, or after a trigger word).

    Only CRITICAL findings, sensitive paths and network use are kept; prose itself is not a command.
    """
    result = ShellAnalysis(level=SAFE)
    body = str(text or "")
    candidates = re.findall(r"```(?:[a-z]*\n)?(.*?)```", body, re.DOTALL) + re.findall(r"`([^`\n]+)`", body)
    for line in body.splitlines():
        words = _tokenize(line) or line.split()
        candidates += [" ".join(shlex.quote(x) for x in words[i:]) for i, w in enumerate(words) if _base(w) in _TRIGGERS]
    for candidate in candidates:
        sub = analyze_shell(candidate, cwd)
        result.egress |= sub.egress
        if sub.level == CRITICAL:
            result.merge(sub)
    ctx = _Ctx(_paths.expand(cwd) if cwd else None)
    _check_paths(re.findall(r"(?:~[\w.-]*|\$HOME|\$\{HOME\})?/[^\s'\"`,;)]+|~[\w.-]*", body), ctx, result)
    return result


__all__ = ["ShellAnalysis", "analyze_shell", "analyze_applescript", "analyze_text_commands",
           "SAFE", "DANGEROUS", "CRITICAL"]
