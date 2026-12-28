#!/usr/bin/env bash
# src: ./runners/libs/tempfile.lib.sh
# @(#) : Temporary file library
#
# Copyright (c) 2026- aglabo <https://github.com/aglabo>
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT
#
# USAGE: source this file, do NOT execute directly.

# shellcheck shell=bash

if [[ -n ${_LIB_TEMPFILE_LOADED:-} ]]; then
  return 0
fi

# normalize_path(); init-vars.lib.sh of this directory also loads path.lib.sh
# shellcheck source=runners/libs/init-vars.lib.sh disable=SC1091 # init-vars.lib.sh is in the same directory as this file
. "$(dirname "${BASH_SOURCE[0]}")/init-vars.lib.sh" || return 1
# Set only after the load above succeeded, so that a later source tries a failed one again
readonly _LIB_TEMPFILE_LOADED=1

# _temp_dir - Print the directory for temp files
#
# Picks TMPDIR, else TEMP, else /tmp; an unset or empty variable is skipped.
# Prints it in the bash form ("C:\dir" as "/c/dir") made by normalize_path(), with
# the directory itself as the allowed directory, and without a trailing "/", so
# that "/" is printed as an empty line. A relative directory, or one normalize_path()
# rejects (spaces and non-ASCII names are not supported), is an error.
#
# @noargs
#
# @stdout the directory
# @stderr the normalize_path message when the directory is rejected
# @return 1 when the directory is rejected, else 0
_temp_dir() {
  local __dir="${TMPDIR:-${TEMP:-/tmp}}"
  __dir="$(normalize_path "$__dir" --allow "$__dir")" || return 1
  printf '%s\n' "${__dir%/}"
}

# _check_prefix - Reject a temp name prefix with a disallowed character
#
# Allows ASCII letters, ASCII digits, "_" and "-" only, in every locale. An empty
# prefix is allowed.
#
# @arg $1 prefix
#
# @stderr "Error: invalid prefix: <prefix>" when <prefix> is rejected
# @return 1 when <prefix> is rejected, else 0
_check_prefix() {
  # Keep [:alnum:] ASCII-only in every locale
  local LC_ALL=C
  if [[ $1 == *[![:alnum:]_-]* ]]; then
    printf 'Error: invalid prefix: %s\n' "$1" >&2
    return 1
  fi
}

# temp_name - Print a candidate temp file path
#
# Prints "<dir>/<prefix>-temp.XXXXXX" with the X characters replaced, and creates
# nothing. <prefix> is $1, or agla when $1 is omitted or empty. <dir> is the
# directory of _temp_dir().
# A <prefix> rejected by _check_prefix() is an error, checked before <dir>.
# The name is not reserved: another process can take it before the caller does.
# Callers that create the file or directory must use make_temp instead.
#
# @arg $1 name prefix (optional; agla when omitted or empty)
#
# @stdout the candidate path
# @stderr "Error: invalid prefix: <prefix>" when <prefix> is rejected
# @stderr the normalize_path message when <dir> is rejected
# @return 1 when <prefix> or <dir> is rejected, else the status of mktemp
temp_name() {
  _check_prefix "${1-}" || return 1
  local __dir
  __dir="$(_temp_dir)" || return 1
  mktemp -u "${__dir}/${1:-agla}-temp.XXXXXX"
}

# make_temp - Create a temp file or directory and print its path
#
# Creates "<dir>/<prefix>-temp.XXXXXX" with the X characters replaced in one
# mktemp call, so the name cannot be taken between naming and creating.
# <dir> is the directory of _temp_dir(): TMPDIR, else TEMP, else /tmp; an unset or
# empty variable is skipped. <prefix> is agla when omitted or empty.
# Only a leading -d is read as an option; arguments after <prefix> are ignored,
# so no other option reaches mktemp. The caller removes the result.
# A <prefix> rejected by _check_prefix() is an error, checked before <dir>; then
# nothing is created.
# Does not use temp_name, whose name is not reserved.
#
# @arg $1 -d to create a directory instead of a file (optional)
# @arg $2 name prefix (optional; the first argument when -d is not given)
#
# @stdout the created path
# @stderr "Error: invalid prefix: <prefix>" when <prefix> is rejected
# @stderr the normalize_path message when <dir> is rejected
# @stderr the mktemp message on failure
# @return 1 when <prefix> or <dir> is rejected, else the status of mktemp
make_temp() {
  local __opt=""
  if [[ ${1-} == -d ]]; then
    __opt=-d
    shift
  fi
  _check_prefix "${1-}" || return 1
  local __dir
  __dir="$(_temp_dir)" || return 1
  mktemp ${__opt:+-d} "${__dir}/${1:-agla}-temp.XXXXXX"
}
