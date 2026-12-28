#!/usr/bin/env bash
# src: runners/libs/path.lib.sh
# @(#) : path utility library
#
# Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT

# SUPPORTED NAMES: a path may hold only ASCII letters, digits, "+_.~:()@", "/" and "-".
# Directories whose names hold spaces or non-ASCII (e.g. Japanese) characters are NOT supported:
# init_path_environ() fails on such an environment value, so init_vars() fails, and
# normalize_path() and to_unix_path() reject such a path

# FUNCTIONS, in the order of this file. Initialization comes first; after it, a helper stands above its caller.
# Public functions have no "_" prefix; init_path_environ() is called by init_vars().
# Functions starting with "_" are internal (utils.lib.sh also calls _path_resolve_environ())
#
#   Initialization     init_path_environ
#                      |- convert_drive_letter
#                      |- _path_is_plain
#                      `- to_unix_path
#                      _path_resolve_environ
#
#   Common checks      _path_is_plain, is_abs_path
#
#   Path conversion    to_unix_path
#                      |- is_abs_path
#                      |- convert_drive_letter
#                      |  `- _path_detect_shell_env
#                      `- _path_to_real_absolute
#                         |- _path_detect_shell_env
#                         `- _path_is_plain
#
#   Directory check    normalize_path
#                      |- _path_parse_allow_options
#                      |- _path_join_allow_dirs
#                      |  |- _path_resolve_environ
#                      |  |- is_abs_path
#                      |  |- _path_is_plain
#                      |  `- to_unix_path
#                      |- _path_resolve_environ
#                      |- to_unix_path
#                      |- _path_list_environ_dirs
#                      |  `- _path_is_plain
#                      `- _path_under_dirs

# Refuse to load before init-vars.lib.sh. Checked before the guard below, so that
# sourcing again after init-vars.lib.sh still loads this file
if [[ -z ${_AGLA_LIB_DIR:-} ]]; then
  echo "Error: path.lib.sh: source init-vars.lib.sh first" >&2
  return 1
fi

# Guard against double sourcing
[[ -n ${_LIB_PATH_LOADED:-} ]] && return 0
readonly _LIB_PATH_LOADED=1

# The only characters a path may hold, ASCII only: letters, digits, "+_.~:()@", "/" and "-".
# Spaces and non-ASCII (e.g. Japanese) characters are not allowed
readonly _PATH_PLAIN_REGEX='^[A-Za-z0-9+_.~:()@/-]*$'

# Path starting with ${NAME}: NAME, then the rest beginning with "/"
readonly _PATH_ENVIRON_REGEX='^\$\{([A-Za-z_][A-Za-z0-9_]*)\}(/.*)?$'

# Variables a path may embed as a leading ${NAME}, filled by init_path_environ().
# Values are absolute bash paths. -g keeps it global when this file is sourced inside a function
declare -gA _PATH_ENVIRON=()

# -----------------------------------------------------------------------------
# Initialization: register _PATH_ENVIRON and resolve ${NAME}
# -----------------------------------------------------------------------------

#
# @description Store the current values of the embeddable variables in _PATH_ENVIRON, in the
#              bash form of the current shell: convert_drive_letter() first, so that a drive is
#              under /mnt on WSL. PROJECT_ROOT is required; any other unset or empty variable is
#              skipped. A value is illegal when it
#              holds an ASCII control character, does not start with "/" after "\" and drive
#              conversion, is rejected by _path_is_plain(), or to_unix_path() fails on it. A drive
#              this shell does not convert is therefore illegal. Directories with spaces or
#              non-ASCII (e.g. Japanese) names are not supported: such a value fails.
#              Needs GNU "realpath -m -s" (to_unix_path()): without it, every value fails and is
#              reported as "invalid environ", as the default realpath of macOS does.
#              Called by init_vars(); call it again after changing one of the variables
# @noargs
# @set _PATH_ENVIRON Name to value; ProjectRoot and ScriptRoot hold PROJECT_ROOT and SCRIPT_ROOT
# @stderr "Error: invalid environ: <name>" for the first illegal value; the value is not printed
# @exitcode 0 All set variables are stored
# @exitcode 1 PROJECT_ROOT is unset or empty, or a value is illegal; _PATH_ENVIRON is left empty, so that nothing is allowed by it
#
init_path_environ() {
  # [:cntrl:] is the ASCII control characters only
  local LC_ALL=C
  local __entry __source __raw __value
  _PATH_ENVIRON=()
  for __entry in XDG_CONFIG_HOME HOME TEMP TMP ProjectRoot=PROJECT_ROOT ScriptRoot=SCRIPT_ROOT; do
    __source="${__entry#*=}"
    __raw="${!__source:-}"
    # An empty PROJECT_ROOT goes on, to fail the check below
    [[ -n $__raw || $__source == PROJECT_ROOT ]] || continue
    __value="$(convert_drive_letter "${__raw//\\//}")"
    # Checked as written, as realpath would remove a ".."
    if [[ $__raw == *[[:cntrl:]]* || $__value != /* ]] || ! _path_is_plain "$__value" \
      || ! __value="$(to_unix_path "$__value")"; then
      _PATH_ENVIRON=()
      printf 'Error: invalid environ: %s\n' "${__entry%%=*}" >&2
      return 1
    fi
    _PATH_ENVIRON[${__entry%%=*}]="$__value"
  done
}

#
# @description Unify separators to "/" and expand a leading ${NAME} from _PATH_ENVIRON
# @arg $1 string Path
# @stdout The expanded path; NAME when it is not allowed
# @exitcode 0 Expanded, or no leading ${NAME}
# @exitcode 1 NAME is not in _PATH_ENVIRON
#
_path_resolve_environ() {
  local LC_ALL=C
  local __path="${1//\\//}" __name __rest __value

  if [[ $__path =~ $_PATH_ENVIRON_REGEX ]]; then
    __name="${BASH_REMATCH[1]}"
    __rest="${BASH_REMATCH[2]}"
    if [[ -z ${_PATH_ENVIRON[$__name]+x} ]]; then
      printf '%s\n' "$__name"
      return 1
    fi
    __value="${_PATH_ENVIRON[$__name]}"
    # Drop the value's trailing "/" so that "/" does not turn into a UNC "//"
    [[ -z $__rest ]] || __value="${__value%/}"
    __path="${__value}${__rest}"
  fi
  printf '%s\n' "$__path"
}

# -----------------------------------------------------------------------------
# Common checks: string only
# -----------------------------------------------------------------------------

#
# @description Check that a path can be passed on as it is: every character is in the allow-list
#              of _PATH_PLAIN_REGEX (ASCII letters, digits, "+_.~:()@", "/", "-") and no segment is
#              "." or "..", which would lead elsewhere than the names read. So "\", control
#              characters, spaces, non-ASCII (e.g. Japanese) characters, and shell or glob
#              characters are all rejected: directories named with them are not supported.
#              An empty string passes. Prints nothing
# @arg $1 string Path
# @exitcode 0 Usable
# @exitcode 1 Path holding a character outside the allow-list, or a "." or ".." segment
#
_path_is_plain() {
  # Keep the ranges of the regular expression ASCII-only in every locale
  local LC_ALL=C
  [[ $1 =~ $_PATH_PLAIN_REGEX && ! "/$1/" =~ /\.\.?/ ]]
}

#
# @description Check that a path is absolute by its form, reading "\" as "/". Absolute is a
#              path that starts with "/" or "X:/", or with a ${NAME} that _path_resolve_environ()
#              expands: ${NAME} alone or followed by "/", as every value is absolute. NAME is
#              not looked up; _path_resolve_environ() reports an unknown one. Prints nothing
# @arg $1 string Path
# @exitcode 0 Absolute
# @exitcode 1 Relative or empty
#
is_abs_path() {
  # Keep the drive letter range ASCII-only in every locale
  local LC_ALL=C
  local __path="${1//\\//}"
  [[ $__path == /* || $__path == [A-Za-z]:/* || $__path =~ $_PATH_ENVIRON_REGEX ]]
}

# -----------------------------------------------------------------------------
# Path conversion: to_unix_path() and its helpers, no directory check
# -----------------------------------------------------------------------------

#
# @description Name the shell that the uname values denote.
#              gitbash: uname -s starts with "MINGW" or "MSYS"
#              wsl: uname -r contains "microsoft", ignoring case
#              uname is run for each value that is omitted or empty; uname -r only
#              when the shell is not Git Bash
# @arg $1 string Value of "uname -s" (default: output of "uname -s")
# @arg $2 string Value of "uname -r" (default: output of "uname -r")
# @stdout "gitbash", "wsl", or nothing for any other shell
# @exitcode 0 Always
#
_path_detect_shell_env() {
  local LC_ALL=C
  local __os="${1:-$(uname -s)}"
  if [[ $__os == MINGW* || $__os == MSYS* ]]; then
    printf 'gitbash\n'
    return 0
  fi
  local __release="${2:-$(uname -r)}"
  [[ ${__release,,} != *microsoft* ]] || printf 'wsl\n'
}

#
# @description Print a drive letter path in the form of the current shell.
#              Only "X:" at the head is replaced; everything after it is kept as is.
#              A path that does not start with an ASCII drive letter and ":/" or ":\" is
#              printed unchanged.
#              The shell is named by _path_detect_shell_env(), called for a drive letter path only:
#              Git Bash: "/<lowercased x>"
#              WSL: "<mount root>/<lowercased x>"
#              Other shells: the path is printed unchanged
# @arg $1 string Path; converted only when it starts with "X:/" or "X:\"
# @arg $2 string Value of "uname -s" (default: output of "uname -s")
# @arg $3 string Value of "uname -r" (default: output of "uname -r")
# @arg $4 string WSL mount root; one trailing "/" is dropped (default: "/mnt")
# @stdout The converted path
# @exitcode 0 Always
#
convert_drive_letter() {
  # Keep the drive letter range ASCII-only in every locale
  local LC_ALL=C
  local __drive="${1:0:1}" __root=''
  if [[ $1 != [A-Za-z]:[/\\]* ]]; then
    printf '%s\n' "$1"
    return 0
  fi
  case "$(_path_detect_shell_env "${2:-}" "${3:-}")" in
    gitbash) ;;
    wsl)
      __root="${4:-/mnt}"
      __root="${__root%/}"
      ;;
    *)
      printf '%s\n' "$1"
      return 0
      ;;
  esac
  printf '%s/%s%s\n' "$__root" "${__drive,,}" "${1:2}"
}

#
# @description Print the absolute path of a path with "realpath -m -s": the path need not exist,
#              and ".", "..", repeated and trailing "/" are resolved as text. to_unix_path() passes
#              no relative path, which realpath would base on the current directory. Symbolic links
#              are not followed, so ".." after a link removes the link name. An empty string, a path
#              starting with an ASCII drive letter and ":" (not converted for this shell) and, on
#              Git Bash, a UNC "//server/share" path are printed without realpath: the first two
#              unchanged, the UNC path without repeated and trailing "/" but its leading "//". Other
#              shells have no network share paths, so "//dir" is resolved there as the local path
#              it is. A path printed unchanged or by realpath must pass _path_is_plain(), so a "."
#              or ".." left unresolved fails. "-m" and "-s" are GNU only, so the default realpath
#              of macOS fails
# @arg $1 string Path with "/" separators
# @arg $2 string Value of "uname -s" (default: output of "uname -s")
# @arg $3 string Value of "uname -r" (default: output of "uname -r")
# @stdout The absolute path, or the path unchanged; nothing on error
# @exitcode 0 Path printed
# @exitcode 1 realpath failed or is missing, or _path_is_plain() rejects the path to print
#
_path_to_real_absolute() {
  # Keep the drive letter range ASCII-only in every locale
  local LC_ALL=C
  local __real

  # Only Git Bash reads "//server/share" as a network share; elsewhere it is a local path
  if [[ $1 == //[!/]* && $(_path_detect_shell_env "${2:-}" "${3:-}") == gitbash ]]; then
    # A share has no realpath: repeated and trailing "/" are removed here, after the leading "//"
    __real="${1#//}"
    while [[ $__real == *//* ]]; do
      __real="${__real//\/\///}"
    done
    __real="//${__real%/}"
  elif [[ -z $1 || $1 == [A-Za-z]:* ]]; then
    __real="$1"
  else
    # "x" keeps the trailing newlines of a name, which $() alone would strip
    __real="$(realpath -m -s -- "$1" 2> /dev/null && printf 'x')" || return 1
    __real="${__real%$'\n'x}"
  fi
  _path_is_plain "$__real" || return 1
  printf '%s\n' "$__real"
}

#
# @description Print a path as an absolute path in the form of the current shell, in this order:
#              every "\" is turned into "/", a relative path is put under
#              PROJECT_ROOT, convert_drive_letter() converts the leading drive letter
#              (also the one of PROJECT_ROOT), then _path_to_real_absolute() resolves ".", "..",
#              repeated and trailing "/" as text; symbolic links are not followed. A relative path is
#              based on PROJECT_ROOT only, never on the current directory. PROJECT_ROOT is not
#              checked here: init_path_environ() does that. A path still relative after that (a
#              leading ${NAME}) fails.
#              The raw value of PROJECT_ROOT is used, not the one of _PATH_ENVIRON, so that its
#              drive letter is kept for convert_drive_letter().
#              The path need not exist.
#              The drive letter is converted before realpath, so that "C:/x" is not read as
#              relative on WSL.
#              An empty path, a drive letter path this shell does not convert and, on Git Bash,
#              a UNC path are not given to realpath, so only their separators change, and one with a
#              "." or ".." segment fails.
#              No ${NAME} is expanded and no path is checked against the allowed directories:
#              this is not a safety check and does not replace normalize_path()
# @arg $1 string Path
# @arg $2 string Value of "uname -s" (default: output of "uname -s")
# @arg $3 string Value of "uname -r" (default: output of "uname -r")
# @arg $4 string WSL mount root (default: "/mnt")
# @stdout The converted path; nothing on error
# @exitcode 0 Path printed
# @exitcode 1 The path ends with a newline, is relative without a base (see above), realpath
#             failed or is missing, or _path_is_plain() rejects the path to print; no message is printed, the caller
#             reports the error
#
to_unix_path() {
  # Keep the drive letter range ASCII-only in every locale
  local LC_ALL=C
  local __path __root
  # Checked before the $() below, which would drop it
  [[ $1 != *$'\n' ]] || return 1
  __path="${1//\\//}"
  # "C:x" is relative to the drive, not absolute, but PROJECT_ROOT is no base for it
  if [[ -n $__path && $__path != [A-Za-z]:* ]] && ! is_abs_path "$__path"; then
    __root="${PROJECT_ROOT//\\//}"
    __path="${__root%/}/${__path}"
  fi
  __path="$(convert_drive_letter "$__path" "${2:-}" "${3:-}" "${4:-}")"
  # Still relative: there is no base, and realpath would take the current directory
  [[ -z $__path || $__path == [A-Za-z]:* || $__path == /* ]] || return 1
  _path_to_real_absolute "$__path" "${2:-}" "${3:-}"
}

# -----------------------------------------------------------------------------
# Directory check: normalize_path() and its helpers, in call order
# -----------------------------------------------------------------------------

#
# @description Collect the directories of the --allow options of normalize_path() into the
#              caller's array __allow_list, which the caller declares empty
# @arg $@ string Arguments after the path: "--allow <dir>" pairs
# @set __allow_list The <dir> values in the given order
# @stderr "Error: invalid argument: <arg>" for --allow without a value or any other argument
# @exitcode 0 All arguments are pairs, or none given
# @exitcode 1 Invalid argument
#
_path_parse_allow_options() {
  while (($#)); do
    if [[ $1 != --allow ]] || (($# < 2)); then
      echo "Error: invalid argument: $1" >&2
      return 1
    fi
    __allow_list+=("$2")
    shift 2
  done
}

#
# @description Check the --allow values and print them converted, one per line, as
#              _path_under_dirs() takes them. A value must be an absolute path (see is_abs_path()),
#              which may start with a ${NAME} of _PATH_ENVIRON. It is invalid when it is relative,
#              holds a variable that is not allowed, is rejected by _path_is_plain() after the
#              expansion (checked before to_unix_path(), which would resolve ".."), or holds a
#              newline, which would split it into two directories. An empty value is skipped and
#              allows nothing. A value that to_unix_path() fails on is left out
# @arg $@ string Values of --allow
# @stdout Converted directories, one per line; an incomplete list on error
# @stderr "Error: invalid path: <value>" for the first invalid value
# @exitcode 0 No value is invalid
# @exitcode 1 A value is invalid
#
_path_join_allow_dirs() {
  local __dir __resolved

  for __dir in "$@"; do
    [[ -n $__dir ]] || continue
    # A newline is checked as written, as the $() below would drop a trailing one
    if [[ $__dir == *$'\n'* ]] \
      || ! __resolved="$(_path_resolve_environ "$__dir")" \
      || ! is_abs_path "$__resolved" \
      || ! _path_is_plain "$__resolved"; then
      echo "Error: invalid path: ${__dir}" >&2
      return 1
    fi
    to_unix_path "$__resolved" || continue
  done
}

#
# @description List the default directories of normalize_path(), taken from the values of
#              _PATH_ENVIRON. Only the .config directory is listed for HOME. A value that
#              _path_is_plain() rejects is left out, as a newline would split it into two
#              directories, one of which could be "/". Prints nothing when _PATH_ENVIRON is empty
# @noargs
# @stdout One directory per line, in no particular order
# @exitcode 0 Always
#
_path_list_environ_dirs() {
  local __name __dir

  for __name in "${!_PATH_ENVIRON[@]}"; do
    __dir="${_PATH_ENVIRON[$__name]}"
    # Only the config directory of HOME is accessible, not the whole of it
    [[ $__name != HOME ]] || __dir="${__dir%/}/.config"
    _path_is_plain "$__dir" || continue
    printf '%s\n' "$__dir"
  done
}

#
# @description Check that a path is one of the allowed directories or under one of them. A line
#              that does not start with "/" is skipped: an empty one would otherwise admit every
#              path. The comparison is case-sensitive and lexical; symbolic links are not
#              followed. Prints nothing
# @arg $1 string Path in the bash form ("/c/dir" for a drive), without "." or ".."
# @arg $2 string Allowed directories in the bash form, one per line, as _path_join_allow_dirs()
#             and _path_list_environ_dirs() print them
# @exitcode 0 Under one of the directories
# @exitcode 1 Outside all of them, or the list is empty
#
_path_under_dirs() {
  local __path="$1" __dir

  while IFS= read -r __dir; do
    [[ $__dir == /* ]] || continue
    [[ $__path != "$__dir" && $__path != "${__dir%/}"/* ]] || return 0
  done <<< "${2:-}"
  return 1
}

#
# @description Expand a leading ${NAME} from _PATH_ENVIRON, resolve the path with to_unix_path()
#              into the bash form, and accept it only when it is one of the allowed directories
#              or under one of them, and every character of it is allow-listed (see _path_is_plain()).
#              Directories with spaces or non-ASCII (e.g. Japanese) names are not supported: such
#              a path or allowed directory is rejected.
#              The path and the directories, both by to_unix_path(), are compared as text: symbolic links are NOT followed,
#              and ".." removes the name before it even when that name is a link. So a tree used
#              under a symbolic link is accepted, and this function does NOT protect against a
#              link inside an allowed directory that leads outside of it. The path printed and
#              checked for names is the one written, not a link target. On Git Bash a UNC path is
#              not given to realpath, so "." and ".." in it are rejected.
#              The path is checked against the default directories of _path_list_environ_dirs()
#              first, then against those given by --allow, which add to the default ones and never
#              remove them; an empty --allow value adds nothing. The arguments, including the
#              --allow values (see _path_join_allow_dirs()), are checked before the path
# @arg $1 string Path; a relative path is relative to PROJECT_ROOT, which init_path_environ()
#             checks. A value ending with a newline is rejected, not stripped
# @option --allow <dir> Additional allowed directory, absolute, may start with ${NAME}; may be repeated
# @stdout Absolute bash path ("C:/dir" as "/c/dir"), symbolic links not followed; nothing on error
# @stderr "Error: invalid argument: <arg>" for --allow without a value or any other extra argument
# @stderr "Error: invalid environ: <NAME>" when NAME is not in _PATH_ENVIRON
# @stderr "Error: invalid path: <path>" when the path is empty
# @stderr "Error: invalid path: <dir>" when an --allow value is invalid
# @stderr "Error: path not accessible: <path>" when the path is outside the accessible directories
#         or cannot be resolved, which includes a character
#         that is not allowed
# @exitcode 0 Path accepted
# @exitcode 1 Path rejected
#
normalize_path() {
  local LC_ALL=C
  local __input="$1"
  shift
  local __path __allow_dirs
  local -a __allow_list=()

  _path_parse_allow_options "$@" || return 1
  __allow_dirs="$(_path_join_allow_dirs "${__allow_list[@]}")" || return 1

  # Checked before the $() below, which would drop it
  if [[ $__input == *$'\n' ]]; then
    echo "Error: path not accessible: ${__input}" >&2
    return 1
  fi

  # On failure the captured text is the name of the variable
  if ! __path="$(_path_resolve_environ "$__input")"; then
    echo "Error: invalid environ: ${__path}" >&2
    return 1
  fi
  if [[ -z $__path ]]; then
    echo "Error: invalid path: ${__input}" >&2
    return 1
  fi

  if ! __path="$(to_unix_path "$__path")"; then
    echo "Error: path not accessible: ${__input}" >&2
    return 1
  fi
  # The default directories first, then those of --allow
  if ! _path_under_dirs "$__path" "$(_path_list_environ_dirs)" \
    && ! _path_under_dirs "$__path" "$__allow_dirs"; then
    echo "Error: path not accessible: ${__input}" >&2
    return 1
  fi

  printf '%s\n' "$__path"
}
