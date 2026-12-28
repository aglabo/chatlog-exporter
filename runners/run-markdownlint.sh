#!/usr/bin/env bash
# src: runners/run-markdownlint.sh
# @(#) : markdownlint runner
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

# load lint argument resolution (resolve_lint_filelist)
# shellcheck source=runners/libs/get-filelist.lib.sh
. "${_AGLA_LIB_DIR}/get-filelist.lib.sh"

# markdownlint-cli2 options whose value is the next argument (see `markdownlint --help`)
readonly MARKDOWNLINT_VALUE_OPTIONS='--config --configPointer'

# @description Resolve the arguments into LINT_OPTIONS and LINT_FILES.
#              `--format` reads stdin, so it is resolved as if '-' were given: no file is added
# @arg $@ string Lint arguments
# @set LINT_OPTIONS, LINT_FILES See resolve_lint_filelist
# @exitcode 0 on success
# @exitcode non-zero The arguments could not be resolved to at least one file
_resolve_args() {
  local -a stdinArg=()
  if [[ " $* " == *' --format '* && " $* " != *' - '* ]]; then
    stdinArg=(-)
  fi
  resolve_lint_filelist "$MARKDOWNLINT_VALUE_OPTIONS" "$@" ${stdinArg[@]+"${stdinArg[@]}"}
}

# @description Print a path in the form markdownlint (node) can open: C:/... on MSYS, unchanged elsewhere
# @arg $1 string Path
# @stdout The path
# @exitcode 0 on success
_native_path() {
  if command -v cygpath > /dev/null 2>&1; then
    cygpath -m "$1"
  else
    printf '%s\n' "$1"
  fi
}

# @description Run markdownlint with the checked-in config,
#              or with the global config when the checked-in one is absent
# @arg $@ string Options, files, directories, globs and '!' exclusions.
#   Every invocation is resolved by resolve_lint_filelist (see its shdoc), so markdownlint-cli2
#   receives --no-globs, the options and a list of files, never a directory, a glob or a '!' argument.
#   cli2 reads its arguments as globs, so each file is passed as a literal path (':' prefix);
#   an absolute path is converted to its native form first.
#   MARKDOWNLINT_VALUE_OPTIONS keeps values such as '/tool' in '--configPointer /tool' from being read as paths.
#   '-' (stdin) is passed through; '--format' adds it.
#   The config file is passed as is. cli2 does not apply its `gitignore` setting to literal paths,
#   so a file named directly is linted even if it is gitignored; its `ignores` still applies.
#   Unsupported by decision: directories and globs outside the project root
#   (absolute, or containing '..'). A single file outside it can still be named, without exclusions.
# @stderr "Error: path not found: <path>" when a path does not exist and is not a glob
# @stderr "Error: no files to lint" when no file is left
# @exitcode 0 All checks passed
# @exitcode 1 Lint error, a rejected config path, or no file resolved from the arguments
# @exitcode 78 No config file
main() {
  local configFile
  configFile="$(resolve_runner_config .markdownlint-cli2.yaml)" || return

  _resolve_args "$@" || return 1
  local file
  local -a args=(--no-globs ${LINT_OPTIONS[@]+"${LINT_OPTIONS[@]}"})
  for file in "${LINT_FILES[@]}"; do
    # MSYS does not convert an absolute path behind the ':'
    [[ $file != /* ]] || file="$(_native_path "$file")" || return 1
    [[ $file == - ]] || file=":${file}"
    args+=("$file")
  done

  markdownlint --config "$configFile" "${args[@]}"
}

if [[ ${BASH_SOURCE[0]} == "${0}" ]]; then
  main "$@"
  exit $?
fi
