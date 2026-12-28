#!/usr/bin/env bash
# src: scripts/prepare-commit-msg.sh
# @(#) : Prepare commit message using an AI CLI (codex, claude, copilot, or opencode)
#
# Copyright (c) 2026- atsushifx <https://github.com/atsushifx>
#
# This software is released under the MIT License.
# https://opensource.org/licenses/MIT

# @file prepare-commit-msg.sh
# @brief Prepare commit message using AI (Codex, Claude, Copilot, or OpenCode)
# @description
#   Automatically generates Conventional Commits format messages by analyzing
#   staged changes and recent commit history using AI.
#
#   **Design Contract (CRITICAL):**
#   1. Template (commit-message-generator.md) MUST output:
#      - === commit header === marker at start
#      - === commit footer === marker at end
#      - Message content between markers (no context data)
#   2. Git context (diff/log) is INPUT ONLY to the AI:
#      - NOT included in final message
#      - Filtered out before extracting message
#   3. Git Hook Compatibility:
#      - Conforms to prepare-commit-msg hook interface
#      - Can be symlinked to .git/hooks/prepare-commit-msg
#      - Non-zero exit skips hook (safe failure mode)
#
#   Features:
#   - Conventional Commits format compliance
#   - Context-aware message generation
#   - Dual output modes: stdout or file output
#   - Skips if existing message detected (hook mode)
#   - Safe failure: markers not found -> error exit
#
# @example
#   # Output to stdout (interactive)
#   prepare-commit-msg.sh
#
#   # Output to Git commit buffer (hook mode)
#   prepare-commit-msg.sh --output .git/COMMIT_EDITMSG
#
#   # Use specific AI model
#   prepare-commit-msg.sh --output .git/COMMIT_EDITMSG --model claude-sonnet-4-5
#
# @exitcode 0 Success or skipped (existing message found)
# @exitcode 1 Error during generation (AI output invalid, markers missing, etc.)
#
# @author atsushifx
# @version 1.3.0
# @license MIT

# shellcheck disable=SC2034

set -euo pipefail

# ============================================================================
# Path Initialization
# ============================================================================

##
# @description Repository root path
REPO_ROOT="$(git rev-parse --show-toplevel)"
readonly REPO_ROOT

_AGLA_LIB_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/libs"
# shellcheck source=libs/args.lib.sh disable=SC1091
. "${_AGLA_LIB_DIR}/args.lib.sh"

# ============================================================================
# Script Configuration
# ============================================================================

##
# @description Output file path for commit message (empty string means stdout)
OUTPUT_FILE=""

##
# @description AI model name for commit message generation
DEFAULT_AI_MODEL="opus"

##
# @description AI model name in use; overridden by --model (starts as DEFAULT_AI_MODEL)
AI_MODEL="${DEFAULT_AI_MODEL}"

##
# @description Path to commit message generator template
readonly AGENT_TEMPLATE_PATH=".claude/agents/commit-message-generator.md"

##
# @description Maximum number of recent commits to show in context
readonly MAX_LOG_ENTRIES=10

##
# @description Global array to store AI model command and arguments
# Populated by get_model_command() for safe command execution (no eval needed)
declare -a AI_COMMAND=()

# ============================================================================
# Functions
# ============================================================================

##
# @description Display usage information and help message
# @stdout Help message in standard format
# @return Always exits with 0
# @example
#   display_help
display_help() {
  local script_name
  script_name=$(basename "$0")
  cat << EOF
Usage: $script_name [OPTIONS]

Generate Conventional Commits format messages by analyzing staged changes
and recent commit history using AI.

Arguments:
  FILE                        Commit message file passed by git in hook mode
                              (equivalent to --output FILE)

Options:
  --output FILE, -o FILE      Write commit message to FILE instead of stdout
  --model MODEL               AI model name (default: ${DEFAULT_AI_MODEL})
                              Supported: gpt-*, o1-*, claude-*, haiku, sonnet, opus, fable,
                              copilot/<model>, <provider>/<model> (OpenCode)
  -h, --help                  Show this help message

Examples:
  # Output to stdout
  $script_name

  # Output to Git buffer with specific model
  $script_name --output .git/COMMIT_EDITMSG --model claude-sonnet-4-5

  # Short option form
  $script_name -o .git/COMMIT_EDITMSG

  # Git hook form (symlinked as .git/hooks/prepare-commit-msg)
  # Git passes the message file, the message source, and the commit SHA;
  # the first positional argument is used as the output file.
  $script_name .git/COMMIT_EDITMSG message
EOF
}

##
# @description Parse command-line arguments and set configuration
# @arg $@ string Command-line arguments to parse
# @option --output FILE|-o FILE Write commit message to FILE instead of stdout
# @option --model MODEL Specify AI model name
# @option -h|--help Set OPTIONS[SHOW_HELP] (handled by the caller)
# @arg $1 string When symlinked as a git hook: commit message file (used as output file)
# @arg $2 string When symlinked as a git hook: message source (ignored)
# @arg $3 string When symlinked as a git hook: commit SHA (ignored)
# @example
#   _parse_args "$@"
#   _parse_args --model claude-sonnet-4-5 --output .git/COMMIT_EDITMSG
#   _parse_args .git/COMMIT_EDITMSG message   # git hook invocation
# @exitcode 0 If parsing succeeds
# @exitcode 1 If unknown option provided or required argument missing
# @global OUTPUT_FILE
# @global AI_MODEL
_parse_args() {
  args_init
  args_value OUTPUT "" --output -o
  args_value MODEL "$AI_MODEL" --model
  # Git hook interface: $1 = commit message file, $2 = message source, $3 = SHA
  args_positional HOOK_FILE HOOK_SOURCE HOOK_SHA
  args_rest # extra arguments are ignored

  if ! parse_args "$@"; then
    echo "Error: ${ARGS_ERROR}" >&2
    return 1
  fi

  # --output wins over the message file passed by git
  OUTPUT_FILE="${OPTIONS[OUTPUT]:-${OPTIONS[HOOK_FILE]:-$OUTPUT_FILE}}"
  AI_MODEL="${OPTIONS[MODEL]}"
}

##
# @description Check if an existing commit message is present in file
# Filters out comment lines (starting with #) and empty lines, then checks for content.
# Reading stops at git's scissors line (`# ` + 24 dashes + ` >8 ` + 24 dashes) written by
# `git commit -v`: it and everything below it (the diff) are not part of the message.
# Only the exact line cuts; a trailing CR (CRLF files) is ignored when matching.
# @arg $1 string Path to commit message file
# @return 0 If file exists and non-comment, non-empty content found above the scissors line
# @return 1 If file not found, or only comments/empty lines found above the scissors line
# @example
#   if has_existing_message ".git/COMMIT_EDITMSG"; then
#     echo "Message already exists"
#   fi
has_existing_message() {
  local file="$1"

  # Fail safely if file does not exist
  if [[ ! -f $file ]]; then
    return 1
  fi

  awk -v cut="# ------------------------ >8 ------------------------" '
    { sub(/\r$/, "") }
    $0 == cut { exit }
    $0 !~ /^[[:space:]]*(#|$)/ { found = 1 }
    END { exit !found }
  ' "$file"
}

##
# @description Build context block with recent git logs and staged diff
# Provides AI with repository context to make informed commit messages
# @stdout Formatted context block with clear delimiters
# @return 0 Always succeeds (includes fallback messages if git commands fail)
# @example
#   context=$(make_context_block)
#   echo "$context" | claude -p
make_context_block() {
  echo ""
  echo "===== GIT LOGS ====="
  git log --oneline -10 || echo "No logs available."
  echo ""

  echo "===== GIT DIFF ====="
  git diff --cached || echo "No diff available."
  echo "===== END DIFF ====="
}

##
# @description Set AI command array for specified model
#
# **Design Contract:**
# - Maps model names to provider CLI commands
# - Populates global AI_COMMAND array (not echo output)
# - Array format: (command arg1 arg2 ... )
# - Supports piped stdin: ... | "${AI_COMMAND[@]}"
#
# **Supported Providers:**
# - OpenAI (gpt-*, o1-*) -> codex exec -s read-only --color never --model <model>
# - Anthropic (claude-*, haiku, sonnet, opus, fable) -> claude -p --tools Read,Grep,Glob --strict-mcp-config --model <model>
# - Copilot (copilot/model) -> copilot --model <model>
# - OpenCode (provider/model) -> opencode run --model <model>
#
# **Safety Notes:**
# - Uses array expansion, NOT eval (shell injection safe)
# - All model names validated before array creation
# - Unknown models exit with error
#
# @arg $1 string AI model name (default: ${DEFAULT_AI_MODEL})
# @return 0 If model is supported and AI_COMMAND is set
# @return 1 If model is unsupported
# @global AI_COMMAND Array populated with (command arg1 arg2 ...)
# @example
#   get_model_command "claude-sonnet-4-5"
#   echo "data" | "${AI_COMMAND[@]}"
#
#   get_model_command "gpt-5" || { echo "Error"; exit 1; }
get_model_command() {
  local model="${1:-${DEFAULT_AI_MODEL}}"

  case "$model" in
    # OpenAI models
    gpt-* | o1-*)
      AI_COMMAND=("codex" "exec" "-s" "read-only" "--color" "never" "--model" "${model}")
      ;;

    # Anthropic (Claude) models
    claude-* | haiku | sonnet | opus | fable)
      # execute claude with no-mcp and read-only tools (mirrors codex -s read-only):
      # the staged diff is untrusted input, so the generator must not write
      AI_COMMAND=("claude" "-p" "--tools" "Read,Grep,Glob" "--strict-mcp-config" "--mcp-config" '{"mcpServers":{}}' "--model" "${model}")
      ;;

    # Copilot models (copilot/model format)
    copilot/*)
      local copilot_model="${model#copilot/}"
      AI_COMMAND=("copilot" "--model" "${copilot_model}")
      ;;

    # OpenCode models (provider/model format)
    */*)
      AI_COMMAND=("opencode" "run" "--model" "${model}")
      ;;

    # Unsupported model
    *)
      echo "Error: Unsupported model: ${model}" >&2
      return 1
      ;;
  esac
}

##
# @description Print the lines from the first line matching $2 to the next line matching $3,
#              without those two lines. A block whose closing line is missing is truncated,
#              so nothing is printed for it
# @arg $1 string Text to search
# @arg $2 string Opening line (sed -E regex, without "/")
# @arg $3 string Closing line (sed -E regex, without "/")
# @stdout Lines between the two markers
# @return 0 Always
_block_between() {
  local block
  block=$(echo "$1" | sed -nE "/$2/,/$3/p")
  if grep -qE "$3" <<< "${block##*$'\n'}"; then
    sed '1d;$d' <<< "$block"
  fi
}

##
# @description Extract the commit message from an AI reply.
#              Anything up to an echoed "===== END DIFF =====" line is skipped. The message is taken
#              from between the header and footer markers (optionally backtick-wrapped),
#              or else from a ```text, ```yaml or plain ``` code block
# @arg $1 string AI reply without CR
# @stdout Commit message; nothing when the reply holds no complete one
# @return 0 Always
_extract_commit_message() {
  local reply="$1"
  if grep -q "^===== END DIFF =====$" <<< "$reply"; then
    reply=$(echo "$reply" | sed -n '/^===== END DIFF =====$/,$p' | sed '1d')
  fi

  local message
  # shellcheck disable=SC2016
  message=$(_block_between "$reply" '^`?=== commit header ===`?' '^`?=== commit footer ===`?')
  if [[ -z $message ]]; then
    # shellcheck disable=SC2016
    message=$(_block_between "$reply" '^```(text|yaml)?$' '^```$')
  fi

  if [[ -n $message ]]; then
    echo "$message"
  fi
}

##
# @description Generate commit message using configured AI model
#
# **Execution Contract:**
# 1. Loads the template at AGENT_TEMPLATE_PATH (relative to the cwd); a missing,
#    unreadable or non-regular path stops generation before the AI is called
# 2. Appends git context (logs + diff) as AI input
# 3. Pipes combined input to AI command
# 4. Extracts message with _extract_commit_message()
# 5. Validates markers exist and message is non-empty
#
# **Input Format to AI:**
#   cat template.md | cat logs | cat diff | <AI_COMMAND>
#
# **Supported Output Formats:**
#   Format 1 (Header markers - traditional):
#     === commit header ===
#     <commit message here>
#     === commit footer ===
#
#   Format 2 (Markdown code block - fallback):
#     ```text
#     <commit message here>
#     ```
#
# Execution flow:
#   Template + Context -> AI -> Try Markers -> Fallback to Code Block -> Return
#
# @arg $1 string Optional test message (for testing/debugging only)
# @return 0 If generation and validation succeeds
# @return 1 If model setup fails, the template is missing or unreadable, markers missing, or message empty
# @stdout Generated Conventional Commits format message
# @stderr Error message naming AGENT_TEMPLATE_PATH when the template cannot be read
# @global AI_MODEL Used to determine AI command
# @global AI_COMMAND Populated by get_model_command()
# @example
#   commit_msg=$(generate_commit_message) || exit 1
#   echo "$commit_msg"
#
#   # For testing with mock message
#   generate_commit_message "fix: test message" || exit 1
generate_commit_message() {
  local test_message="${1:-}"

  # Return test message if provided (for testing purposes)
  if [[ -n $test_message ]]; then
    echo "${test_message}"
    return 0
  fi

  # Set up AI command for the configured model
  get_model_command "${AI_MODEL}" || return 1

  if [[ ! -f $AGENT_TEMPLATE_PATH || ! -r $AGENT_TEMPLATE_PATH ]]; then
    echo "Error: commit message template not found or unreadable: ${AGENT_TEMPLATE_PATH}" >&2
    return 1
  fi

  local diff_output

  diff_output=$({
    cat "$AGENT_TEMPLATE_PATH" || exit 1
    echo ""
    make_context_block
  }) || return 1

  local full_output

  full_output=$(echo "$diff_output" | "${AI_COMMAND[@]}") || return 1
  # a CRLF reply would miss the $-anchored patterns and leak CR into the message
  full_output=${full_output//$'\r'/}

  local extracted_msg
  extracted_msg=$(_extract_commit_message "$full_output")

  if [[ -z $extracted_msg ]]; then
    echo "Error: commit message not found in AI output" >&2
    echo 'Expected format: either === commit header === markers or ```text code blocks' >&2
    echo "Debug output:" >&2
    echo "$full_output" >&2
    return 1
  fi

  echo "$extracted_msg"
}

##
# @description Output commit message to stdout or write to file
# Handles both interactive (stdout) and Git hook (file) output modes
# @arg $1 string Commit message content
# @return 0 Always succeeds
# @stdout Commit message (if OUTPUT_FILE is empty)
# @stderr Status message (if outputting to file)
# @global OUTPUT_FILE Output file path (empty means stdout)
# @example
#   output_commit_message "$commit_msg"
output_commit_message() {
  local commit_msg="$1"

  if [[ -z $OUTPUT_FILE ]]; then
    # Output to stdout (interactive mode)
    echo "$commit_msg"
  else
    # Write to file (Git hook mode)
    rm -f "${OUTPUT_FILE}"
    echo "${commit_msg}" > "${OUTPUT_FILE}"
    echo "[OK] Commit message written to $OUTPUT_FILE" >&2
  fi
}

# ============================================================================
# Main Execution
# ============================================================================

if [[ ${BASH_SOURCE[0]} == "${0}" ]]; then
  cd "$REPO_ROOT"

  # Parse command-line options
  _parse_args "$@" || exit 1

  if [[ ${OPTIONS[SHOW_HELP]} == true ]]; then
    display_help
    exit 0
  fi

  # Check for existing message in Git buffer mode
  # Skip generation if commit message was previously generated
  if [[ -n $OUTPUT_FILE && -f $OUTPUT_FILE ]]; then
    if has_existing_message "$OUTPUT_FILE"; then
      echo "[OK] Detected existing Git-generated commit message. Skipping generation." >&2
      exit 0
    fi
  fi

  # Generate commit message
  commit_msg=$(generate_commit_message) || exit 1

  # Output commit message
  output_commit_message "$commit_msg"
fi
