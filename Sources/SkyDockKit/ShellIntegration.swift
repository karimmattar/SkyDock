import Foundation

/// Shell snippets that report long-running commands to SkyDock.
public enum ShellIntegration {
    public enum Shell: String, CaseIterable {
        case zsh, bash, fish
    }

    public static func script(for shell: Shell, cliPath: String = "skydock", minimumSeconds: Int = 10) -> String {
        let cli = HookInstaller.shellQuote(cliPath)
        switch shell {
        case .zsh:
            return """
            # SkyDock — notify in the notch when a command takes longer than \(minimumSeconds)s.
            # Add to ~/.zshrc:  eval "$(\(cliPath) shell-init zsh)"
            zmodload zsh/datetime 2>/dev/null
            typeset -g __skydock_cmd="" __skydock_start=""
            __skydock_preexec() { __skydock_cmd="$1"; __skydock_start=$EPOCHREALTIME; }
            __skydock_precmd() {
              local __st=$?
              [[ -z "$__skydock_start" ]] && return
              local __el=$(( EPOCHREALTIME - __skydock_start ))
              __skydock_start=""
              (( __el >= ${SKYDOCK_MIN_SECONDS:-\(minimumSeconds)} )) || return
              \(cli) command-finished --status "$__st" --seconds "$__el" --command "$__skydock_cmd" --pwd "$PWD" >/dev/null 2>&1 &!
            }
            autoload -Uz add-zsh-hook
            add-zsh-hook preexec __skydock_preexec
            add-zsh-hook precmd __skydock_precmd
            """
        case .bash:
            return """
            # SkyDock — notify in the notch when a command takes longer than \(minimumSeconds)s.
            # Add to ~/.bashrc or ~/.bash_profile:  eval "$(\(cliPath) shell-init bash)"
            __skydock_start=""
            __skydock_cmd=""
            __skydock_armed=""
            __skydock_debug() {
              [[ -n "$COMP_LINE" || -z "$__skydock_armed" ]] && return
              __skydock_armed=""
              __skydock_start=$SECONDS
              __skydock_cmd="$BASH_COMMAND"
            }
            __skydock_prompt() {
              local __st=$?
              if [[ -n "$__skydock_start" ]]; then
                local __el=$(( SECONDS - __skydock_start ))
                if (( __el >= ${SKYDOCK_MIN_SECONDS:-\(minimumSeconds)} )); then
                  ( \(cli) command-finished --status "$__st" --seconds "$__el" --command "$__skydock_cmd" --pwd "$PWD" >/dev/null 2>&1 & )
                fi
              fi
              __skydock_start=""
              return $__st
            }
            __skydock_arm() { __skydock_armed=1; }
            trap '__skydock_debug' DEBUG
            PROMPT_COMMAND="__skydock_prompt${PROMPT_COMMAND:+; $PROMPT_COMMAND}; __skydock_arm"
            """
        case .fish:
            return """
            # SkyDock — notify in the notch when a command takes longer than \(minimumSeconds)s.
            # Add to ~/.config/fish/config.fish:  \(cliPath) shell-init fish | source
            function __skydock_postexec --on-event fish_postexec
                set -l __st $status
                set -l __min (set -q SKYDOCK_MIN_SECONDS; and echo $SKYDOCK_MIN_SECONDS; or echo \(minimumSeconds))
                set -l __el (math -s0 "$CMD_DURATION / 1000")
                if test $__el -ge $__min
                    \(cli) command-finished --status $__st --seconds $__el --command "$argv[1]" --pwd "$PWD" >/dev/null 2>&1 &
                    disown 2>/dev/null
                end
            end
            """
        }
    }
}
