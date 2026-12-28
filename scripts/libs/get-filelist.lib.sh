#!/usr/bin/env bash
# src: runners/libs/get-filelist.lib.sh
# @(#) : file list and argument normalization library
#
# Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT

# Guard against double sourcing
[[ -n ${_LIB_GET_FILELIST_LOADED:-} ]] && return 0
readonly _LIB_GET_FILELIST_LOADED=1

#
# @description Convert shell glob pattern to rg-compatible regex filter
# @arg $1 string Pattern to convert (optional; reads from stdin if omitted)
# @stdout Converted pattern
# @exitcode 0 always
#
args_to_filter() {
  local __pattern
  if [[ $# -gt 0 ]]; then
    __pattern="$1"
  else
    IFS= read -r __pattern
  fi
  __pattern="${__pattern//\*/.*}"
  __pattern="${__pattern//\?/.}"
  printf '%s\n' "${__pattern}"
}

#
# @description Convert Windows backslash path separators to forward slashes
# @arg $1 string Path to normalize (optional; reads from stdin if omitted)
# @stdout Normalized path string
# @exitcode 0 always
#
to_slash_path() {
  local __path
  if [[ $# -gt 0 ]]; then
    __path="$1"
  else
    IFS= read -r __path
  fi
  printf '%s\n' "${__path//\\/\/}"
}

#
# @description Test whether a string contains shell glob characters (* or ?)
# @arg $1 string Pattern to test
# @stdout nothing
# @exitcode 0 if pattern contains * or ?, 1 otherwise
#
is_glob_pattern() {
  local __pattern="$1"
  [[ $__pattern == *'*'* || $__pattern == *'?'* ]]
}

#
# @description Classify an rg exit status: 0 (match) and 1 (no match) are not failures.
#   On a failure (status >= 2, or 127 when rg is missing) print an Error: line to stderr.
# @arg $1 int rg exit status
# @arg $2 string What rg was doing (used in the error message)
# @stderr Error: line when the status is a failure
# @exitcode 0 if the status is a failure (message printed), 1 otherwise
#
_rg_failed() {
  (($1 > 1)) || return 1
  printf 'Error: %s failed (exit %d)\n' "$2" "$1" >&2
}

#
# @description Get list of files matching a pattern with optional filters.
#   Files under any node_modules directory are always excluded, with or without .gitignore.
# @arg $1 string Search root directory
# @arg $2 string File glob pattern (e.g. "*.spec.sh")
# @arg $@ Additional filters, ANDed: * and ? are glob wildcards (* also matches /)
# @stdout Newline-separated list of matching file paths (./-prefixed, forward slashes); empty output when no files match
# @stderr Error: line when rg fails (exit >= 2) or is not installed (127), sed fails, or the root cannot be entered
# @exitcode 0 on success, including when no file matches (rg exit 1)
# @exitcode rg's exit status (>= 2, or 127 when rg is missing) when rg fails
# @exitcode 2 when sed fails or the search root cannot be entered
#
get_filelist() {
  local __root="$1"
  local __pattern="$2"
  shift 2

  # Collect all filters as glob-converted rg patterns
  # (a regex filter without * or ? passes through unchanged)
  local -a __filters=()
  local __f __norm
  for __f in "$@"; do
    __norm=$(to_slash_path "$__f")
    # Strip leading ./ so filter matches rg output (hidden paths have no ./ prefix)
    __norm="${__norm#./}"
    __filters+=("$(args_to_filter "$__norm")")
  done

  # Enumerate files; normalize separators and prepend ./
  local __result __rc=0
  __result=$(
    cd "$__root" 2> /dev/null || {
      printf 'Error: cannot enter search root: %s\n' "$__root" >&2
      exit 2
    }
    rg --files -g "$__pattern" -g '!node_modules' | sed 's|\\|/|g; s|^[^./]|./&|'
    local -a __ps=("${PIPESTATUS[@]}")
    ((__ps[1] == 0)) || exit 2
    exit "${__ps[0]}"
  ) || __rc=$?
  _rg_failed "$__rc" "rg --files in $__root" && return "$__rc"

  # Apply each filter (AND: narrow results; short-circuit on empty)
  local __pat
  for __pat in "${__filters[@]}"; do
    [[ -z $__result ]] && break
    __rc=0
    __result=$(rg "$__pat" <<< "$__result") || __rc=$?
    _rg_failed "$__rc" "rg filter $__pat" && return "$__rc"
  done

  [[ -z $__result ]] && return 0
  printf '%s\n' "$__result"
}

#
# @description Convert an exclusion argument to a root-anchored rg exclusion glob.
#   '!<glob>' becomes '!/<glob>', and '!(a|b)<rest>' becomes '!/{a,b}<rest>'
#   (the meaning markdownlint-cli2 gives it).
# @arg $1 string Exclusion argument, starting with '!'
# @stdout The rg -g value
# @exitcode 0 always
#
_exclusion_to_glob() {
  local __glob="${1#!}"
  local __group='^\(([^)]*)\)(.*)$'
  if [[ $__glob =~ $__group ]]; then
    __glob="{${BASH_REMATCH[1]//|/,}}${BASH_REMATCH[2]}"
  fi
  printf '!/%s\n' "${__glob#./}"
}

#
# @description Print each line of a file list with a prefix, dropping a leading ./ first.
#   The prefix is data: it is never interpolated into a sed or other program text.
# @arg $1 string Prefix
# @arg $2 string Newline-separated file list; empty lines are skipped
# @stdout The prefixed file list
# @exitcode 0 on success
#
_print_prefixed() {
  local __line
  while IFS= read -r __line; do
    [[ -z $__line ]] && continue
    printf '%s%s\n' "$1" "${__line#./}" || return 1
  done <<< "$2"
}

#
# @description Normalize the spelling of a positive argument, so it compares equal to rg's output.
#   Backslash separators become '/'; repeated '/' and '.' segments are collapsed,
#   a trailing one included; the working directory itself ('./') becomes '.'.
# @arg $1 string File path, directory or glob
# @stdout The normalized argument
# @exitcode 0 always
#
_normalize_positive() {
  local __path="${1//\\//}"
  while [[ $__path == *//* ]]; do
    __path="${__path//\/\///}"
  done
  while [[ $__path == */./* ]]; do
    __path="${__path//\/.\///}"
  done
  if [[ $__path == */. ]]; then
    __path="${__path%/.}"
    __path="${__path:-/}" # '/.' is the root, not the working directory
  fi
  __path="${__path#./}"
  [[ -n $1 ]] && __path="${__path:-.}"
  printf '%s\n' "$__path"
}

#
# @description Print a directly named file in the spelling the exclusion walk lists it under.
# @arg $1 string Path of an existing file, relative to the working directory
# @stdout The normalized path, without a ./ prefix
# @stderr Error: line when the path is absolute or contains '..' (the exclusion walk cannot cover it)
# @stderr Error: line when the normalized path is not a file
# @exitcode 0 on success
# @exitcode 1 when the path is outside the working directory, or is not a file
#
_list_positive() {
  local __arg
  __arg=$(_normalize_positive "$1")
  if _is_outside "$__arg"; then
    printf "Error: path outside the working directory cannot be combined with '!' exclusions: %s\n" "$1" >&2
    return 1
  fi
  if [[ ! -f $__arg ]]; then
    printf 'Error: path not found: %s\n' "$1" >&2
    return 1
  fi
  printf '%s\n' "$__arg"
}

#
# @description List the files that '!' exclusions are matched against: everything under the
#   working directory, including gitignored and hidden files, except node_modules and .git.
#   A candidate under either is therefore reported by _require_listed, never dropped.
#   rg emits '/' itself: a bash substitution over a large listing takes minutes on MSYS.
# @arg $@ Additional rg arguments (the -g exclusions)
# @stdout Newline-separated file paths
# @exitcode rg's exit status
#
_walk_files() {
  MSYS2_ARG_CONV_EXCL='*' rg --files --no-ignore --hidden --path-separator / "$@" -g '!node_modules' -g '!.git'
}

#
# @description Print the non-empty lines of a list that are not lines of a reference list.
# @arg $1 string Newline-separated list
# @arg $2 string Newline-separated reference list
# @stdout The lines of $1 that $2 does not contain; nothing when it contains them all
# @exitcode 0 on success, whether or not a line is missing
# @exitcode grep's exit status (>= 2) when grep fails
#
_lines_missing() {
  local __rc=0
  grep -Fxv -e '' -f <(printf '%s\n' "$2") <<< "$1" || __rc=$?
  ((__rc < 2)) || return "$__rc"
}

#
# @description Check that every candidate file appears in the walk the exclusions are applied to.
#   A candidate missing from the walk without exclusions (a symlink, another spelling of the name)
#   would otherwise be indistinguishable from an excluded one, and be dropped silently.
# @arg $1 string Newline-separated candidate paths, without a ./ prefix
# @stderr Error: line naming each candidate that the walk does not contain, or when rg fails
# @exitcode 0 if every candidate is listed
# @exitcode 1 if a candidate is not listed
# @exitcode rg's exit status when rg fails
#
_require_listed() {
  local __all __missing __line __rc=0
  __all=$(_walk_files) || __rc=$?
  _rg_failed "$__rc" "rg --files with exclusions" && return "$__rc"

  __missing=$(_lines_missing "$1" "$__all") || return $?
  [[ -n $__missing ]] || return 0
  while IFS= read -r __line; do
    printf "Error: file cannot be matched against '!' exclusions: %s\n" "$__line" >&2
  done <<< "$__missing"
  return 1
}

#
# @description Print the candidate files that survived the exclusion walk, sorted and deduplicated.
# @arg $1 string Newline-separated candidate paths, without a ./ prefix
# @arg $2 string Output of the exclusion walk
# @stdout Newline-separated, sorted list of file paths (./-prefixed); empty when no file survives
# @exitcode 0 on success, including when no file survives
# @exitcode non-zero when grep or sort fails
#
_print_survivors() {
  local __list __rc=0
  __list=$(grep -Fx -f <(printf '%s\n' "$2") <<< "$1") || __rc=$?
  ((__rc > 1)) && return "$__rc"
  [[ -z $__list ]] && return 0
  __list=$(LC_ALL=C sort -u <<< "$__list") || return $?
  _print_prefixed './' "$__list"
}

#
# @description List files with rg under the working directory, matching .gitignore the way git does:
#   case-insensitively when git's core.ignorecase is true, case-sensitively when it is false or unset.
#   Hidden files are included; node_modules and .git are not.
# @arg $@ Additional rg arguments
# @stdout Newline-separated file paths
# @exitcode rg's exit status
#
_rg_files_like_git() {
  local -a __case=()
  if [[ $(git config --type=bool core.ignorecase 2> /dev/null || true) == true ]]; then
    __case=(--ignore-file-case-insensitive)
  fi
  MSYS2_ARG_CONV_EXCL='*' rg --files --hidden --path-separator / ${__case[@]+"${__case[@]}"} "$@" -g '!node_modules' -g '!.git'
}

#
# @description List the files matching an rg glob under a directory, including hidden and gitignored ones.
#   get_filelist is not used: it does not descend into hidden directories.
# @arg $1 string Search root
# @arg $2 string rg glob
# @stdout Newline-separated file paths, relative to the search root
# @stderr Error: line when rg fails
# @exitcode 0 on success, including when no file matches
# @exitcode rg's exit status when rg fails
#
_list_matches() {
  local __rc=0
  (cd "$1" && _rg_files_like_git -g "$2") || __rc=$?
  _rg_failed "$__rc" "rg --files in $1" && return "$__rc"
  return 0
}

#
# @description Test whether a path is absolute or contains a '..' segment.
# @arg $1 string Path
# @exitcode 0 if the path may lie outside the working directory, 1 otherwise
#
_is_outside() {
  case "/${1//\\//}/" in
    //* | */../* | /[A-Za-z]:/*) return 0 ;;
  esac
  return 1
}

#
# @description Print why a directory or glob outside the working directory, or absolute, is rejected.
#   Works on the caller's `__globs` array through dynamic scope.
# @arg $1 string The directory or glob, as given
# @stderr Error: line naming the argument; it mentions '!' exclusions only when there are some
# @exitcode 0 always
#
_report_outside() {
  if ((${#__globs[@]} == 0)); then
    printf 'Error: directory or glob outside the working directory is not supported: %s\n' "$1" >&2
  else
    printf "Error: path outside the working directory cannot be combined with '!' exclusions: %s\n" "$1" >&2
  fi
}

#
# @description List the candidate files of a glob or directory argument, gitignored ones included.
# @arg $1 string Directory (its *.md files, recursively) or glob, relative to the working directory
# @stdout Newline-separated file paths, without a ./ prefix
# @exitcode 0 on success, including when no file matches
# @exitcode non-zero when the listing fails
#
_list_candidates() {
  local __arg
  __arg=$(_normalize_positive "$1")
  if [[ ! -d $__arg ]]; then
    _list_matches . "/$__arg"
    return
  fi
  local __list __prefix=''
  [[ $__arg == . ]] || __prefix="${__arg%/}/"
  __list=$(_list_matches "$__arg" '*.md') || return $?
  _print_prefixed "$__prefix" "$__list"
}

#
# @description Test whether an argument is a glob for rg: besides * and ?, rg -g expands {} and [].
#   is_glob_pattern is not widened, because compgen -G (spec globs) does not expand braces.
# @arg $1 string Argument to test
# @exitcode 0 if the argument contains *, ?, [ or {, 1 otherwise
#
_is_rg_glob() {
  is_glob_pattern "$1" || [[ $1 == *'['* || $1 == *'{'* ]]
}

#
# @description List the files named by a glob or directory, without the gitignored ones.
#   An rg -g glob overrides .gitignore, so the matches are intersected with a listing made without one.
# @arg $1 string Directory (its *.md files, recursively) or glob, relative to the working directory
# @stdout Newline-separated file paths, without a ./ prefix
# @stderr Error: line when rg fails, or the argument is neither an existing path nor a glob
# @exitcode 0 on success, including when no file matches
# @exitcode non-zero when the argument cannot be resolved, or rg or grep fails
#
_list_unignored() {
  local __matched __plain __rc=0
  if [[ ! -e $1 ]] && ! _is_rg_glob "$1"; then
    printf 'Error: path not found: %s\n' "$1" >&2
    return 1
  fi
  if _is_outside "$1"; then
    _report_outside "$1"
    return 1
  fi
  __matched=$(_list_candidates "$1") || return $?
  __plain=$(_rg_files_like_git) || __rc=$?
  _rg_failed "$__rc" "rg --files" && return "$__rc"
  _keep_unignored "$1" "$__matched" "$__plain"
}

#
# @description Print the matches of an argument that the unignored listing contains.
# @arg $1 string The glob or directory argument, for the error message
# @arg $2 string Newline-separated matches of the argument
# @arg $3 string Newline-separated unignored listing
# @stdout The matches that are not gitignored
# @stderr Error: line when a match is absent from the walk, or when rg fails
# @exitcode 0 on success, including when no match remains
# @exitcode non-zero when a match is absent from the walk, or rg or grep fails
#
_keep_unignored() {
  local __rc=0
  _require_walked "$1" "$2" "$3" || return $?
  grep -Fx -f <(printf '%s\n' "$3") <<< "$2" || __rc=$?
  ((__rc < 2)) || return "$__rc"
}

#
# @description Check that every match missing from the unignored listing is missing because it is gitignored.
#   A match that the listing without .gitignore does not contain either is spelled differently from
#   what rg walks (another case, a symlinked directory), and would otherwise be dropped silently.
# @arg $1 string The glob or directory argument, for the error message
# @arg $2 string Newline-separated matches of the argument
# @arg $3 string Newline-separated unignored listing
# @stderr Error: line naming the argument when a match is absent from both listings, or when rg fails
# @exitcode 0 if every match is listed or gitignored
# @exitcode 1 if a match is absent from the walk
# @exitcode non-zero when rg or grep fails
#
_require_walked() {
  local __missing __all __rc=0
  __missing=$(_lines_missing "$2" "$3") || return $?
  [[ -n $__missing ]] || return 0
  __all=$(_walk_files) || __rc=$?
  _rg_failed "$__rc" "rg --files" && return "$__rc"
  __missing=$(_lines_missing "$__missing" "$__all") || return $?
  [[ -n $__missing ]] || return 0
  printf 'Error: files cannot be matched under the given path (another case, or a symlink): %s\n' "$1" >&2
  return 1
}

#
# @description Test whether a listed file is one of the directly named files.
#   Files are compared by identity (-ef), so the spelling of the name does not matter.
#   A named symlink does not stand for its target.
# @arg $1 string Listed file path
# @arg $@ Directly named files
# @exitcode 0 if the file is named, 1 otherwise
#
_is_named() {
  local __path="$1" __file
  shift
  for __file in "$@"; do
    [[ ! -L $__file && $__path -ef $__file ]] && return 0
  done
  return 1
}

#
# @description Drop the directly named files from a file list, so each file is listed once.
# @arg $1 string Newline-separated file paths
# @arg $@ Directly named files
# @stdout The remaining file paths
# @exitcode 0 on success, including when no file remains
#
_drop_named() {
  local __list="$1" __line
  shift
  if (($# == 0)); then
    printf '%s\n' "$__list"
    return 0
  fi
  while IFS= read -r __line; do
    [[ -z $__line ]] && continue
    _is_named "$__line" "$@" || printf '%s\n' "$__line"
  done <<< "$__list"
}

#
# @description Append an exclusion argument to the caller's `__globs` array, as rg -g arguments,
#   or to the caller's `__positives` array when it is an existing file whose name starts with '#'.
#   An exclusion that rg cannot express would match nothing and exclude nothing, so it is an error.
# @arg $1 string Exclusion argument as given, starting with '!' or '#'
# @stderr Error: line naming the argument when extglob syntax is left after the translation
# @exitcode 0 on success
# @exitcode 1 when the exclusion contains extglob syntax other than a leading '(a|b)' group
#
_add_exclusion() {
  if [[ $1 == '#'* && -f $1 ]]; then
    __positives+=("$1")
    return 0
  fi
  local __glob
  local __extglob='[@+?*!]\('
  __glob=$(_exclusion_to_glob "!${1:1}")
  if [[ $__glob =~ $__extglob ]]; then
    printf 'Error: unsupported extglob syntax in exclusion: %s\n' "$1" >&2
    return 1
  fi
  __globs+=(-g "$__glob")
}

#
# @description Sort lint arguments into options, exclusions and positive arguments.
#   Backslash separators of positive arguments become '/' here, before any file test.
#   Works on the caller's `__globs` and `__positives` arrays through dynamic scope.
# @arg $1 string Space-separated options that take a value
# @arg $@ Lint arguments
# @set LINT_OPTIONS The options and their values, in the given order
# @exitcode 0 on success
# @exitcode 1 when an exclusion cannot be expressed
#
_split_lint_args() {
  local __arg __valueOptions=" $1 " __isValue=false
  shift
  LINT_OPTIONS=()
  for __arg in "$@"; do
    if $__isValue; then
      LINT_OPTIONS+=("$__arg")
      __isValue=false
      continue
    fi
    [[ $__arg == -?* && $__valueOptions == *" $__arg "* ]] && __isValue=true
    case "$__arg" in
      '!'* | '#'*) _add_exclusion "$__arg" || return 1 ;;
      -?*) LINT_OPTIONS+=("$__arg") ;;
      *) __positives+=("${__arg//\\//}") ;;
    esac
  done
}

#
# @description Separate the existing files among the positive arguments from the listed files.
#   Works on the caller's `__positives`, `__named` and `__list` through dynamic scope.
# @noargs
# @set __named The arguments that name an existing file, as given
# @set __list The files of the glob and directory arguments, appended
# @exitcode 0 on success
# @exitcode non-zero when an argument cannot be resolved or listed
#
_collect_lint_targets() {
  local __arg __part
  for __arg in "${__positives[@]}"; do
    if [[ -f $__arg ]]; then
      __named+=("$__arg")
    else
      __part=$(_list_unignored "$__arg") || return $?
      __list+="${__part}"$'\n'
    fi
  done
}

#
# @description Apply the '!' exclusions to the listed and the named files.
#   The named files join the list, because the exclusions apply to them as well.
#   Works on the caller's `__globs`, `__named` and `__list` through dynamic scope.
# @noargs
# @set __named Emptied
# @set __list The surviving files, sorted and deduplicated
# @exitcode 0 on success, including when no file survives
# @exitcode non-zero when rg fails, or a named file cannot be matched against the exclusions
#
_exclude_lint_targets() {
  local __arg __part __kept __rc=0
  for __arg in ${__named[@]+"${__named[@]}"}; do
    __part=$(_list_positive "$__arg") || return $?
    __list+="${__part}"$'\n'
  done
  __named=()
  _require_listed "$__list" || return $?
  __kept=$(_walk_files "${__globs[@]}") || __rc=$?
  _rg_failed "$__rc" "rg --files with exclusions" && return "$__rc"
  __list=$(_print_survivors "$__list" "$__kept")
}

#
# @description Set LINT_FILES to the named files as given, followed by the listed files ./-prefixed.
#   Works on the caller's `__globs`, `__named` and `__list` through dynamic scope.
# @noargs
# @set LINT_FILES The files to lint
# @exitcode 0 on success, including when there is no file
# @exitcode non-zero when the exclusions cannot be applied, or grep or sort fails
#
_select_lint_files() {
  if ((${#__globs[@]} > 0)); then
    _exclude_lint_targets || return $?
  else
    __list=$(_drop_named "$__list" ${__named[@]+"${__named[@]}"}) || return $?
    __list=$(LC_ALL=C sort -u <<< "$__list") || return $?
  fi
  LINT_FILES=(${__named[@]+"${__named[@]}"})
  local __line
  while IFS= read -r __line; do
    [[ -z $__line ]] && continue
    LINT_FILES+=("./${__line#./}")
  done <<< "$__list"
}

#
# @description Resolve the arguments of a lint runner into options and a list of files to lint.
#   Call it in the current shell (not in $(...)): the results are returned in global variables.
#   - Backslashes in a file, directory or glob argument are read as '/'.
#   - An existing file is listed as given (apart from that), whether or not it is gitignored.
#   - A glob (anchored at the working directory) or a directory (its *.md files) contributes
#     the files that rg does not ignore, ./-prefixed and sorted, after the named files.
#     Hidden files are included; .git and node_modules are not.
#   - Without any glob, directory or file argument, the base is '**/*.md'.
#   - '!<glob>' arguments remove files from all of the above, named files included;
#     every file is then ./-prefixed and sorted. An exclusion is anchored at the working
#     directory, as in markdownlint-cli2: '!CHANGELOG.md' does not exclude sub/CHANGELOG.md.
#   - '#<glob>' is the same as '!<glob>', as in markdownlint-cli2, unless it names an existing file.
#   - An exclusion with extglob syntax other than a leading '(a|b)' group is an error.
#   - '-' as the only positive argument (stdin) is not resolved.
#   Limitation: only files under the working directory (the project root) are resolved. A directory
#   or glob that is absolute or contains '..' is an error. A single file named that way is still
#   listed as given, but is an error when combined with a '!' exclusion.
# @arg $1 string Space-separated options whose value is the next argument (may be empty)
# @arg $@ string Lint arguments: options, files, directories, globs, '!' exclusions
# @set LINT_OPTIONS Array: the options and their values, in the given order
# @set LINT_FILES Array: the files to lint, or ('-') for stdin
# @stderr Error: line when an argument cannot be resolved, rg fails, or no file is left
# @exitcode 0 At least one file is left
# @exitcode 1 An argument cannot be resolved, or no file is left
# @exitcode rg's exit status when rg fails
#
resolve_lint_filelist() {
  local __list=''
  local -a __globs=() __positives=() __named=()
  LINT_FILES=()
  _split_lint_args "$@" || return 1
  ((${#__positives[@]} > 0)) || __positives=('**/*.md')
  if [[ ${__positives[*]} == - ]]; then
    LINT_FILES=(-)
    return 0
  fi
  _collect_lint_targets || return $?
  _select_lint_files || return $?
  if ((${#LINT_FILES[@]} == 0)); then
    echo 'Error: no files to lint' >&2
    return 1
  fi
}
