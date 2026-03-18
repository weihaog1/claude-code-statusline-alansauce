#!/bin/bash
# Claude Code status line script
# Receives JSON via stdin, outputs formatted status line with colors

read -r input

# Parse JSON fields using jq
user="${USER:-$(whoami)}"
cwd=$(echo "$input" | jq -r '.cwd // .workspace.current_dir // ""')
# Use current_usage for actual context window, fall back to total if not available
current_input=$(echo "$input" | jq -r '.context_window.current_usage.input_tokens // 0')
current_output=$(echo "$input" | jq -r '.context_window.current_usage.output_tokens // 0')
cache_creation=$(echo "$input" | jq -r '.context_window.current_usage.cache_creation_input_tokens // 0')
cache_read=$(echo "$input" | jq -r '.context_window.current_usage.cache_read_input_tokens // 0')
context_window=$(echo "$input" | jq -r '.context_window.context_window_size // 0')
used_percentage=$(echo "$input" | jq -r '.context_window.used_percentage // 0')
session_id=$(echo "$input" | jq -r '.session_id // ""')
total_duration_ms=$(echo "$input" | jq -r '.cost.total_duration_ms // 0')
model_name=$(echo "$input" | jq -r '.model.display_name // .model.id // "Unknown"')

# Replace ~ with $HOME for full path
if [[ "$cwd" == "~"* ]]; then
  cwd="${HOME}${cwd:1}"
fi

# Shortened display path (replace $HOME with ~)
display_cwd="$cwd"
if [[ "$display_cwd" == "$HOME"* ]]; then
  display_cwd="~${display_cwd#$HOME}"
fi

# Calculate session time from total_duration_ms or transcript file mtime
if [[ "$total_duration_ms" -gt 0 ]]; then
  session_seconds=$((total_duration_ms / 1000))
  session_hours=$((session_seconds / 3600))
  session_minutes=$(((session_seconds % 3600) / 60))
  session_secs=$((session_seconds % 60))
  if [[ "$session_hours" -gt 0 ]]; then
    session_time="${session_hours}h${session_minutes}m"
  else
    session_time="${session_minutes}m${session_secs}s"
  fi
else
  # Fallback: try to get session start from transcript file
  transcript_path=$(echo "$input" | jq -r '.transcript_path // ""')
  if [[ -n "$transcript_path" && -f "$transcript_path" ]]; then
    # Get file creation time (macOS)
    file_birth=$(stat -f %B "$transcript_path" 2>/dev/null || echo "0")
    if [[ "$file_birth" -gt 0 ]]; then
      current_epoch=$(date +%s)
      session_seconds=$((current_epoch - file_birth))
      session_hours=$((session_seconds / 3600))
      session_minutes=$(((session_seconds % 3600) / 60))
      if [[ "$session_hours" -gt 0 ]]; then
        session_time="${session_hours}h${session_minutes}m"
      else
        session_time="${session_minutes}m"
      fi
    else
      session_time="N/A"
    fi
  else
    session_time="N/A"
  fi
fi

# Get current time
current_time=$(date +"%H:%M:%S")

# Get git information (skip locks for safety)
git_info=""
if git -C "$cwd" rev-parse --git-dir > /dev/null 2>&1; then
  branch=$(git -C "$cwd" --no-optional-locks branch --show-current 2>/dev/null || echo "detached")

  # Get git status counts
  git_status=""
  if [[ -n "$branch" ]]; then
    modified=$(git -C "$cwd" --no-optional-locks diff --name-only 2>/dev/null | wc -l | tr -d ' ')
    staged=$(git -C "$cwd" --no-optional-locks diff --cached --name-only 2>/dev/null | wc -l | tr -d ' ')
    untracked=$(git -C "$cwd" --no-optional-locks ls-files --others --exclude-standard 2>/dev/null | wc -l | tr -d ' ')

    status_parts=()
    [[ "$staged" -gt 0 ]] && status_parts+=("Committed:${staged}")
    [[ "$modified" -gt 0 ]] && status_parts+=("Staged:${modified}")
    [[ "$untracked" -gt 0 ]] && status_parts+=("Edited:${untracked}")

    if [[ ${#status_parts[@]} -gt 0 ]]; then
      git_status=" [$(IFS=,; echo "${status_parts[*]}")]"
    fi
  fi

  git_info="($branch)${git_status}"
else
  git_info="(not a git repo)"
fi

# Calculate current context tokens (input + output + cache)
current_tokens=$((current_input + current_output + cache_creation + cache_read))

# Use provided used_percentage for accuracy (it accounts for internal calculations)
context_pct=$(printf "%.0f" "$used_percentage" 2>/dev/null || echo "0")

# Function to format tokens as "Xk" (rounded up)
format_tokens_k() {
  local tokens=$1
  if [[ "$tokens" -le 0 ]]; then
    echo "0k"
  else
    # Round up: (tokens + 999) / 1000
    local k=$(( (tokens + 999) / 1000 ))
    echo "${k}k"
  fi
}

current_tokens_k=$(format_tokens_k "$current_tokens")
context_window_k=$(format_tokens_k "$context_window")

# Convert ISO 8601 timestamp to countdown string (e.g., "1h 30m", "45m")
format_reset_countdown() {
  local reset_iso="$1"
  if [[ -z "$reset_iso" || "$reset_iso" == "null" ]]; then
    echo ""
    return
  fi
  # Parse ISO date to epoch - API returns UTC timestamps
  local cleaned="${reset_iso%%.*}"
  cleaned="${cleaned%Z}"
  cleaned="${cleaned%%+*}"
  local reset_epoch
  reset_epoch=$(TZ=UTC date -jf "%Y-%m-%dT%H:%M:%S" "$cleaned" +%s 2>/dev/null)
  if [[ -z "$reset_epoch" || "$reset_epoch" -le 0 ]]; then
    echo ""
    return
  fi
  local now_epoch
  now_epoch=$(date +%s)
  local diff=$((reset_epoch - now_epoch))
  if [[ "$diff" -le 0 ]]; then
    echo ""
    return
  fi
  local days=$((diff / 86400))
  local hours=$(((diff % 86400) / 3600))
  local mins=$(((diff % 3600) / 60))
  if [[ "$days" -gt 0 ]]; then
    echo "${days}d ${hours}h"
  elif [[ "$hours" -gt 0 ]]; then
    echo "${hours}h ${mins}m"
  else
    echo "${mins}m"
  fi
}

# Fetch usage limits from Anthropic API with caching
USAGE_CACHE_DIR="/tmp/claude"
USAGE_CACHE_FILE="${USAGE_CACHE_DIR}/statusline-usage-cache.json"
USAGE_CACHE_TTL=300  # 5 minutes

usage_5hr="5hr: N/A"
usage_weekly="weekly: N/A"

# Check if cache is still fresh (returns 0 if valid)
cache_is_fresh() {
  [[ -f "$USAGE_CACHE_FILE" ]] || return 1
  local cache_mtime
  cache_mtime=$(stat -f %m "$USAGE_CACHE_FILE" 2>/dev/null || echo 0)
  local now
  now=$(date +%s)
  local age=$(( now - cache_mtime ))
  [[ "$age" -lt "$USAGE_CACHE_TTL" ]]
}

# Parse usage JSON and set usage_5hr / usage_weekly variables
parse_usage_json() {
  local json="$1"
  [[ -z "$json" ]] && return 1

  local five_hr_util
  five_hr_util=$(echo "$json" | jq -r '.five_hour.utilization // empty' 2>/dev/null)
  if [[ -n "$five_hr_util" && "$five_hr_util" != "null" ]]; then
    local five_hr_pct
    five_hr_pct=$(printf "%.0f" "$five_hr_util" 2>/dev/null)
    local five_hr_reset_iso
    five_hr_reset_iso=$(echo "$json" | jq -r '.five_hour.resets_at // empty' 2>/dev/null)
    local five_hr_countdown
    five_hr_countdown=$(format_reset_countdown "$five_hr_reset_iso")
    if [[ -n "$five_hr_countdown" ]]; then
      usage_5hr="5hr: ${five_hr_pct:-0}% (resets ${five_hr_countdown})"
    else
      usage_5hr="5hr: ${five_hr_pct:-0}%"
    fi
  fi

  local weekly_util
  weekly_util=$(echo "$json" | jq -r '.seven_day.utilization // empty' 2>/dev/null)
  if [[ -n "$weekly_util" && "$weekly_util" != "null" ]]; then
    local weekly_pct
    weekly_pct=$(printf "%.0f" "$weekly_util" 2>/dev/null)
    local weekly_reset_iso
    weekly_reset_iso=$(echo "$json" | jq -r '.seven_day.resets_at // empty' 2>/dev/null)
    local weekly_countdown
    weekly_countdown=$(format_reset_countdown "$weekly_reset_iso")
    if [[ -n "$weekly_countdown" ]]; then
      usage_weekly="weekly: ${weekly_pct:-0}% (resets ${weekly_countdown})"
    else
      usage_weekly="weekly: ${weekly_pct:-0}%"
    fi
  fi
}

# Try cached data first, fetch from API only if stale
if cache_is_fresh; then
  parse_usage_json "$(cat "$USAGE_CACHE_FILE" 2>/dev/null)"
elif command -v curl &> /dev/null && command -v security &> /dev/null; then
  creds_raw=$(security find-generic-password -s "Claude Code-credentials" -a "$USER" -w 2>/dev/null)
  if [[ -n "$creds_raw" ]]; then
    access_token=$(echo "$creds_raw" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
    if [[ -n "$access_token" ]]; then
      usage_json=$(curl -s --max-time 3 \
        -H "Authorization: Bearer $access_token" \
        -H "Accept: application/json" \
        -H "Content-Type: application/json" \
        -H "anthropic-beta: oauth-2025-04-20" \
        "https://api.anthropic.com/api/oauth/usage" 2>/dev/null)

      # Check if response is valid (has utilization data, not an error)
      if echo "$usage_json" | jq -e '.five_hour.utilization' &>/dev/null; then
        # Atomic write: mktemp + mv
        mkdir -p "$USAGE_CACHE_DIR"
        tmp_file=$(mktemp "${USAGE_CACHE_DIR}/usage.XXXXXX")
        echo "$usage_json" > "$tmp_file"
        mv -f "$tmp_file" "$USAGE_CACHE_FILE"
        parse_usage_json "$usage_json"
      elif [[ -f "$USAGE_CACHE_FILE" ]]; then
        # API failed (429, timeout, etc.) - fall back to stale cache
        parse_usage_json "$(cat "$USAGE_CACHE_FILE" 2>/dev/null)"
        # Append "(stale)" indicator if data is old
        usage_5hr="${usage_5hr} [cached]"
        usage_weekly="${usage_weekly} [cached]"
      fi
    fi
  fi
fi

# ANSI color codes
RESET='\033[0m'
BOLD='\033[1m'
DIM='\033[2m'
# Foreground
RED='\033[31m'
GREEN='\033[32m'
YELLOW='\033[33m'
BLUE='\033[34m'
MAGENTA='\033[35m'
CYAN='\033[36m'
WHITE='\033[37m'
# Bright variants
BR_GREEN='\033[92m'
BR_CYAN='\033[96m'
BR_YELLOW='\033[93m'
BR_MAGENTA='\033[95m'
BR_BLUE='\033[94m'

# Format context percentage with color based on usage
if (( $(echo "$context_pct >= 80" | bc -l 2>/dev/null || echo 0) )); then
  ctx_color="${BOLD}${RED}"
elif (( $(echo "$context_pct >= 50" | bc -l 2>/dev/null || echo 0) )); then
  ctx_color="${YELLOW}"
else
  ctx_color="${BR_GREEN}"
fi

# Separators
SEP="${DIM}|${RESET}"

# Count CLAUDE.md files (user + project scope)
claude_md_count=0
[[ -f "$HOME/.claude/CLAUDE.md" ]] && ((claude_md_count++))
if [[ -n "$cwd" ]]; then
  [[ -f "$cwd/CLAUDE.md" ]] && ((claude_md_count++))
  [[ -f "$cwd/CLAUDE.local.md" ]] && ((claude_md_count++))
  [[ -f "$cwd/.claude/CLAUDE.md" ]] && ((claude_md_count++))
  [[ -f "$cwd/.claude/CLAUDE.local.md" ]] && ((claude_md_count++))
fi

# Count rules (.md files in .claude/rules/ directories)
rules_count=0
if [[ -d "$HOME/.claude/rules" ]]; then
  rules_count=$(find "$HOME/.claude/rules" -name "*.md" -type f 2>/dev/null | wc -l | tr -d ' ')
fi
if [[ -n "$cwd" && -d "$cwd/.claude/rules" ]]; then
  project_rules=$(find "$cwd/.claude/rules" -name "*.md" -type f 2>/dev/null | wc -l | tr -d ' ')
  rules_count=$((rules_count + project_rules))
fi

# Count MCP servers across valid config locations, subtract disabled ones
# Official locations per https://code.claude.com/docs/en/mcp:
#   User/local scope: ~/.claude.json (mcpServers + disabledMcpServers)
#   Project scope: $cwd/.mcp.json (disabled via $cwd/.claude/settings.local.json disabledMcpjsonServers)

_mcp_names() { [[ -f "$1" ]] && jq -r '.mcpServers // {} | keys[]' "$1" 2>/dev/null; }
_disabled() { [[ -f "$1" ]] && jq -r ".$2 // [] | .[]" "$1" 2>/dev/null; }
_count_lines() { local c; c=$(echo "$1" | grep -c . 2>/dev/null) || true; echo "${c:-0}"; }

# User-scope: ~/.claude.json servers minus disabled
user_mcp_all=$( _mcp_names "$HOME/.claude.json" | sort -u | grep . ) || true
user_mcp_disabled=$( _disabled "$HOME/.claude.json" "disabledMcpServers" | sort -u | grep . ) || true
if [[ -n "$user_mcp_disabled" && -n "$user_mcp_all" ]]; then
  user_mcp_enabled=$(comm -23 <(echo "$user_mcp_all") <(echo "$user_mcp_disabled"))
else
  user_mcp_enabled="$user_mcp_all"
fi
user_mcp_count=$(_count_lines "$user_mcp_enabled")

# Project-scope: $cwd/.mcp.json servers minus disabled
proj_mcp_count=0
if [[ -n "$cwd" ]]; then
  proj_mcp_json=$( _mcp_names "$cwd/.mcp.json" | sort -u | grep . ) || true
  proj_mcp_json_disabled=$( _disabled "$cwd/.claude/settings.local.json" "disabledMcpjsonServers" | sort -u | grep . ) || true
  if [[ -n "$proj_mcp_json_disabled" && -n "$proj_mcp_json" ]]; then
    proj_mcp_json=$(comm -23 <(echo "$proj_mcp_json") <(echo "$proj_mcp_json_disabled"))
  fi
  proj_mcp_count=$(_count_lines "$proj_mcp_json")
fi

mcp_count=$((user_mcp_count + proj_mcp_count))

# Count hooks (from settings.json at user and project scope)
hooks_count=0
if [[ -f "$HOME/.claude/settings.json" ]]; then
  user_hooks=$(jq -r '.hooks // {} | keys | length' "$HOME/.claude/settings.json" 2>/dev/null || echo 0)
  hooks_count=$((hooks_count + user_hooks))
fi
if [[ -n "$cwd" && -f "$cwd/.claude/settings.json" ]]; then
  proj_hooks=$(jq -r '.hooks // {} | keys | length' "$cwd/.claude/settings.json" 2>/dev/null || echo 0)
  hooks_count=$((hooks_count + proj_hooks))
fi
if [[ -n "$cwd" && -f "$cwd/.claude/settings.local.json" ]]; then
  local_hooks=$(jq -r '.hooks // {} | keys | length' "$cwd/.claude/settings.local.json" 2>/dev/null || echo 0)
  hooks_count=$((hooks_count + local_hooks))
fi

# --- Dynamic layout based on terminal width ---
term_width=${COLUMNS:-$(tput cols 2>/dev/null || echo 120)}

# Measure plain-text width of the 2-line layout (no ANSI codes)
plain_l1="${user}:${display_cwd} [${model_name}] ctx:${context_pct}% ${current_tokens_k}/${context_window_k} | ${claude_md_count} CLAUDE.md | ${rules_count} Rules | ${mcp_count} MCPs | ${hooks_count} Hooks"
plain_l2="${usage_5hr} | ${usage_weekly} | Session:${session_time} | ${git_info}"

if [[ ${#plain_l1} -le $term_width && ${#plain_l2} -le $term_width ]]; then
  # 2-line compact layout (wide terminal)
  config_info=" ${SEP} ${DIM}${claude_md_count} CLAUDE.md${RESET} ${SEP} ${DIM}${rules_count} Rules${RESET} ${SEP} ${DIM}${mcp_count} MCPs${RESET} ${SEP} ${DIM}${hooks_count} Hooks${RESET}"
  line1="${BR_CYAN}${BOLD}${user}${RESET}${DIM}:${RESET}${CYAN}${display_cwd}${RESET} ${BR_YELLOW}[${model_name}]${RESET} ${ctx_color}ctx:${context_pct}% ${current_tokens_k}/${context_window_k}${RESET}${config_info}"
  line2="${BR_BLUE}${usage_5hr}${RESET} ${SEP} ${BR_MAGENTA}${usage_weekly}${RESET} ${SEP} ${BR_GREEN}Session:${session_time}${RESET} ${SEP} ${BR_YELLOW}${git_info}${RESET}"
  printf "%b\n%b\n" "$line1" "$line2"
else
  # 4-line expanded layout (narrow terminal)
  line1="${BR_CYAN}${BOLD}${user}${RESET}${DIM}:${RESET}${CYAN}${display_cwd}${RESET} ${BR_YELLOW}[${model_name}]${RESET} ${ctx_color}ctx:${context_pct}% ${current_tokens_k}/${context_window_k}${RESET}"
  line2="${DIM}${claude_md_count} CLAUDE.md${RESET} ${SEP} ${DIM}${rules_count} Rules${RESET} ${SEP} ${DIM}${mcp_count} MCPs${RESET} ${SEP} ${DIM}${hooks_count} Hooks${RESET}"
  line3="${BR_BLUE}${usage_5hr}${RESET} ${SEP} ${BR_MAGENTA}${usage_weekly}${RESET}"
  line4="${BR_GREEN}Session:${session_time}${RESET} ${SEP} ${BR_YELLOW}${git_info}${RESET}"
  printf "%b\n%b\n%b\n%b\n" "$line1" "$line2" "$line3" "$line4"
fi
