#!/usr/bin/env bash
# src: runners/exec/shellspec-exec.sh
# @(#) : shellspec runner
#
# Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT

# shellcheck disable=SC1091

set -euo pipefail

# shellcheck source=runners/libs/init-vars.lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../libs/init-vars.lib.sh"

# load argument parser library
# shellcheck source=runners/libs/args.lib.sh
. "${_AGLA_LIB_DIR}/args.lib.sh"

SHELLSPEC="${SHELLSPEC:-${PROJECT_ROOT}/.tools/shellspec/shellspec}"

# Valid test type identifiers
readonly TEST_TYPES=("all" "unit" "functional" "integration" "system" "e2e")

# Test type used when the caller names no target (`pnpm run test:sh`)
readonly DEFAULT_TEST_TYPE='all'

# Directory name that roots every spec tree (runners/__tests__/unit/... etc.)
readonly TESTS_DIR='__tests__'

# Arguments left over after _parse_args() consumed the flags it owns.
# Both of these are outputs: a function that sets SKIP_INTEGRATION_TESTS cannot
# return its result on stdout, because reading stdout would put it in a subshell
# and the flag assignment would be lost when that subshell exits.
PARSED_ARGS=()

# Spec file paths produced by resolve_spec_files()
RESOLVED_SPEC_FILES=()

# Glob and directory arguments that matched no spec file, collected by resolve_spec_files()
UNMATCHED_SPEC_GLOBS=()

# Argument resolve_spec_files() rejected (set when it returns 2)
UNKNOWN_SPEC_ARG=''

# Test mode: SKIP_INTEGRATION_TESTS=1 by default (development mode).
# INTEGRATION_TEST=1 (exactly 1), the --integration flag and the `system` type
# run the real-machine tests. INTEGRATION_TEST=1 wins over an exported
# SKIP_INTEGRATION_TESTS: exec_in_wsl always sends one, so the WSL side cannot
# tell it from the default.
SKIP_INTEGRATION_TESTS="${SKIP_INTEGRATION_TESTS:-1}"
[[ ${INTEGRATION_TEST:-} == 1 ]] && SKIP_INTEGRATION_TESTS=0

# Search root for spec file discovery (override in tests to point at a temp dir)
SPEC_SEARCH_ROOT="${SPEC_SEARCH_ROOT:-${PROJECT_ROOT}}"

# shellcheck source=runners/libs/get-filelist.lib.sh
. "${_AGLA_LIB_DIR}/get-filelist.lib.sh"

#
# @description Check if argument is a valid test type
# @arg $1 string Argument to check
# @exitcode 0 if valid test type, 1 otherwise
#
is_test_type() {
  local arg="$1"
  local type
  for type in "${TEST_TYPES[@]}"; do
    [[ $arg == "$type" ]] && return 0
  done
  return 1
}

#
# @description Check if argument is a spec file path
# @arg $1 string Argument to check
# @exitcode 0 if spec file path, 1 otherwise
#
is_spec_file() {
  local arg="$1"
  [[ $arg == *.spec.sh ]]
}

#
# @description Check if argument is a glob path pattern targeting spec files
# @arg $1 string Argument to check
# @exitcode 0 if glob path containing *.spec.sh pattern, 1 otherwise
#
is_spec_glob() {
  local arg="$1"
  is_glob_pattern "$arg" && [[ $arg == *".spec.sh"* ]]
}

#
# @description Expand a glob path pattern to matching spec file paths.
#   Matches with a path element exactly equal to node_modules are always excluded.
# @arg $1 string Glob path pattern (e.g. runners/libs/__tests__/unit/*.spec.sh)
# @stdout List of matching spec file paths; nothing when no file matches
# @stderr Error when the search root cannot be entered
# @exitcode 0 on success, including when no file matches
# @exitcode 2 when the search root cannot be entered
#
expand_spec_glob() {
  local pattern="$1"
  local norm_pattern
  norm_pattern=$(to_slash_path "$pattern")

  local -a matches
  local found
  # Use compgen -G for glob expansion (handles no-match gracefully).
  # Command substitution, not process substitution, so a failed cd is not lost
  found=$(
    cd "$SPEC_SEARCH_ROOT" || exit 2
    compgen -G "$norm_pattern" 2> /dev/null || true
  ) || return 2
  _lines_to_array matches "$found"

  local f path
  for f in ${matches[@]+"${matches[@]}"}; do
    path=$(to_slash_path "$f")
    # Slashes on both ends let the first and last elements match as whole elements
    [[ "/${path}/" == */node_modules/* ]] && continue
    printf '%s\n' "$path"
  done
}

#
# @description Check if argument is a directory, relative to SPEC_SEARCH_ROOT
# @arg $1 string Argument to check
# @exitcode 0 if directory, 1 otherwise
#
is_spec_dir() {
  local dir
  dir=$(to_slash_path "$1")
  (cd "$SPEC_SEARCH_ROOT" && [[ -d $dir ]])
}

#
# @description Expand a directory to the spec files under it, recursively.
#   Files under a node_modules directory are excluded (by get_filelist).
# @arg $1 string Directory, relative to SPEC_SEARCH_ROOT
# @stdout Sorted spec file paths, prefixed with the directory; nothing when it holds none
# @exitcode 0 on success, including when there is no spec file
# @exitcode non-zero when the listing fails
#
expand_spec_dir() {
  local dir list
  dir=$(to_slash_path "$1")
  dir="${dir%/}"
  list=$(cd "$SPEC_SEARCH_ROOT" && get_filelist "$dir" "*.spec.sh") || return
  list=$(LC_ALL=C sort <<< "$list") || return
  _print_prefixed "${dir}/" "$list"
}

#
# @description Get spec files for a given test type
# @arg $1 string Test type (all, unit, functional, etc.)
# @arg $@ Additional file patterns to filter by
# @stdout List of spec file paths relative to project root
#
get_spec_files() {
  local test_type="$1"
  shift
  # The leading separator anchors the filter to a whole path component: without it
  # a directory merely ending in the name (not__tests__/unit/) would match too.
  # It is written as the class [/] rather than a bare slash because MSYS2 rewrites
  # a slash-led token inside an argument into a Windows path before rg sees it
  local type_filter
  if [[ $test_type == "all" ]]; then
    type_filter="[/]${TESTS_DIR}/"
  else
    type_filter="[/]${TESTS_DIR}/${test_type}/"
  fi
  get_filelist "$SPEC_SEARCH_ROOT" "*.spec.sh" "$type_filter" "$@"
}

#
# @description Parse options, extracting --integration flag. Must be called in the
#              caller's own shell: both results are globals, never stdout
# @arg $@ Command line arguments
# @sideeffect Sets PARSED_ARGS to the remaining arguments (without --integration)
# @sideeffect Sets SKIP_INTEGRATION_TESTS=0 if --integration found
# @stderr Parse error message
# @exitcode 0 Parsed, 1 Parse error
#
_parse_args() {
  args_init
  args_passthrough
  args_flag INTEGRATION --integration
  if ! parse_args "$@"; then
    echo "Error: ${ARGS_ERROR}" >&2
    return 1
  fi

  PARSED_ARGS=("${ARGS_REST[@]+"${ARGS_REST[@]}"}")
  # shellcheck disable=SC2153
  if [[ ${OPTIONS[INTEGRATION]} == true ]]; then
    SKIP_INTEGRATION_TESTS=0
  fi
}

#
# @description Resolve spec files from arguments (handles test types, globs, spec files,
#              directories).
#              Must be called in the caller's own shell: the result is a global, never
#              stdout, because the `system` type also has to set SKIP_INTEGRATION_TESTS
#              and a subshell would discard that assignment
#              Writes nothing to stderr; the caller reports errors and warnings
# @arg $@ Command line arguments (a test type with optional filters, or one or more
#         spec files / glob patterns / directories)
# @sideeffect Sets RESOLVED_SPEC_FILES to the resolved spec file paths (empty on no match)
# @sideeffect Sets UNMATCHED_SPEC_GLOBS to the glob and directory arguments that matched nothing
# @sideeffect Sets UNKNOWN_SPEC_ARG to the rejected argument (exit code 2)
# @sideeffect Sets SKIP_INTEGRATION_TESTS=0 for the `system` test type
# @exitcode 0 on success (RESOLVED_SPEC_FILES may be empty)
# @exitcode 1 no arguments given
# @exitcode 2 an argument is not a test type, spec file, glob or directory
# @exitcode 3 spec discovery failed (the cause is already on stderr)
#
resolve_spec_files() {
  RESOLVED_SPEC_FILES=()
  UNMATCHED_SPEC_GLOBS=()
  UNKNOWN_SPEC_ARG=''

  [[ $# -eq 0 ]] && return 1

  # Spec files and globs -> every argument is a target, resolved in order
  if ! is_test_type "$1"; then
    _resolve_spec_paths "$@"
    return
  fi

  # Test type -> expand with get_spec_files
  local test_type="$1"
  shift
  [[ $test_type == "system" ]] && SKIP_INTEGRATION_TESTS=0
  # Capture first: mapfile < <(...) would succeed even when discovery fails
  local found
  found=$(get_spec_files "$test_type" "$@") || return 3
  _lines_to_array RESOLVED_SPEC_FILES "$found"
  return 0
}

#
# @description Resolve spec file, glob and directory arguments into RESOLVED_SPEC_FILES,
#   in argument order. A directory is relative to SPEC_SEARCH_ROOT. It is expanded into
#   its spec files, or kept as one element when SHELLSPEC_KEEP_DIR is exactly 1, which
#   keeps the ShellSpec argument list short (kcov aborts on a long one).
# @arg $@ Spec file paths, glob patterns or directories
# @sideeffect Appends to RESOLVED_SPEC_FILES, which the caller clears first (empty on error)
# @sideeffect Appends globs and expanded directories that matched nothing to UNMATCHED_SPEC_GLOBS
# @sideeffect Sets UNKNOWN_SPEC_ARG to the rejected argument (exit code 2)
# @exitcode 0 on success, 2 on an argument that is not a spec file, glob or directory
# @exitcode 3 when glob or directory expansion fails
#
_resolve_spec_paths() {
  local arg
  local -a matches
  local found
  for arg in "$@"; do
    # A glob also ends in .spec.sh, so test for it before the plain spec file
    if is_spec_glob "$arg"; then
      found=$(expand_spec_glob "$arg") || return 3
    elif is_spec_file "$arg"; then
      RESOLVED_SPEC_FILES+=("$arg")
      continue
    elif is_spec_dir "$arg"; then
      if [[ ${SHELLSPEC_KEEP_DIR:-} == 1 ]]; then
        RESOLVED_SPEC_FILES+=("$(to_slash_path "$arg")")
        continue
      fi
      found=$(expand_spec_dir "$arg") || return 3
    else
      UNKNOWN_SPEC_ARG="$arg"
      RESOLVED_SPEC_FILES=()
      return 2
    fi

    _lines_to_array matches "$found"
    if [[ ${#matches[@]} -eq 0 ]]; then
      UNMATCHED_SPEC_GLOBS+=("$arg")
      continue
    fi
    RESOLVED_SPEC_FILES+=("${matches[@]}")
  done
}

#
# @description Store the lines of a string in an array. An empty string gives an empty
#              array, not the single empty element that mapfile would leave
# @arg $1 Name of the array to set
# @arg $2 string Newline-separated lines
# @sideeffect Replaces the named array
#
_lines_to_array() {
  local -n ref_array=$1
  ref_array=()
  # shellcheck disable=SC2034 # nameref: the caller reads the array
  [[ -z $2 ]] || mapfile -t ref_array <<< "$2"
}

#
# @description Run ShellSpec with normalized path arguments
# @arg $@ Spec file paths followed by ShellSpec options (options pass through
#         to_slash_path unchanged unless they contain backslashes)
# @exitcode Exit code from ShellSpec
#
run_shellspec() {
  local -a normalized_args=()
  local arg
  for arg in "$@"; do
    normalized_args+=("$(to_slash_path "$arg")")
  done

  # Run ShellSpec from project root using subshell
  # Subshell ensures caller's directory remains unchanged
  (cd "$PROJECT_ROOT" && export SKIP_INTEGRATION_TESTS && bash "$SHELLSPEC" "${normalized_args[@]}")
}

#
# @description Split the arguments into targets and ShellSpec options. Targets come first,
#              so everything from the first option onward is an option (its values must not
#              be mistaken for targets). Works on the caller's `targets` and `options`
#              arrays through dynamic scope
# @arg $@ Command line arguments without the options of _parse_args()
# @sideeffect Appends to targets and options
#
_split_targets() {
  local arg seen_option=0
  for arg in "$@"; do
    [[ $seen_option -eq 0 && $arg == -* ]] && seen_option=1
    if [[ $seen_option -eq 1 ]]; then
      options+=("$arg")
    else
      targets+=("$arg")
    fi
  done
}

#
# @description Print the message for a failure of resolve_spec_files()
# @arg $1 number Non-zero status of resolve_spec_files()
# @stderr Error: line for the status
# @exitcode 0 always
#
_report_resolve_error() {
  case "$1" in
    1) printf 'Error: No arguments given.\n' >&2 ;;
    3) printf 'Error: Spec file discovery failed.\n' >&2 ;;
    *) printf "Error: Unknown argument '%s'. Expected a test type, spec file, directory, or glob pattern.\n" "$UNKNOWN_SPEC_ARG" >&2 ;;
  esac
}

#
# @description Main entry point for running ShellSpec tests
# @arg $@ Command line arguments (test type, paths and options)
# @stderr Errors for invalid arguments; warnings when no spec file is found
# @exitcode 1 on an invalid argument or when spec discovery fails
# @exitcode Exit code from ShellSpec otherwise (0 when no spec file is found)
#
# @example
#   main unit                         # Run unit tests (auto-resolved)
#   main integration                  # Run integration tests (auto-resolved)
#   main all                          # Run all tests
#   main "runners/libs/__tests__/unit/*.spec.sh"  # Run spec glob
#   main a.unit.spec.sh b.unit.spec.sh  # Run several spec files
#   main runners/libs/__tests__       # Run the spec files under a directory
#   SHELLSPEC_KEEP_DIR=1 main skills  # Hand the directory itself to ShellSpec
#   main test.spec.sh --repair        # Run with ShellSpec options
#
main() {
  # Called in this shell, not through a pipe or $(): _parse_args() reports its
  # result in PARSED_ARGS precisely so that SKIP_INTEGRATION_TESTS survives
  _parse_args "$@" || exit 1

  local -a targets=() options=()
  _split_targets ${PARSED_ARGS[@]+"${PARSED_ARGS[@]}"}

  # No target named (`pnpm run test:sh` passes none, and so does an
  # options-only invocation): run the whole suite
  [[ ${#targets[@]} -eq 0 ]] && targets=("$DEFAULT_TEST_TYPE")

  # Likewise called directly: the `system` type sets SKIP_INTEGRATION_TESTS
  local status=0
  resolve_spec_files "${targets[@]}" || status=$?
  if [[ $status -ne 0 ]]; then
    _report_resolve_error "$status"
    exit 1
  fi

  local glob
  for glob in ${UNMATCHED_SPEC_GLOBS[@]+"${UNMATCHED_SPEC_GLOBS[@]}"}; do
    printf "Warning: No spec files found matching glob '%s'\n" "$glob" >&2
  done

  if [[ ${#RESOLVED_SPEC_FILES[@]} -eq 0 ]]; then
    if is_test_type "${targets[0]}"; then
      printf "Warning: No spec files found for test type '%s'\n" "${targets[0]}" >&2
    fi
    exit 0
  fi

  run_shellspec "${RESOLVED_SPEC_FILES[@]}" ${options[@]+"${options[@]}"}
}

# Execute main only if script is run directly (not sourced)
if [[ ${BASH_SOURCE[0]} == "${0}" ]]; then
  main "$@"
fi
