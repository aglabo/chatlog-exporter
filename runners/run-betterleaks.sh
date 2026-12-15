#!/usr/bin/env bash
# src: runners/run-betterleaks.sh
# @(#) : betterleaks runner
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
readonly CONFIG_GLOBAL_RELPATH='betterleaks.toml'

# Config file path relative to PROJECT_ROOT
readonly CONFIG_LOCAL_RELPATH='configs/betterleaks.toml'

# @description Parse arguments: scan mode options and paths
# @arg $@ Command line arguments
# @set OPTIONS[STAGED] true with --staged
# @set OPTIONS[REMOTE] --outgoing value
# @set ARGS_REST Other arguments
# @stderr Parse error message
# @exitcode 0 Parsed, 2 Parse error
_parse_args() {
  args_init
  args_passthrough
  args_flag STAGED --staged
  args_value REMOTE '' --outgoing

  if ! parse_args "$@"; then
    # an empty "--remotes=" would not limit the scan to this remote
    if [[ $ARGS_ERROR == '--outgoing requires a value' ]]; then
      ARGS_ERROR='--outgoing requires a remote name'
    fi
    echo "Error: ${ARGS_ERROR}" >&2
    return 2
  fi
}

# @description Run betterleaks with the checked-in config,
#              or with the global config when the checked-in one is absent.
#              With --staged, scan the staged changes (pre-commit);
#              with --outgoing, scan every commit not yet on the remote (pre-push);
#              otherwise scan each given path (default: the current directory).
#              Findings are printed with the secret redacted
# @arg $@ string "--staged" or "--outgoing <remote>" to select the scan mode (--staged wins),
#                and paths to scan (ignored with --staged and --outgoing)
# @stderr "Error: --outgoing requires a remote name" when the remote is missing or empty
# @stderr "Error: <not-found message>" when no config file is found
# @exitcode 0 No leaks found
# @exitcode 1 Leaks found
# @exitcode 2 Invalid option, such as --outgoing without a remote name
# @exitcode 78 (EXIT_CONFIG_NOT_FOUND) Config file not found
main() {
  _parse_args "$@" || return 2
  local mode='dir' remote="${OPTIONS[REMOTE]}"
  if [[ ${OPTIONS[STAGED]} == true ]]; then
    mode='staged'
  elif [[ -n $remote ]]; then
    mode='outgoing'
  fi
  local -a targets=("${ARGS_REST[@]+"${ARGS_REST[@]}"}")
  local configFile status=0
  configFile="$(resolve_config_file "$CONFIG_GLOBAL_RELPATH" "$CONFIG_LOCAL_RELPATH")" || status=$?
  if [[ $status -ne 0 ]]; then
    echo "Error: $(format_config_not_found "$status" "$CONFIG_GLOBAL_RELPATH" "$CONFIG_LOCAL_RELPATH")" >&2
    return "$EXIT_CONFIG_NOT_FOUND"
  fi

  local -a commonOpts=(--config "${configFile}" --no-banner --redact --verbose)
  if [[ $mode == 'staged' ]]; then
    betterleaks git --pre-commit --staged "${commonOpts[@]}"
  elif [[ $mode == 'outgoing' ]]; then
    # scan every outgoing commit, including the changes brought in by merges
    betterleaks git "${commonOpts[@]}" \
      --log-opts="--diff-merges=first-parent HEAD --branches --tags --not --remotes=${remote}"
  elif [[ ${#targets[@]} -eq 0 ]]; then
    betterleaks dir "${commonOpts[@]}" .
  else
    # BetterLeaks v1.0.0 `dir` scans only one path and falls back to "."
    # when given more, so scan each target separately and keep the first failure
    local target rc
    for target in "${targets[@]}"; do
      rc=0
      betterleaks dir "${commonOpts[@]}" "${target}" || rc=$?
      if [[ $status -eq 0 ]]; then
        status=$rc
      fi
    done
    return "$status"
  fi
}

if [[ ${BASH_SOURCE[0]} == "${0}" ]]; then
  main "$@"
  exit $?
fi
