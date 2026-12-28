#!/usr/bin/env bash
# src: runners/run-shellspec.sh
# @(#) : shellspec runner entry point
#
# Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT

# shellcheck disable=SC1091

set -euo pipefail

# Initialize directory variables
. "$(dirname "${BASH_SOURCE[0]}")/libs/init-vars.lib.sh"

# include using wsl library
. "${_AGLA_LIB_DIR}/wsl.lib.sh"

# load argument parser library
# shellcheck source=runners/libs/args.lib.sh
. "${_AGLA_LIB_DIR}/args.lib.sh"

# Main ShellSpec entry point. The path is relative to PROJECT_ROOT, so it also works as-is on the WSL side
readonly EXEC_SCRIPT='runners/exec/shellspec-exec.sh'

# One-line error written to stderr when running on Windows but wsl.exe cannot be invoked
readonly WSL_UNAVAILABLE_ERROR='Error: Windows detected but wsl.exe is not available. Install WSL, or set SHELLSPEC_NO_WSL=1 to run ShellSpec on this shell.'

# printf format of the one-line error written to stderr when commands are missing on the WSL side.
# Both %s receive the space-separated missing command names
readonly WSL_MISSING_COMMANDS_ERROR_FORMAT='Error: WSL is missing required commands: %s. Install them in your WSL distro (e.g. sudo apt install %s), or set SHELLSPEC_NO_WSL=1 to run ShellSpec on this shell.\n'

# One-line error written to stderr when --gitbash is given on a host other than Windows
readonly GITBASH_NOT_WINDOWS_ERROR='Error: --gitbash is only available on Windows (Git Bash). Run ShellSpec without it on this host.'

# Commands whose absence on the WSL side makes ShellSpec fail with confusing errors
readonly WSL_REQUIRED_COMMANDS=('bash' 'git' 'rg' 'jq')

#
# @description Decide whether ShellSpec should run inside WSL.
#              Pure function: the caller owns the `uname` call and passes its result in
# @arg $1 string OS name (the value of `uname -s`)
# @exitcode 0 if the body should run in WSL, 1 if it should run on this shell
#
should_use_wsl() {
  local __os_name="$1"
  if [[ ${SHELLSPEC_NO_WSL:-} == '1' ]]; then
    return 1
  fi
  is_windows_host "$__os_name"
}

#
# @description Run the ShellSpec body on this shell
# @arg $@ Arguments forwarded to the body untouched
# @exitcode Exit code of the body
#
run_local() {
  bash "${PROJECT_ROOT}/${EXEC_SCRIPT}" "$@"
}

#
# @description Check that ShellSpec can run inside WSL: wsl.exe is callable and
#              every command in WSL_REQUIRED_COMMANDS resolves on the WSL side.
#              Writes nothing to stderr; the caller reports the failure
# @stdout Missing command names separated by spaces (only for exit code 2)
# @exitcode 0 WSL is ready
# @exitcode 1 wsl.exe cannot be invoked
# @exitcode 2 Some required commands are missing inside WSL
#
check_wsl_ready() {
  if ! is_wsl_available; then
    return 1
  fi

  local __missing_commands
  __missing_commands="$(find_missing_wsl_commands "${WSL_REQUIRED_COMMANDS[@]}")"
  if [[ -n $__missing_commands ]]; then
    printf '%s\n' "${__missing_commands//$'\n'/ }"
    return 2
  fi
}

# @description Parse arguments: --gitbash is consumed, every other argument is passed through
# @arg $@ Command line arguments
# @set OPTIONS[GITBASH] true when --gitbash is given
# @set ARGS_REST All other arguments, unmodified
_parse_args() {
  args_init
  args_flag GITBASH --gitbash
  args_passthrough
  parse_args "$@"
}

#
# @description Entry point: route the ShellSpec body to this shell or to WSL,
#              reporting a WSL that cannot run it.
#              --gitbash runs the body on this shell (Git Bash) with SHELLSPEC_NO_WSL=1 and
#              TMPDIR and TEMP set to ${LOCALAPPDATA}/Temp. That path is turned into the bash
#              form, as ShellSpec takes only a path starting with "/" as absolute. The three
#              are exported in a subshell, so a caller that sources this file keeps its own values.
#              --gitbash on a host other than Windows runs nothing
# @arg $@ Command line arguments; all but --gitbash are forwarded to the body untouched
# @stderr One-line error when WSL is required but not ready, --gitbash is given off Windows,
#         or normalize_path() rejects LOCALAPPDATA
# @exitcode 1 In each of the cases of @stderr
# @exitcode Exit code of the body otherwise
#
main() {
  _parse_args "$@"
  set -- "${ARGS_REST[@]+"${ARGS_REST[@]}"}"

  if [[ ${OPTIONS[GITBASH]} == true ]]; then
    if ! is_windows_host "$(uname -s)"; then
      printf '%s\n' "$GITBASH_NOT_WINDOWS_ERROR" >&2
      return 1
    fi
    local temp_path
    temp_path="$(normalize_path "${LOCALAPPDATA:-}/Temp" --allow "${LOCALAPPDATA:-}")" || return
    (
      export SHELLSPEC_NO_WSL=1 TMPDIR="$temp_path" TEMP="$temp_path"
      run_local "$@"
    )
    return
  fi

  if ! should_use_wsl "$(uname -s)"; then
    run_local "$@"
    return
  fi

  local missing_names status=0
  missing_names="$(check_wsl_ready)" || status=$?
  case "$status" in
    0) ;;
    1)
      printf '%s\n' "$WSL_UNAVAILABLE_ERROR" >&2
      return 1
      ;;
    *)
      # shellcheck disable=SC2059 # the format string is a constant
      printf "$WSL_MISSING_COMMANDS_ERROR_FORMAT" "$missing_names" "$missing_names" >&2
      return 1
      ;;
  esac

  exec_in_wsl "$PROJECT_ROOT" "$EXEC_SCRIPT" "$@"
}

# Execute main only if script is run directly (not sourced)
if [[ ${BASH_SOURCE[0]} == "${0}" ]]; then
  main "$@"
fi
