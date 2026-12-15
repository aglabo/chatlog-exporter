#!/usr/bin/env bash
# src: runners/run-ghalint.sh
# @(#) : ghalint runner
#
# Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT

# shellcheck disable=SC1091

set -euo pipefail

# Init variables
# shellcheck source=runners/libs/init-vars.lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/libs/init-vars.lib.sh"

# load utility library
# shellcheck source=runners/libs/utils.lib.sh
. "${SCRIPT_ROOT}/libs/utils.lib.sh"

# load argument parser library
# shellcheck source=runners/libs/args.lib.sh
. "${SCRIPT_ROOT}/libs/args.lib.sh"

# Config file path relative to the global config directory
readonly CONFIG_GLOBAL_RELPATH='ghalint.yaml'

# Config file path relative to PROJECT_ROOT
readonly CONFIG_LOCAL_RELPATH='configs/ghalint.yaml'

# @description Parse arguments: the subcommand, then arguments passed through to ghalint
# @arg $@ Command line arguments
# @set OPTIONS[SUBCOMMAND] run or act
# @set ARGS_REST Arguments after the subcommand
# @stderr Usage when the first argument is not run or act
# @exitcode 0 Parsed, 1 Invalid subcommand
_parse_args() {
  args_init
  args_passthrough
  args_positional SUBCOMMAND
  parse_args "$@"

  # the subcommand must be the first argument
  case "${1:-}" in
    run | act) ;;
    *)
      echo "Usage: run-ghalint.sh <run|act> [args...]" >&2
      return 1
      ;;
  esac
}

# @description Run ghalint (run|act) with the checked-in config,
#              or with the global config when the checked-in one is absent
# @arg $1 string Subcommand: run (workflows) or act (actions)
# @arg $@ string Remaining arguments forwarded to ghalint
# @stderr Usage on an invalid subcommand; "Error: <not-found message>" when no config file is found
# @exitcode 0 All checks passed
# @exitcode 1 Lint error or invalid subcommand
# @exitcode 78 (EXIT_CONFIG_NOT_FOUND) Config file not found
main() {
  _parse_args "$@" || return 1

  local configFile status=0
  configFile="$(resolve_config_file "$CONFIG_GLOBAL_RELPATH" "$CONFIG_LOCAL_RELPATH")" || status=$?
  if [[ $status -ne 0 ]]; then
    echo "Error: $(format_config_not_found "$status" "$CONFIG_GLOBAL_RELPATH" "$CONFIG_LOCAL_RELPATH")" >&2
    return "$EXIT_CONFIG_NOT_FOUND"
  fi

  ghalint "${OPTIONS[SUBCOMMAND]}" --config "$configFile" "${ARGS_REST[@]+"${ARGS_REST[@]}"}"
}

if [[ ${BASH_SOURCE[0]} == "${0}" ]]; then
  main "$@"
  exit $?
fi
