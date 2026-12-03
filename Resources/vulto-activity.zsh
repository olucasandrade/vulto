# Source this in a zsh script launched through vulto_with_activity.
_vulto_activity_signal() {
    emulate -L zsh
    setopt extendedglob
    local event=$1 token=$2 run=${VULTO_ACTIVITY_RUN-} fifo=${VULTO_ACTIVITY_FIFO-}
    local fd
    if [[ -z "$fifo" ]] && (( ${_vulto_command_running:-0} )); then
        run=$_vulto_run
        fifo=$_vulto_event_path
    fi
    [[ "$run" == <1-> && -p "$fifo" && "$token" == [A-Fa-f0-9]##-[A-Fa-f0-9]##-[A-Fa-f0-9]##-[A-Fa-f0-9]##-[A-Fa-f0-9]## ]] || return 1
    (( ${#token} == 36 )) || return 1
    zmodload zsh/system || return 1
    sysopen -w -o nonblock,cloexec -u fd -- "$fifo" || return 1
    syswrite -o "$fd" -- "activity:$event:$run:$token"$'\0'
    local result=$?
    exec {fd}>&-
    return $result
}

vulto_activity_begin() {
    local token
    token=$(/usr/bin/uuidgen) || return 1
    _vulto_activity_signal begin "$token" || return 1
    print -r -- "$token"
}

vulto_activity_end() {
    _vulto_activity_signal end "${1-}"
}
