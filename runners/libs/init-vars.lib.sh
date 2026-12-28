#!/usr/bin/env bash
# src: runners/libs/init-vars.lib.sh
# @(#) : common runner variable initialization library
#
# Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT
#
# USAGE: source this file. The first source by a script calls init_vars() and then
# init_vars_finalize(); a later source returns at once. To initialize again, call init_vars().
#   . init-vars.lib.sh               # SCRIPT_ROOT is set and made readonly
#   . init-vars.lib.sh --no-finalize # SCRIPT_ROOT remains writable
# Without arguments, `source` passes the positional parameters of the caller through, so a
# script whose first argument is --no-finalize skips init_vars_finalize() too.
# A library of this directory that sources this file neither sets nor locks SCRIPT_ROOT, and
# does not count as the first source: the script's own source initializes after it.
# source returns 1 when the load fails, and a later source tries again.
# A script run by a relative path must not cd before it first sources this file or a library.

# Guard against initializing again; set at the end of this file
[[ -n ${_LIB_INIT_VARS_LOADED:-} ]] && return 0

# Directory of the first load, by a script or a library; see the end of this file
[[ -n ${_INIT_VARS_LOAD_PWD:-} ]] || _INIT_VARS_LOAD_PWD="$PWD"

# _AGLA_LIB_DIR: directory of this library; the other libraries are sourced from it.
# Always taken from this file, so that the environment cannot redirect what is sourced
_AGLA_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# _PATH_ENVIRON, init_path_environ()
# shellcheck source=runners/libs/path.lib.sh disable=SC1091 # path.lib.sh is in the same directory as this file
. "${_AGLA_LIB_DIR}/path.lib.sh" || return 1

#
# @description Check that a caller is a file directly in _AGLA_LIB_DIR. Prints nothing
# @arg $1 string Path of the caller; an empty path is not a library
# @exitcode 0 A library
# @exitcode 1 Not a library
#
_is_lib_caller() {
  [[ -n $1 && "$(cd "$(dirname "$1")" && pwd)" == "$_AGLA_LIB_DIR" ]]
}

#
# @description Set the variables shared by the runner scripts.
#              Runs when this file is first sourced, and can be called again
# @arg $1 string Path of the runner script; the caller of this function when omitted
# @set SCRIPT_ROOT Directory of the runner script; a non-empty value is kept, also one
#                  inherited from the environment. Not set when the caller is a file in _AGLA_LIB_DIR
# @set PROJECT_ROOT Two levels above _AGLA_LIB_DIR, as the libraries live in <project>/<dir>/libs/;
#                   a non-empty value is kept. It does not depend on the current directory or on
#                   SCRIPT_ROOT, whose depth differs between callers. "cd" and "pwd" keep the name
#                   of a symbolic link, so that a tree used under a link is known by that name;
#                   git would print the physical path
# @set _PATH_ENVIRON See init_path_environ()
# @exitcode 0 on success
# @exitcode 1 A directory could not be resolved, or init_path_environ() rejected a variable
#
init_vars() {
  local __caller="${1-${BASH_SOURCE[1]-}}"

  # shellcheck disable=SC2034 # read by the runner scripts that source this file
  if [[ -z ${SCRIPT_ROOT:-} ]] && ! _is_lib_caller "$__caller"; then
    SCRIPT_ROOT="$(cd "$(dirname "$__caller")" && pwd)" || return 1
  fi

  if [[ -z ${PROJECT_ROOT:-} ]]; then
    PROJECT_ROOT="$(cd "${_AGLA_LIB_DIR}/../.." && pwd)" || return 1
  fi

  init_path_environ
}

#
# @description Lock SCRIPT_ROOT as readonly. Called by the first source of this file by a script,
#              unless the first argument is --no-finalize
# @noargs
# @exitcode 0 Always
#
init_vars_finalize() {
  readonly SCRIPT_ROOT
}

# BASH_SOURCE[1] is the runner script that sources this file
_init_vars_caller="${BASH_SOURCE[1]-}"
# The path the shell was started with ($0) is relative to the start directory, which the script
# may have left since the first load. Other relative paths are relative to the current directory
if [[ $_init_vars_caller == "$0" ]]; then
  case $_init_vars_caller in
    /* | [A-Za-z]:* | \\*) ;;
    *) _init_vars_caller="${_INIT_VARS_LOAD_PWD%/}/${_init_vars_caller}" ;;
  esac
fi
init_vars "$_init_vars_caller" || return 1
# A load by a library does not count: the script's own source still has to initialize
if ! _is_lib_caller "$_init_vars_caller"; then
  readonly _LIB_INIT_VARS_LOADED=1
  if [[ ${1:-} != --no-finalize ]]; then
    init_vars_finalize
  fi
fi
