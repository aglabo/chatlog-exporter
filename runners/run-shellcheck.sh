#!/usr/bin/env bash
# src: runners/run-shellcheck.sh
# @(#) : shellcheck runner
#
# Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT

# shellcheck disable=SC1091

set -euo pipefail

# Initialize variables and change to the project root directory
. "$(dirname "${BASH_SOURCE[0]}")/libs/init-vars.lib.sh"
cd "${SCRIPT_ROOT}/.."

# load utility library
# shellcheck source=runners/libs/utils.lib.sh
. "${SCRIPT_ROOT}/libs/utils.lib.sh"

# load argument parser library
# shellcheck source=runners/libs/args.lib.sh
. "${SCRIPT_ROOT}/libs/args.lib.sh"

# Config file path relative to the global config directory
readonly CONFIG_GLOBAL_RELPATH='shellcheckrc'

# Config file path relative to PROJECT_ROOT
readonly CONFIG_LOCAL_RELPATH='configs/shellcheckrc'

# @description Print the usage to stderr
_usage() {
  echo "Usage: run-shellcheck.sh [--rcfile|-r <file>] [--] [path...]" >&2
}

# @description Parse arguments
# @arg $@ Command line arguments
# @set OPTIONS[RCFILE] --rcfile value, or $SHELLCHECKRC
# @set ARGS_REST Paths to check
# @stderr Parse error message
# @exitcode 0 Parsed, 1 Parse error
_parse_args() {
  args_init
  args_value RCFILE "${SHELLCHECKRC:-}" --rcfile -r
  args_rest

  if ! parse_args "$@"; then
    echo "$ARGS_ERROR" >&2
    return 1
  fi
}

# @description Run shellcheck on .sh files. Spec files are skipped. Directory scans also skip
#              node_modules, .tools, .local and temp directories at any depth.
#              The rc file is taken from --rcfile, then $SHELLCHECKRC, then the checked-in config,
#              then the global config
# @arg $@ string Options (--rcfile|-r <file>) and paths to check
# @stderr "Error: <not-found message>" when no rc file is found
# @exitcode 0 All checks passed, or no .sh files found
# @exitcode 1 Lint error or invalid option
# @exitcode 78 (EXIT_CONFIG_NOT_FOUND) Config file not found
main() {
  _parse_args "$@" || return 1
  if [[ ${OPTIONS[SHOW_HELP]} == true ]]; then
    _usage
    return 0
  fi

  local rcfile="${OPTIONS[RCFILE]}"
  local -a targets=("${ARGS_REST[@]+"${ARGS_REST[@]}"}")
  if [[ ${#targets[@]} -eq 0 ]]; then
    targets=(".")
  fi
  targets=("${targets[@]//\\//}")
  # Unit test spec files (*.spec.sh) are skipped, both in directory scans and when given explicitly
  local -a files=()
  for target in "${targets[@]}"; do
    if [[ -d $target ]]; then
      while IFS= read -r -d '' f; do
        files+=("$f")
      done < <(find "$target" -mindepth 1 -type d \( -name node_modules -o -name .tools -o -name .local -o -name temp \) -prune -o -name "*.sh" ! -name "*.spec.sh" -print0)
    elif [[ $target != *.spec.sh ]]; then
      files+=("$target")
    fi
  done
  if [[ ${#files[@]} -eq 0 ]]; then
    echo "No .sh files found." >&2
    return 0
  fi
  if [[ -z $rcfile ]]; then
    local status=0
    rcfile="$(resolve_config_file "$CONFIG_GLOBAL_RELPATH" "$CONFIG_LOCAL_RELPATH")" || status=$?
    if [[ $status -ne 0 ]]; then
      echo "Error: $(format_config_not_found "$status" "$CONFIG_GLOBAL_RELPATH" "$CONFIG_LOCAL_RELPATH")" >&2
      return "$EXIT_CONFIG_NOT_FOUND"
    fi
  fi
  (shellcheck --rcfile="$rcfile" "${files[@]}")
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main "$@"
fi
