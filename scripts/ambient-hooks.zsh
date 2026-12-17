# Explicit opt-in only: source this file yourself. Never installed into dotfiles.
# BROBUDDY_PYTHON must name the Python with brobuddy-core installed.
[[ -o interactive ]] || return 0
[[ -n ${BROBUDDY_PYTHON:-} ]] || return 0
if [[ ${_BROBUDDY_ZSH_AMBIENT_INSTALLED:-0} == 1 ]]; then return 0; fi
typeset -g _BROBUDDY_ZSH_AMBIENT_INSTALLED=1
typeset -g _brobuddy_last_command=''
autoload -Uz add-zsh-hook
_brobuddy_preexec() { _brobuddy_last_command=$1; }
_brobuddy_precmd() {
    local exit_code=$?
    local command=$_brobuddy_last_command
    _brobuddy_last_command=''
    if (( exit_code != 0 )) && [[ -n $command ]]; then
        { printf '%s' "$command" | "$BROBUDDY_PYTHON" -m brobuddy_core.terminal_hook --exit-code "$exit_code" --cwd "$PWD"; } >/dev/null 2>&1 &!
    fi
    return "$exit_code"
}
add-zsh-hook preexec _brobuddy_preexec
add-zsh-hook precmd _brobuddy_precmd
