# claude-code-statusline-alansauce

A two-line statusline plugin for Claude Code that shows everything you need at a glance.

![statusline screenshot](image.png)

## What it shows

**Line 1** - Identity and context:
- Username and working directory
- Active model name
- Context window usage (percentage and token counts)
- CLAUDE.md file count, Rules count, MCP server count, Hooks count

**Line 2** - Usage and environment:
- 5-hour API usage with reset countdown (Pro/Max/Team)
- Weekly API usage with reset countdown (Pro/Max/Team)
- Session duration
- Git branch and file status (staged, modified, untracked)

## Installation

### Via Claude Code Plugin Marketplace

```
/plugin marketplace add weihaog1/claude-code-statusline-alansauce
/plugin install claude-code-statusline-alansauce
/claude-code-statusline-alansauce:setup
```

### Manual Installation

1. Clone this repo:
   ```bash
   git clone https://github.com/weihaog1/claude-code-statusline-alansauce.git ~/.claude/plugins/claude-code-statusline-alansauce
   ```

2. Add to `~/.claude/settings.json`:
   ```json
   {
     "statusLine": {
       "type": "command",
       "command": "bash ~/.claude/plugins/claude-code-statusline-alansauce/statusline.sh",
       "padding": 0
     }
   }
   ```

3. Restart Claude Code.

## Dependencies

- `bash` (4.0+)
- `jq` - JSON processor
- `curl` - for API usage fetching
- `git` - for branch/status display

### Installing jq

| Platform | Command |
|----------|---------|
| macOS | `brew install jq` |
| Debian/Ubuntu | `sudo apt install jq` |
| Fedora | `sudo dnf install jq` |
| Arch | `sudo pacman -S jq` |
| Windows (Chocolatey) | `choco install jq` |
| Windows (Scoop) | `scoop install jq` |

## Platform Support

| Platform | Credentials Source | Status |
|----------|-------------------|--------|
| macOS | Keychain (`security` command) | Supported |
| Linux | `~/.claude/.credentials.json` | Supported |
| WSL | `~/.claude/.credentials.json` | Supported |
| Git Bash (Windows) | `~/.claude/.credentials.json` | Supported |

## API Usage Display

The statusline fetches rate limit data from the Anthropic API for Pro/Max/Team subscribers. This requires OAuth credentials (automatic if you're logged in via `claude` CLI). API key users will see "N/A" for usage fields.

## License

MIT
