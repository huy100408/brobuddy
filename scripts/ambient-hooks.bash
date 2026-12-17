# Explicit opt-in only: source this file yourself. Never installed into dotfiles.
# BROBUDDY_PYTHON must name the Python with brobuddy-core installed.
[[ $- == *i* ]] || return 0
[[ -n ${BROBUDDY_PYTHON:-} ]] || return 0
[[ ${_BROBUDDY_BASH_AMBIENT_INSTALLED:-0} == 1 ]] && return 0
_BROBUDDY_BASH_AMBIENT_INSTALLED=1
_brobuddy_last_histcmd=${HISTCMD:-0}
_brobuddy_precmd() {
    local exit_code=$?
    local history_id=${HISTCMD:-0}
    local command=''
    if (( exit_code != 0 && history_id != _brobuddy_last_histcmd )); then
        command=$(HISTTIMEFORMAT= builtin history 1 2>/dev/null)
        command="${command#*[0-9]  }"
        if [[ -n $command ]]; then
            { printf '%s' "$command" | "$BROBUDDY_PYTHON" -m brobuddy_core.terminal_hook --exit-code "$exit_code" --cwd "$PWD"; } >/dev/null 2>&1 &
        fi
    fi
    _brobuddy_last_histcmd=$history_id
    return "$exit_code"
}
# Preserve existing prompt hooks, including Bash 4+ PROMPT_COMMAND arrays.
if [[ $(declare -p PROMPT_COMMAND 2>/dev/null) == 'declare -a '* ]]; then
    PROMPT_COMMAND=(_brobuddy_precmd "${PROMPT_COMMAND[@]}")
else
    PROMPT_COMMAND="_brobuddy_precmd${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
fi
