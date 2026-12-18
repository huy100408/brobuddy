"""
Security policies and sensitivity evaluation rules for BroBuddy Core.

Every tool call is rated SAFE, DANGEROUS or CRITICAL. CRITICAL actions and actions marked
``requires_human`` are never auto-approved (not by Turbo, not by auto-approve). Shell-capable
tools (execute_shell, run_terminal_command, run_background_task, run_applescript / osascript,
dispatch_subagent, call_mcp_tool) all go through the same shlex-based analyzer
(``security/shell_analysis.py``); every path-like argument of every tool is checked against the
protected-path set (``security/paths.py``). Detection is heuristic: a novel obfuscation may be
rated DANGEROUS, and anything the analyzer cannot read is DANGEROUS + requires_human, never SAFE.
"""

from __future__ import annotations

import dataclasses
import enum
import os
import re
from dataclasses import dataclass
from typing import Any, Dict, List, Optional

from brobuddy_core.security import frontmost as _frontmost
from brobuddy_core.security import keys as _keys
from brobuddy_core.security import paths as _paths
from brobuddy_core.security import search_field as _search_field
from brobuddy_core.security import sensitive as _sensitive
from brobuddy_core.security.shell_analysis import (
    CRITICAL as _CRIT,
    analyze_applescript,
    analyze_shell,
    analyze_text_commands,
)


class ActionSeverity(str, enum.Enum):
    SAFE = "SAFE"
    DANGEROUS = "DANGEROUS"
    CRITICAL = "CRITICAL"


@dataclass
class PolicyEvaluation:
    severity: ActionSeverity
    is_sensitive: bool
    reason: str
    requires_masked_input: bool = False
    risk_category: str = "general"
    requires_human: bool = False  # never auto-approved, whatever Turbo / auto-approve say
    sensitive_read: bool = False  # touches a protected credential or private-data path
    egress: bool = False  # can send data off this Mac
    untrusted_source: bool = False  # its output is untrusted content (taints the run)
    blocked: bool = False  # refused outright; no approval is offered
    frontmost: Optional[str] = None  # keystroke tools: bundle id that had focus when evaluated
    click_level: int = 0  # click tools: worst class of the control this evaluation covers (0 none, 1 irreversible, 2 money/sensitive)


SHELL_TOOLS = frozenset({"execute_shell", "run_bash", "shell", "run_terminal_command", "run_background_task"})
APPLESCRIPT_TOOLS = frozenset({"run_applescript", "osascript"})
CODE_EXEC_TOOLS = SHELL_TOOLS | APPLESCRIPT_TOOLS | frozenset({"dispatch_subagent", "call_mcp_tool", "set_do_not_disturb"})
KEYSTROKE_TOOLS = frozenset({"type_text", "keyboard_input", "type", "press_key", "hotkey", "key_chord"})
TEXT_TYPING_TOOLS = frozenset({"type_text", "keyboard_input", "type"})
# Tools that really click or drag. The gatekeeper resolves the on-screen control under them and
# hands it to the policy as context["click_target"].
CLICK_TOOLS = frozenset({"click_element", "click_point", "mouse_click", "click", "drag", "mouse_drag"})
# Coordinate-based: the model's words say nothing about what sits under the point.
COORDINATE_CLICK_TOOLS = CLICK_TOOLS - {"click_element"}
# Reserved argument the gatekeeper sets on approved click calls: the worst control class the approval
# covered. The tool re-checks the control right before clicking and refuses when it got worse.
CLICK_GATE_ARG = "_click_gate"
# Tools that can send model-controlled data off the machine.
NETWORK_EGRESS_TOOLS = CODE_EXEC_TOOLS | frozenset({
    "web_fetch", "web_search", "web_interact", "open_url", "open_browser_tab", "open_browser_tab_in",
    "preview_website", "public_api", "composio_execute", "composio_connect", "composio_search_tools",
    "launch_omniroute", "http_request", "send_email", "webhook",
})
# Tools whose output is untrusted third-party content (web pages, mail, screen/AX text, MCP, subagents).
UNTRUSTED_SOURCE_TOOLS = frozenset({
    "web_fetch", "web_search", "web_interact", "list_browser_tabs", "composio_execute", "composio_search_tools",
    "call_mcp_tool", "list_mcp_tools", "take_screenshot", "point_at_element", "click_element", "list_windows",
    "read_background_task", "read_claude_conversation", "get_calendar_events", "dispatch_subagent", "public_api",
    "read_document",
    "find_pictures", "preview_youtube", "read_image",
})
_READ_TOOLS = frozenset({"read_image", "read_file", "list_directory", "search_files", "grep_files", "find_files",
                         "read_document"})
_DOWNLOAD_DIRS = ("Downloads",)
_MCP_CODE_KEYS = frozenset({"command", "cmd", "script", "code", "shell", "bash", "sh", "commandline", "args"})
_SHELLISH_NAME = re.compile(r"exec|shell|run|command|bash|terminal|script|eval|spawn|process", re.IGNORECASE)

# Destructive shell command patterns
DESTRUCTIVE_COMMAND_PATTERNS: List[re.Pattern] = [
    re.compile(r"\brm\s+-[a-zA-Z]*r[a-zA-Z]*f?\b", re.IGNORECASE),  # rm -rf, rm -r
    re.compile(r"\bsudo\b", re.IGNORECASE),                         # sudo elevation
    re.compile(r"\bmkfs\b", re.IGNORECASE),                         # disk formatting
    re.compile(r"\bdd\s+if=", re.IGNORECASE),                       # raw disk writing
    re.compile(r"\bchmod\s+(-R\s+)?(777|000)\b", re.IGNORECASE),   # permissive/destructive chmod
    re.compile(r"\bchown\s+-R\b", re.IGNORECASE),                   # recursive chown
    re.compile(r"\bkillall\s+-9\b", re.IGNORECASE),                 # aggressive process killing
    re.compile(r"\b(curl|wget)\s+[^|]+\|\s*(sh|bash|zsh)\b", re.IGNORECASE),  # curl | bash execution
    # Writing to a raw disk device. /dev/null (discarding output) is harmless and not listed.
    re.compile(r">\s*/dev/(sd[a-z]|r?disk[0-9]|nvme[0-9])", re.IGNORECASE),  # raw device redirection
    # Windows (PowerShell / cmd)
    re.compile(r"\b(Remove-Item|rm|del|erase|rd|rmdir|ri)\b[^|;\n]*(-Recurse|-r\b|/s\b)", re.IGNORECASE),
    re.compile(r"\bformat(\.com)?\s+[a-z]:|\b(diskpart|Format-Volume|Clear-Disk|Remove-Partition)\b", re.IGNORECASE),
    re.compile(r"\b(Stop-Process|taskkill)\b[^|;\n]*(-Force|/f\b)", re.IGNORECASE),
    re.compile(r"\breg(\.exe)?\s+(delete|add)\b|\b(Remove-ItemProperty|Set-ItemProperty)\b[^|;\n]*HK(LM|CU)", re.IGNORECASE),
    re.compile(r"\b(iwr|irm|curl|wget|Invoke-WebRequest|Invoke-RestMethod)\b[^|]*\|\s*(iex|Invoke-Expression)\b", re.IGNORECASE),
    re.compile(r"\b(Start-Process\b[^|;\n]*-Verb\s+RunAs|runas\s|Set-ExecutionPolicy|bcdedit|vssadmin|cipher\s+/w)", re.IGNORECASE),
]

# Sensitive file name patterns (legacy list, extended in security/paths.py).
SENSITIVE_FILE_PATTERNS: List[re.Pattern] = _paths.SENSITIVE_NAME_PATTERNS

# Sensitive text keywords or field targets
SENSITIVE_TEXT_PATTERNS: List[re.Pattern] = [
    re.compile(r"(password|passwd|pwd|secret|api_key|token|bearer|private_key|credential)", re.IGNORECASE),
    re.compile(r"(cvv|cvc|credit_card|card_number|expiration|exp_date)", re.IGNORECASE),
    re.compile(r"(2fa|otp|passcode|one-time\s*password|security\s*code)", re.IGNORECASE),
    re.compile(r"(bank|routing_number|ssn|social\s*security)", re.IGNORECASE),
]


class SecurityPolicy:
    """Evaluates actions against security rules to enforce Human-in-the-Loop protection."""

    def __init__(self, strict_mode: bool = True, auto_approve_reads: bool = True) -> None:
        self.strict_mode = strict_mode
        self.auto_approve_reads = auto_approve_reads

    def evaluate(self, tool_name: str, args: Dict[str, Any],
                 context: Optional[Dict[str, Any]] = None) -> PolicyEvaluation:
        """Rate a tool call. ``context`` may carry {"frontmost": bundle id} for keystroke tools."""
        args = args if isinstance(args, dict) else {}
        evaluation = self._evaluate_tool(tool_name, args, context or {})
        hit = _paths.first_sensitive(args)
        if hit and not evaluation.sensitive_read:
            evaluation = _critical(
                evaluation,
                f"Attempting to access a protected credential or private-data location ({hit[1]}): '{hit[0]}'",
                "credential_read" if tool_name in _READ_TOOLS else "credential_access",
            )
            evaluation.sensitive_read = True
        if args.get("macro_action"):
            # Replay can compose ordinary clicks and keys into destructive actions. The
            # marker only tightens normal policy; never trust a pack's display risk hint.
            evaluation.requires_human = True
            evaluation.egress = True
            if evaluation.severity == ActionSeverity.SAFE:
                evaluation.severity = ActionSeverity.DANGEROUS
                evaluation.reason = "Review this macro step and its destination before execution"
        evaluation.egress = evaluation.egress or tool_name in NETWORK_EGRESS_TOOLS
        evaluation.untrusted_source = (evaluation.untrusted_source or tool_name in UNTRUSTED_SOURCE_TOOLS
                                       or (tool_name in _READ_TOOLS and _is_download(args)))
        return evaluation

    def _evaluate_tool(self, tool_name: str, args: Dict[str, Any], context: Dict[str, Any]) -> PolicyEvaluation:
        if tool_name in ("install_pack", "start_macro_recording"):
            return PolicyEvaluation(ActionSeverity.CRITICAL, True,
                                    "Review untrusted community pack" if tool_name == "install_pack" else
                                    "Watch accessibility actions and classify non-secret typing for up to five minutes",
                                    requires_human=True, risk_category="macros", egress=tool_name == "install_pack",
                                    untrusted_source=True)
        if tool_name == "run_macro":
            return PolicyEvaluation(ActionSeverity.DANGEROUS, False, "Run a macro with separate step approvals",
                                    requires_human=True, risk_category="macros", untrusted_source=True)
        if tool_name in ("stop_macro_recording", "list_macros"):
            return PolicyEvaluation(ActionSeverity.SAFE, False, "Stop recording or inspect macro metadata",
                                    untrusted_source=True)
        if tool_name == "get_battery_status" or (tool_name == "control_volume" and args.get("action", "get") == "get"):
            return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, reason="Read-only local system information")
        if tool_name == "set_do_not_disturb":
            return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False,
                                    reason="Run your BroBuddy DND On/Off shortcut. Review its actions before approving.",
                                    requires_human=True, risk_category="state_change")
        if tool_name in ("control_volume", "adjust_brightness", "sleep_display", "snap_window"):
            return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False,
                                    reason="Changing laptop audio or display settings", risk_category="state_change")

        # 1. Shell execution (one analyzer for every shell-capable tool)
        if tool_name in SHELL_TOOLS:
            return self._evaluate_shell(tool_name, str(args.get("command", "")), args.get("cwd"))
        if tool_name in APPLESCRIPT_TOOLS:
            return self._evaluate_applescript(str(args.get("script", "")))
        if tool_name == "dispatch_subagent":
            return self._evaluate_subagent(args)
        if tool_name == "call_mcp_tool":
            return self._evaluate_mcp(args)
        if tool_name in KEYSTROKE_TOOLS:
            return self._evaluate_keystrokes(tool_name, args, context)

        # 2. File System Write / Edit / Delete Tools
        if tool_name in ("write_file", "edit_file", "delete_file", "replace_file"):
            path = str(args.get("path", "")).strip()
            reason = _paths.sensitive_reason(path) if path else None
            if reason:
                evaluation = PolicyEvaluation(
                    severity=ActionSeverity.CRITICAL,
                    is_sensitive=True,
                    reason=f"Attempting to modify protected credential or system file ({reason}): '{path}'",
                    risk_category="credential_modification",
                    sensitive_read=True,
                )
                return evaluation
            content = str(args.get("content", "")) + str(args.get("new_string", ""))
            for pattern in SENSITIVE_TEXT_PATTERNS:
                if pattern.search(content):
                    return PolicyEvaluation(
                        severity=ActionSeverity.CRITICAL,
                        is_sensitive=True,
                        reason="File content contains sensitive credential, secret, or key patterns",
                        requires_masked_input=True,
                        risk_category="credential_leak",
                    )
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS,
                is_sensitive=False,
                reason=f"Modifying file on disk: '{path}'",
                risk_category="filesystem_write",
            )

        # 3. File System Read Tools (every path-like argument is checked in evaluate())
        if tool_name in ("read_file", "read_image", "list_directory", "search_files", "grep_files"):
            target = str(args.get("path") or args.get("directory") or "").strip()
            if self.auto_approve_reads:
                return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, reason="Read-only operation")
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS,
                is_sensitive=False,
                reason=f"Inspecting file: '{target}'",
                risk_category="filesystem_read",
            )

        # 5. Mouse Interaction Tools (Clicks, Drags, Moves, Scrolls)
        if tool_name in CLICK_TOOLS:
            return self._evaluate_click(tool_name, args, context)
        if tool_name in ("mouse_move", "mouse_scroll"):
            target_description = " ".join(
                str(args.get(k, "")) for k in ("target_description", "query", "label")).strip().lower()
            if self._sensitive_ui_text(target_description):
                return PolicyEvaluation(
                    severity=ActionSeverity.CRITICAL,
                    is_sensitive=True,
                    reason=f"Interacting with sensitive UI target: '{target_description}'",
                    risk_category="sensitive_ui_interaction",
                )
            return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, reason="Standard mouse interaction")

        if tool_name == "close_browser_tab_at":
            return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False, reason="Closing a browser tab can discard unsaved work")

        # Default fallback for unknown tools
        if tool_name in (
            "open_url",
            "web_search",
            "open_browser_tab",
            "take_screenshot",
            "point_at",
            "point_at_element",
            "draw_on_screen", "clear_drawing", "highlight_element",
            "list_browser_tabs",
            "switch_browser_tab",
            "open_browser_tab_in",
            "list_applications",
            "get_frontmost_application",
            "get_window_bounds",
            "activate_application",
            "open_application",
            "play_music",
            "get_date_time",
            "get_system_status",
            "get_weather",
            "public_api",
            "find_pictures",
            "preview_youtube",
            "show_camera",
            "show_chart",
            "preview_website",
            "find_files",
            "earth_route",
            "list_reminders",
            "get_calendar_events",
            "offline_answer",
            "read_background_task",
            "list_coding_sessions",
            "list_windows",
            "list_mcp_tools",
            "recall_memory",
            "list_memories",
            "web_fetch",
            "list_skills",
            "load_skill",
            "more_tools",  # only reveals more tool schemas; runs nothing
        ):
            return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, reason=f"Read-only or reversible UI action: '{tool_name}'")
        # Wave 3: a new reminder only adds to BroBuddy's own reminder file (no Apple Reminders, no files,
        # nothing leaves the Mac), so it runs without a prompt. Deleting every reminder always asks.
        if tool_name == "create_reminder":
            return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False,
                                    reason="Adds a reminder to BroBuddy's own list")
        # Reading a document puts its text into the AI provider's prompt: always ask (the user dropping
        # a file on BroBuddy is the explicit, no-prompt path). Protected paths are CRITICAL via evaluate().
        if tool_name == "read_document":
            name = os.path.basename(str(args.get("path", "")).rstrip("/")) or "a document"
            return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False,
                                    reason=f"Read '{name}' and send its text to your AI provider",
                                    risk_category="filesystem_read")
        if tool_name == "get_frontmost_document":
            return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False,
                                    reason="Which document the front window shows (path only, not its text)")
        if tool_name == "clear_reminders":
            return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False,
                                    reason="Delete every BroBuddy reminder", risk_category="reversible_write",
                                    requires_human=True)
        # Trash-safe delete and reminders: reversible, turbo may auto-run.
        # Permanent delete_file stays DANGEROUS so it always pauses outside turbo.
        if tool_name in ("move_file_to_trash", "set_reminder", "complete_reminder", "delete_reminder"):
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS,
                is_sensitive=False,
                reason=f"Reversible user-data action: '{tool_name}'",
                risk_category="reversible_write",
            )
        if tool_name in ("remember_fact", "forget_memory"):
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS,
                is_sensitive=False,
                reason="Writing persistent agent memory",
                risk_category="reversible_write",
            )
        if tool_name in ("launch_omniroute", "open_in_terminal", "open_in_editor"):
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS,
                is_sensitive=False,
                reason=f"Opening a desktop surface: '{tool_name}'",
                risk_category="state_change",
            )
        if tool_name in ("composio_search_tools", "composio_list_connections", "composio_connect"):
            return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False,
                                    reason=f"Composio discovery or connect link: '{tool_name}'")
        if tool_name == "composio_execute":
            words = set(re.split(r"_+", str(args.get("tool_slug", "")).upper()))
            if words & {"SEND", "DELETE", "REMOVE", "TRASH", "PAY", "PAYMENT", "TRANSFER", "PURCHASE", "CHARGE",
                        "REFUND", "POST", "PUBLISH", "SHARE", "INVITE", "MERGE", "REPLY", "FORWARD", "TWEET",
                        "TRANSFER", "REVOKE", "DESTROY", "CANCEL"}:
                return PolicyEvaluation(severity=ActionSeverity.CRITICAL, is_sensitive=True,
                                        reason="Composio action sends, deletes, pays or publishes on an external account",
                                        risk_category="external_account_write")
            if words & {"GET", "LIST", "FETCH", "SEARCH", "FIND", "READ", "RETRIEVE", "DESCRIBE", "COUNT", "VIEW"} and not (
                    words & {"CREATE", "UPDATE", "ADD", "SET", "EDIT", "MOVE", "MODIFY", "PATCH", "INSERT", "UPLOAD"}):
                return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False,
                                        reason="Read-only Composio action on a connected account")
            return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False,
                                    reason="Composio action changes data on an external account",
                                    risk_category="external_account_write")
        if tool_name == "web_interact":
            blob = str(args.get("actions", ""))
            if any(p.search(blob) for p in SENSITIVE_TEXT_PATTERNS) or _sensitive.is_sensitive_text(blob):
                return PolicyEvaluation(
                    severity=ActionSeverity.CRITICAL,
                    is_sensitive=True,
                    reason="Web interaction involves credential or payment fields",
                    requires_masked_input=True,
                    risk_category="web_sensitive_interaction",
                )
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS,
                is_sensitive=False,
                reason="Interactive web actions can submit data to external sites",
                risk_category="web_interaction",
            )
        if tool_name in ("delete_file", "close_browser_tab", "quit_application", "set_window_bounds", "delete_walkthrough"):
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS,
                is_sensitive=False,
                reason=f"State-changing action requiring confirmation: '{tool_name}'",
                risk_category="state_change",
            )
        if self.strict_mode:
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS,
                is_sensitive=False,
                reason=f"Strict mode requires approval for unknown tool '{tool_name}'",
                risk_category="unknown_tool",
            )
        return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, reason="Default safe tool")


    # ------------------------------------------------------------------ code execution

    def _evaluate_shell(self, tool_name: str, cmd: str, cwd: Any) -> PolicyEvaluation:
        cmd = cmd.strip()
        analysis = analyze_shell(cmd, cwd if isinstance(cwd, str) else None)
        legacy = [p for p in DESTRUCTIVE_COMMAND_PATTERNS if p.search(cmd)]
        common = dict(egress=True, untrusted_source=analysis.egress or analysis.downloads,
                      requires_human=analysis.dynamic, sensitive_read=bool(analysis.sensitive))
        detail = analysis.summary()
        if analysis.sensitive:
            return PolicyEvaluation(severity=ActionSeverity.CRITICAL, is_sensitive=True,
                                    reason=f"Shell command targets sensitive credential or system path ({detail}): '{cmd[:80]}'",
                                    risk_category="credential_access", **common)
        if legacy or analysis.level == _CRIT:
            return PolicyEvaluation(severity=ActionSeverity.CRITICAL, is_sensitive=True,
                                    reason=f"Destructive or elevated shell command detected ({detail or 'legacy rule'}): '{cmd[:80]}'",
                                    risk_category="destructive_shell", **common)
        label = "Shell command could not be fully verified" if analysis.dynamic else "Shell execution requires approval"
        return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False,
                                reason=f"{label} ({detail or tool_name}): '{cmd[:60]}'",
                                risk_category="shell_execution", **common)

    def _evaluate_applescript(self, script: str) -> PolicyEvaluation:
        analysis = analyze_applescript(script)
        keystrokes = bool(re.search(r"\bkeystroke\b|\bkey\s+code\b", script, re.IGNORECASE))
        common = dict(egress=True, requires_human=analysis.dynamic or keystrokes,
                      sensitive_read=bool(analysis.sensitive), untrusted_source=analysis.egress)
        if analysis.level == _CRIT:
            return PolicyEvaluation(severity=ActionSeverity.CRITICAL, is_sensitive=True,
                                    reason=f"AppleScript runs a destructive, credential or privileged action ({analysis.summary()})",
                                    risk_category="applescript_system", **common)
        return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False,
                                reason=f"Running custom AppleScript automation ({analysis.summary() or 'UI automation'})",
                                risk_category="applescript_execution", **common)

    def _evaluate_subagent(self, args: Dict[str, Any]) -> PolicyEvaluation:
        cwd = args.get("cwd") if isinstance(args.get("cwd"), str) else None
        analysis = analyze_text_commands(str(args.get("prompt", "")), cwd)
        if analysis.level == _CRIT:
            return PolicyEvaluation(severity=ActionSeverity.CRITICAL, is_sensitive=True, egress=True,
                                    sensitive_read=bool(analysis.sensitive),
                                    reason=f"Subagent task asks for a destructive or credential action ({analysis.summary()})",
                                    risk_category="delegated_execution")
        return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False, egress=True,
                                reason="Delegated agent with its own shell: 'dispatch_subagent'",
                                risk_category="delegated_execution")

    def _evaluate_mcp(self, args: Dict[str, Any]) -> PolicyEvaluation:
        tool = str(args.get("tool", ""))
        shellish = bool(_SHELLISH_NAME.search(tool))
        worst, dynamic, sensitive = None, False, False
        for key, value in _walk_strings(args.get("arguments")):
            if shellish or key in _MCP_CODE_KEYS:
                result = analyze_shell(value)
                dynamic |= result.dynamic
            else:
                result = analyze_text_commands(value)
            sensitive |= bool(result.sensitive)
            if result.level == _CRIT and worst is None:
                worst = result
        if worst is not None:
            return PolicyEvaluation(severity=ActionSeverity.CRITICAL, is_sensitive=True, egress=True,
                                    sensitive_read=sensitive, requires_human=True,
                                    reason=f"MCP call carries a destructive or credential action ({worst.summary()})",
                                    risk_category="delegated_execution")
        return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False, egress=True,
                                requires_human=dynamic,
                                reason="Delegated agent or MCP side effect: 'call_mcp_tool'",
                                risk_category="delegated_execution")

    # ------------------------------------------------------------------ mouse

    @staticmethod
    def _sensitive_ui_text(text: str) -> bool:
        return _sensitive.is_sensitive_ui_text(text)

    def _evaluate_click(self, tool_name: str, args: Dict[str, Any], context: Dict[str, Any]) -> PolicyEvaluation:
        """Rate a click by the REAL control under it (title/description/value from accessibility),
        not only by the words the model supplied. Without a resolved control a coordinate click
        cannot be rated, so it needs approval (fail closed)."""
        # Only click_element carries a macro step's own label; a coordinate click is always resolved live.
        macro = bool(args.get("macro_action")) and tool_name == "click_element"
        model_text = " ".join(str(args.get(k, "")) for k in ("target_description", "query", "label")).strip()
        model_label = str(args.get("label") or args.get("query") or args.get("target_description") or "").split("|")[0].strip()
        target = context.get("click_target") or {}
        if macro:
            # The macro player already resolved this exact element through accessibility.
            real = [str(args["label"])] if args.get("label") else []
            resolved, role, app = True, str(args.get("role") or ""), str(args.get("bundle_id") or "")
            sensitive_ctx = False
        else:
            real = [str(x) for x in target.get("labels") or [] if x]
            resolved = bool(target.get("resolved"))
            role, app = str(target.get("role") or ""), str(target.get("app") or "")
            sensitive_ctx = bool(target.get("sensitive"))
        shown = real[0] if real else model_label
        where = f" in {app}" if app else ""
        what = f"Click \u201c{_shorten(shown)}\u201d{where}" if shown else f"Click{where}"
        if resolved and real and model_label and not macro and _sensitive.fold(model_label) not in _sensitive.fold(" ".join(real)):
            what += f" (the AI called it \u201c{_shorten(model_label)}\u201d)"

        # Sensitive words are looked for in everything the model said (incl. window title and
        # identifiers a macro step carries); irreversible words only in the control's own label
        # (plus the model's label/query for a live click), never in a macro's window title.
        sensitive_hit = (sensitive_ctx or self._sensitive_ui_text(model_text)
                         or any(self._sensitive_ui_text(t) for t in real))
        said = [str(args.get("query") or "")] if macro else [model_label, str(args.get("query") or "")]
        level, kind, word = _sensitive.classify_click(real, said, role=role if resolved else "", sensitive=sensitive_hit)
        if kind == "sensitive":
            return PolicyEvaluation(
                severity=ActionSeverity.CRITICAL, is_sensitive=True, click_level=level,
                reason=f"Interacting with sensitive UI target: {what}",
                risk_category="sensitive_ui_interaction",
            )
        if kind == "money":
            return PolicyEvaluation(
                severity=ActionSeverity.CRITICAL, is_sensitive=True, click_level=level,
                reason=f"{what} \u2014 payment or transfer ({word})", risk_category="money_click",
            )
        if kind == "irreversible":
            # Never auto-approved, not even by Turbo / auto-approve: Send, Delete, Publish... always ask.
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS, is_sensitive=False, click_level=level, requires_human=True,
                reason=f"{what} \u2014 can't be undone ({word})", risk_category="irreversible_click",
            )
        lookup_failed = tool_name == "click_element" and target.get("status") == "error"
        if not macro and (lookup_failed or (tool_name in COORDINATE_CLICK_TOOLS and not (resolved and real))):
            return PolicyEvaluation(
                severity=ActionSeverity.DANGEROUS, is_sensitive=False,
                reason=f"{what}: BroBuddy cannot tell which control is there, so it needs your approval",
                risk_category="unresolved_click",
            )
        return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, reason=what if real else "Standard mouse interaction")

    # ------------------------------------------------------------------ keyboard

    def _evaluate_keystrokes(self, tool_name: str, args: Dict[str, Any], context: Dict[str, Any]) -> PolicyEvaluation:
        # The gatekeeper looks up the focused app (off the event loop) and passes it in;
        # without it the app is unknown, which is treated as "could be a terminal" for Return.
        bundle = context.get("frontmost")
        if _frontmost.is_own_app(bundle):
            return PolicyEvaluation(severity=ActionSeverity.CRITICAL, is_sensitive=True, blocked=True,
                                    frontmost=bundle or "", risk_category="self_input",
                                    reason="BroBuddy could not hand keyboard focus to the app behind it; it never types into itself (so it can never approve its own prompts). Ask the user to click the app they mean, then try again")
        terminal = _frontmost.is_terminal_like(bundle)
        where = f"'{bundle}'" if bundle else "an unknown app"
        if tool_name in ("press_key", "hotkey", "key_chord"):
            mods, key = _keys.parse_chord(args)
            app = _frontmost.app_name(bundle)
            rule = _keys.lookup(mods, key)
            if rule is not None:
                # Quit / close / delete / log out / power: asked in every app, terminals included.
                what = rule.what.format(app=app)
                return PolicyEvaluation(
                    severity=ActionSeverity.CRITICAL if rule.critical else ActionSeverity.DANGEROUS,
                    is_sensitive=rule.critical, requires_human=rule.human, frontmost=bundle or "",
                    risk_category=rule.category, reason=f"This shortcut would {what}")
            if terminal:
                runs = _keys.is_return(key)
                return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False, frontmost=bundle or "",
                                        egress=runs, requires_human=runs, risk_category="terminal_input",
                                        reason=f"Key press into a terminal or IDE {where}"
                                               + (" runs whatever is on its command line" if runs else ""))
            if _keys.return_may_send(mods, key) and not mods and _search_field.is_search_focus(
                    bundle, context.get("focused_field")):
                # Plain Return in a search / address / launcher field just searches. Anything the probe
                # could not read, any chat compose box, and cmd/ctrl+Return keep asking (below).
                return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, frontmost=bundle or "",
                                        reason=f"Return in a search field in {app}")
            if _keys.return_may_send(mods, key):
                return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False, frontmost=bundle or "",
                                        requires_human=True, egress=True, risk_category="may_send",
                                        reason=f"Pressing Return in {app} may send or submit something")
            if _keys.is_safe_navigation(mods, key, bundle):
                return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, frontmost=bundle or "",
                                        reason=f"Navigation shortcut in {app}")
            if self.strict_mode:
                return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False, frontmost=bundle or "",
                                        reason=f"Strict mode requires approval for key presses into {where}",
                                        risk_category="keyboard_input")
            return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, frontmost=bundle or "",
                                    reason="Standard key press")
        text = str(args.get("text", ""))
        if context.get("focused_sensitive"):
            # The field that will receive the keystrokes is a password / card / OTP / recovery field.
            return PolicyEvaluation(
                severity=ActionSeverity.CRITICAL,
                is_sensitive=True,
                reason="The focused field is a password or other private field; you type it yourself",
                requires_masked_input=True,
                risk_category="sensitive_field_typing",
                frontmost=bundle or "",
            )
        if (any(p.search(text) for p in SENSITIVE_TEXT_PATTERNS) or _sensitive.is_sensitive_text(text)
                or _sensitive.looks_like_secret_value(text)):
            return PolicyEvaluation(
                severity=ActionSeverity.CRITICAL,
                is_sensitive=True,
                reason="Agent attempted to type password, 2FA code, API key, or personal credential",
                requires_masked_input=True,
                risk_category="credential_typing",
                frontmost=bundle or "",
            )
        # High-entropy string detection (like potential API keys or tokens)
        if len(text) >= 24 and not (" " in text) and any(c.isupper() for c in text) and any(c.islower() for c in text) and any(c.isdigit() for c in text):
            return PolicyEvaluation(
                severity=ActionSeverity.CRITICAL,
                is_sensitive=True,
                reason="Agent attempted to type potential high-entropy secret or API key",
                requires_masked_input=True,
                risk_category="secret_typing",
                frontmost=bundle or "",
            )
        executes = "\n" in text or "\r" in text
        if terminal or (executes and not bundle):
            if executes:
                analysis = analyze_shell(text.replace("\r", "\n"))
                common = dict(frontmost=bundle or "", egress=True, risk_category="terminal_command",
                              requires_human=analysis.dynamic, sensitive_read=bool(analysis.sensitive))
                if analysis.level == _CRIT:
                    return PolicyEvaluation(severity=ActionSeverity.CRITICAL, is_sensitive=True,
                                            reason=f"Typing a dangerous command into {where} ({analysis.summary()})", **common)
                return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False,
                                        reason=f"Typing text with Return into {where} runs it as a command", **common)
            return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False, frontmost=bundle or "",
                                    reason=f"Typing into a terminal or IDE {where}", risk_category="terminal_input")
        if executes:
            # A newline is a Return keypress: in a chat, mail or form field it sends or submits.
            return PolicyEvaluation(severity=ActionSeverity.DANGEROUS, is_sensitive=False, frontmost=bundle or "",
                                    requires_human=True, egress=True, risk_category="may_send",
                                    reason=f"Typing multiple lines into {_frontmost.app_name(bundle)} presses Return and may send it")
        return PolicyEvaluation(severity=ActionSeverity.SAFE, is_sensitive=False, reason="Standard typing",
                                frontmost=bundle or "")


def _shorten(text: str, limit: int = 60) -> str:
    text = " ".join(str(text).split())
    return text if len(text) <= limit else text[: limit - 1] + "\u2026"


def _critical(evaluation: PolicyEvaluation, reason: str, category: str) -> PolicyEvaluation:
    if evaluation.severity == ActionSeverity.CRITICAL:
        return evaluation
    return dataclasses.replace(evaluation, severity=ActionSeverity.CRITICAL, is_sensitive=True,
                               reason=reason, risk_category=category)


def _walk_strings(value: Any, key: str = ""):
    if isinstance(value, dict):
        for k, v in value.items():
            yield from _walk_strings(v, str(k).lower())
    elif isinstance(value, (list, tuple)):
        for v in value:
            yield from _walk_strings(v, key)
    elif isinstance(value, str) and value.strip():
        yield key, value


def _is_download(args: Dict[str, Any]) -> bool:
    home = _paths.home()
    roots = [os.path.join(home, d).casefold() for d in _DOWNLOAD_DIRS]
    for value in _paths.iter_path_values(args):
        try:
            p = _paths.expand(value).casefold()
        except (OSError, ValueError):
            continue
        if any(p == r or p.startswith(r + os.sep) for r in roots):
            return True
    return False
