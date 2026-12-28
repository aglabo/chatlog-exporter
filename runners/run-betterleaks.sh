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
. "${_AGLA_LIB_DIR}/utils.lib.sh"

# load argument parser library
# shellcheck source=runners/libs/args.lib.sh
. "${_AGLA_LIB_DIR}/args.lib.sh"

# @description Parse arguments: scan mode options and paths
# @arg $@ Command line arguments
# @set OPTIONS[STAGED] true with --staged
# @set OPTIONS[REMOTE] --outgoing value
# @set OPTIONS[MODE] staged | outgoing | path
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

  # --staged wins over --outgoing
  case "${OPTIONS[STAGED]}:${OPTIONS[REMOTE]}" in
    true:*) OPTIONS[MODE]='staged' ;;
    *:?*) OPTIONS[MODE]='outgoing' ;;
    *) OPTIONS[MODE]='path' ;;
  esac
}

# @description Run betterleaks with the checked-in config,
#              or with the global config when the checked-in one is absent.
#              With --staged, scan the staged changes (pre-commit) by piping
#              "git diff --cached" into "betterleaks stdin --git-diff";
#              with --outgoing, scan every commit not yet on the remote (pre-push) by
#              piping "git rev-list HEAD --branches --tags --not --remotes=<remote>" into
#              "betterleaks git --commit-list-file=- --include=merges";
#              otherwise run one "betterleaks filesystem" call with all given paths
#              (default: "."). The betterleaks exit status is returned unchanged
#              (with a pipeline, when git succeeds).
#              Findings are printed with the secret redacted
# @arg $@ string "--staged" or "--outgoing <remote>" to select the scan mode (--staged wins),
#                and paths to scan (ignored with --staged and --outgoing)
# @stderr "Error: --outgoing requires a remote name" when the remote is missing or empty
# @exitcode 0 No leaks found
# @exitcode 1 Leaks found, or a config path is rejected
# @exitcode 78 No config file
# @exitcode 2 Invalid option, such as --outgoing without a remote name
# @exitcode * Any other betterleaks exit status, unchanged
main() {
  _parse_args "$@" || return 2
  local configFile
  configFile="$(resolve_runner_config betterleaks.toml)" || return

  local -a commonOpts=(--config "${configFile}" --no-banner --redact --exit-code=1)
  case "${OPTIONS[MODE]}" in
    staged) # pre-commit: staged changes
      git diff --cached --no-ext-diff --no-textconv --no-color --src-prefix=a/ --dst-prefix=b/ \
        | betterleaks stdin --git-diff "${commonOpts[@]}"
      ;;
    outgoing) # pre-push: every outgoing commit, including the changes brought in by merges
      git rev-list HEAD --branches --tags --not --remotes="${OPTIONS[REMOTE]}" \
        | betterleaks git --commit-list-file=- --include=merges "${commonOpts[@]}"
      ;;
    path) # given paths, default "."
      local -a targets=("${ARGS_REST[@]+"${ARGS_REST[@]}"}")
      [[ ${#targets[@]} -gt 0 ]] || targets=(.)
      betterleaks filesystem "${commonOpts[@]}" "${targets[@]}"
      ;;
  esac
}

if [[ ${BASH_SOURCE[0]} == "${0}" ]]; then
  main "$@"
  exit $?
fi
