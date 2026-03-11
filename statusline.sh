#!/bin/bash
# claude-code-statusline-alansauce
# Adaptive statusline for Claude Code (2 or 4 lines based on terminal width)
# Works on macOS, Linux, and Windows (Git Bash / WSL)

read -r input

# Detect platform
OS="$(uname -s)"
case "$OS" in
  Darwin*)  PLATFORM="macos" ;;
  Linux*)   PLATFORM="linux" ;;
  MINGW*|MSYS*|CYGWIN*) PLATFORM="windows" ;;
  *)        PLATFORM="linux" ;;
esac

# Parse JSON fields using jq
user="${USER:-$(whoami)}"
cwd=$(echo "$input" | jq -r '.cwd // .workspace.current_dir // ""')
current_input=$(echo "$input" | jq -r '.context_window.current_usage.input_tokens // 0')
current_output=$(echo "$input" | jq -r '.context_window.current_usage.output_tokens // 0')
cache_creation=$(echo "$input" | jq -r '.context_window.current_usage.cache_creation_input_tokens // 0')
cache_read=$(echo "$input" | jq -r '.context_window.current_usage.cache_read_input_tokens // 0')
context_window=$(echo "$input" | jq -r '.context_window.context_window_size // 0')
used_percentage=$(echo "$input" | jq -r '.context_window.used_percentage // 0')
session_id=$(echo "$input" | jq -r '.session_id // ""')
total_duration_ms=$(echo "$input" | jq -r '.cost.total_duration_ms // 0')
model_name=$(echo "$input" | jq -r '.model.display_name // .model.id // "Unknown"')

# Expand ~ to $HOME
if [[ "$cwd" == "~"* ]]; then
  cwd="${HOME}${cwd:1}"
fi

# Shortened display path (replace $HOME with ~)
display_cwd="$cwd"
if [[ "$display_cwd" == "$HOME"* ]]; then
  display_cwd="~${display_cwd#$HOME}"
fi

# --- Session time ---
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
  transcript_path=$(echo "$input" | jq -r '.transcript_path // ""')
  if [[ -n "$transcript_path" && -f "$transcript_path" ]]; then
    file_birth=0
    if [[ "$PLATFORM" == "macos" ]]; then
      file_birth=$(stat -f %B "$transcript_path" 2>/dev/null || echo "0")
    else
      file_birth=$(stat -c %W "$transcript_path" 2>/dev/null || echo "0")
      # %W returns 0 or - if birth time unavailable, fall back to mtime
      if [[ "$file_birth" == "0" || "$file_birth" == "-" ]]; then
        file_birth=$(stat -c %Y "$transcript_path" 2>/dev/null || echo "0")
      fi
    fi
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

# --- Current time ---
current_time=$(date +"%H:%M:%S")

# --- Git info ---
git_info=""
if git -C "$cwd" rev-parse --git-dir > /dev/null 2>&1; then
  branch=$(git -C "$cwd" --no-optional-locks branch --show-current 2>/dev/null || echo "detached")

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

# --- Context tokens ---
current_tokens=$((current_input + current_output + cache_creation + cache_read))
context_pct=$(printf "%.0f" "$used_percentage" 2>/dev/null || echo "0")

format_tokens_k() {
  local tokens=$1
  if [[ "$tokens" -le 0 ]]; then
    echo "0k"
  else
    local k=$(( (tokens + 999) / 1000 ))
    echo "${k}k"
  fi
}

current_tokens_k=$(format_tokens_k "$current_tokens")
context_window_k=$(format_tokens_k "$context_window")

# --- ISO 8601 countdown ---
format_reset_countdown() {
  local reset_iso="$1"
  if [[ -z "$reset_iso" || "$reset_iso" == "null" ]]; then
    echo ""
    return
  fi
  local cleaned="${reset_iso%%.*}"
  cleaned="${cleaned%Z}"
  cleaned="${cleaned%%+*}"
  local reset_epoch

  if [[ "$PLATFORM" == "macos" ]]; then
    reset_epoch=$(TZ=UTC date -jf "%Y-%m-%dT%H:%M:%S" "$cleaned" +%s 2>/dev/null)
  else
    # GNU date (Linux, Git Bash with GNU coreutils)
    reset_epoch=$(TZ=UTC date -d "${cleaned}" +%s 2>/dev/null)
  fi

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

# --- Usage API ---
usage_5hr="5hr: N/A"
usage_weekly="weekly: N/A"

get_access_token() {
  local token=""
  if [[ "$PLATFORM" == "macos" ]]; then
    # macOS keychain
    if command -v security &> /dev/null; then
      local creds_hex
      creds_hex=$(security find-generic-password -s "Claude Code-credentials" -a "$USER" -w 2>/dev/null)
      if [[ -n "$creds_hex" ]]; then
        local creds_decoded
        creds_decoded=$(echo -n "$creds_hex" | xxd -r -p 2>/dev/null)
        token=$(echo "$creds_decoded" | grep -oE 'sk-ant-[A-Za-z0-9_-]+' | head -1)
      fi
    fi
  else
    # Linux / Windows (Git Bash / WSL) - credentials file
    local creds_file="$HOME/.claude/.credentials.json"
    if [[ -f "$creds_file" ]]; then
      token=$(jq -r '.claudeAiOauth.accessToken // empty' "$creds_file" 2>/dev/null)
    fi
  fi
  echo "$token"
}

if command -v curl &> /dev/null; then
  access_token=$(get_access_token)
  if [[ -n "$access_token" ]]; then
    usage_json=$(curl -s --max-time 2 \
      -H "Authorization: Bearer $access_token" \
      -H "Accept: application/json" \
      -H "Content-Type: application/json" \
      -H "anthropic-beta: oauth-2025-04-20" \
      -H "User-Agent: claude-code-statusline-alansauce/0.1.0" \
      "https://api.anthropic.com/api/oauth/usage" 2>/dev/null)
    if [[ -n "$usage_json" ]]; then
      five_hr_util=$(echo "$usage_json" | jq -r '.five_hour.utilization // empty' 2>/dev/null)
      if [[ -n "$five_hr_util" && "$five_hr_util" != "null" ]]; then
        five_hr_pct=$(printf "%.0f" "$five_hr_util" 2>/dev/null)
        five_hr_reset_iso=$(echo "$usage_json" | jq -r '.five_hour.resets_at // empty' 2>/dev/null)
        five_hr_countdown=$(format_reset_countdown "$five_hr_reset_iso")
        if [[ -n "$five_hr_countdown" ]]; then
          usage_5hr="5hr: ${five_hr_pct:-0}% (resets ${five_hr_countdown})"
        else
          usage_5hr="5hr: ${five_hr_pct:-0}%"
        fi
      fi
      weekly_util=$(echo "$usage_json" | jq -r '.seven_day.utilization // empty' 2>/dev/null)
      if [[ -n "$weekly_util" && "$weekly_util" != "null" ]]; then
        weekly_pct=$(printf "%.0f" "$weekly_util" 2>/dev/null)
        weekly_reset_iso=$(echo "$usage_json" | jq -r '.seven_day.resets_at // empty' 2>/dev/null)
        weekly_countdown=$(format_reset_countdown "$weekly_reset_iso")
        if [[ -n "$weekly_countdown" ]]; then
          usage_weekly="weekly: ${weekly_pct:-0}% (resets ${weekly_countdown})"
        else
          usage_weekly="weekly: ${weekly_pct:-0}%"
        fi
      fi
    fi
  fi
fi

# --- ANSI colors ---
RESET='\033[0m'
BOLD='\033[1m'
DIM='\033[2m'
RED='\033[31m'
GREEN='\033[32m'
YELLOW='\033[33m'
BLUE='\033[34m'
MAGENTA='\033[35m'
CYAN='\033[36m'
WHITE='\033[37m'
BR_GREEN='\033[92m'
BR_CYAN='\033[96m'
BR_YELLOW='\033[93m'
BR_MAGENTA='\033[95m'
BR_BLUE='\033[94m'

# --- Context color ---
if (( $(echo "$context_pct >= 80" | bc -l 2>/dev/null || echo 0) )); then
  ctx_color="${BOLD}${RED}"
elif (( $(echo "$context_pct >= 50" | bc -l 2>/dev/null || echo 0) )); then
  ctx_color="${YELLOW}"
else
  ctx_color="${BR_GREEN}"
fi

SEP="${DIM}|${RESET}"

# --- Config counts ---
claude_md_count=0
[[ -f "$HOME/.claude/CLAUDE.md" ]] && ((claude_md_count++))
if [[ -n "$cwd" ]]; then
  [[ -f "$cwd/CLAUDE.md" ]] && ((claude_md_count++))
  [[ -f "$cwd/CLAUDE.local.md" ]] && ((claude_md_count++))
  [[ -f "$cwd/.claude/CLAUDE.md" ]] && ((claude_md_count++))
  [[ -f "$cwd/.claude/CLAUDE.local.md" ]] && ((claude_md_count++))
fi

rules_count=0
if [[ -d "$HOME/.claude/rules" ]]; then
  rules_count=$(find "$HOME/.claude/rules" -name "*.md" -type f 2>/dev/null | wc -l | tr -d ' ')
fi
if [[ -n "$cwd" && -d "$cwd/.claude/rules" ]]; then
  project_rules=$(find "$cwd/.claude/rules" -name "*.md" -type f 2>/dev/null | wc -l | tr -d ' ')
  rules_count=$((rules_count + project_rules))
fi

mcp_count=0
if [[ -f "$HOME/.claude/settings.json" ]]; then
  user_mcps=$(jq -r '.mcpServers // {} | keys | length' "$HOME/.claude/settings.json" 2>/dev/null || echo 0)
  mcp_count=$((mcp_count + user_mcps))
fi
if [[ -n "$cwd" && -f "$cwd/.mcp.json" ]]; then
  proj_mcps=$(jq -r '.mcpServers // {} | keys | length' "$cwd/.mcp.json" 2>/dev/null || echo 0)
  mcp_count=$((mcp_count + proj_mcps))
fi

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
