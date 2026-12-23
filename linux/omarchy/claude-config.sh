#!/usr/bin/env bash
# claude-config.sh — Claude Code config for this machine (mirrors the live layout).
# Reality: ~/.claude is a thin edge over the helm vault. Its links point into
# ~/helm/03-rai and ~/helm/12-system/engine ({hooks,skills,agents,harness}); the only real local
# files are keybindings.json, themes/, the credentials, and settings.local.json. The Context7 MCP
# server is registered at user scope in ~/.claude.json, and the status line is the claude-hud plugin.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CLAUDE="$HOME/.claude"
RAI="$HOME/helm/03-rai"
ENGINE="$HOME/helm/12-system/engine"

# Prepare $dest for a direct vault symlink without clobbering real files or non-vault symlinks.
ensure_linkable_dir() {
    local dest="$1"
    local entry target
    if [ -L "$dest" ]; then
        target="$(readlink "$dest")"
        case "$target" in
            "$HOME/helm/"*) return 0 ;;
            *)
                echo "  !! $dest links outside ~/helm ($target); move it out, then re-run." >&2
                return 1
                ;;
        esac
    fi
    if [ -d "$dest" ]; then
        if [ -n "$(find "$dest" -mindepth 1 ! -type l -print -quit)" ]; then
            echo "  !! $dest holds real files; move them out, then re-run." >&2
            return 1
        fi
        while IFS= read -r -d '' entry; do
            target="$(readlink "$entry")"
            case "$target" in
                "$HOME/helm/"*) ;;
                *)
                    echo "  !! $dest holds non-vault symlink $entry -> $target; move it out, then re-run." >&2
                    return 1
                    ;;
            esac
        done < <(find "$dest" -mindepth 1 -type l -print0)
        rm -rf "$dest"
    elif [ -e "$dest" ]; then
        echo "  !! $dest is a real file; move it out, then re-run." >&2
        return 1
    fi
}

# Sync each skill folder from $src into a real local $dest dir, keeping tool-owned files (synced/,
# .trash/, .system/) and non-vault symlinks (omarchy*, user skills) intact while pruning stale vault links.
sync_vault_skills() {
    local src="$1"
    local dest="$2"
    local existing target skill name
    if [ -L "$dest" ]; then
        target="$(readlink "$dest")"
        case "$target" in
            "$HOME/helm/"*) rm "$dest" ;;
            *)
                echo "  !! $dest links outside ~/helm ($target); move it out, then re-run." >&2
                return 1
                ;;
        esac
    fi
    mkdir -p "$dest"
    for existing in "$dest"/*; do
        [ -L "$existing" ] || continue
        target="$(readlink "$existing")"
        case "$target" in
            "$HOME/helm/11-domain/"*|"$HOME/helm/03-rai/skills/"*)
                rm "$existing"
                ;;
            "$src/"*)
                [ -d "$target" ] || rm "$existing"
                ;;
        esac
    done
    [ -d "$src" ] || return 0
    for skill in "$src"/*/; do
        [ -d "$skill" ] || continue
        name="$(basename "$skill")"
        if [ -L "$dest/$name" ]; then
            target="$(readlink "$dest/$name")"
            case "$target" in
                "$HOME/helm/"*) ;;
                *)
                    echo "  !! $dest/$name links outside ~/helm ($target); skipping vault skill link." >&2
                    continue
                    ;;
            esac
        elif [ -e "$dest/$name" ]; then
            echo "  !! $dest/$name is a real path; skipping vault skill link." >&2
            continue
        fi
        ln -sfn "${skill%/}" "$dest/$name"
    done
}

mkdir -p "$CLAUDE/themes"

if [ ! -d "$RAI" ] || [ ! -d "$ENGINE" ]; then
    echo "  !! $RAI or $ENGINE missing — clone helm first (bootstrap.sh does this)."
    exit 1
fi

# Symlinks into the vault (flat engine layout).
ln -sfn "$ENGINE/hooks"                  "$CLAUDE/hooks"
# Job scripts and the git credential helper name these paths; `omarchy update` removed them on 2026-11-05.
mkdir -p "$HOME/.local/bin"
for tool in claude gh; do ln -sfn "$HOME/.local/share/mise/shims/$tool" "$HOME/.local/bin/$tool"; done
# Claude Code owns ~/.claude/skills (claude.ai sync writes there): keep it a real dir and sync vault skill links.
sync_vault_skills "$ENGINE/skills"       "$CLAUDE/skills"
ensure_linkable_dir                      "$CLAUDE/agents"
ln -sfn "$ENGINE/agents"                 "$CLAUDE/agents"
ln -sfn "$ENGINE/harness/claude-code/user-instructions.md"              "$CLAUDE/CLAUDE.md"
ln -sfn "$ENGINE/harness/claude-code/settings.json"   "$CLAUDE/settings.json"
# ~/.claude/output-styles stays a real dir. A path that is not ours is reported and left alone.
STYLE="$ENGINE/harness/claude-code/output-styles/rai.md"
STYLE_LINK="$CLAUDE/output-styles/rai.md"
style_linked=",output-styles/rai.md"
if [ -L "$CLAUDE/output-styles" ]; then
    echo "  !! $CLAUDE/output-styles is a link; skipping the output style link." >&2
    style_linked=""
elif [ -L "$STYLE_LINK" ]; then
    if [ "$(readlink "$STYLE_LINK")" != "$STYLE" ]; then
        echo "  !! $STYLE_LINK links elsewhere ($(readlink "$STYLE_LINK")); skipping the output style link." >&2
        style_linked=""
    fi
elif [ -e "$STYLE_LINK" ]; then
    echo "  !! $STYLE_LINK is a real path; skipping the output style link." >&2
    style_linked=""
else
    mkdir -p "$CLAUDE/output-styles"
    ln -sfn "$STYLE" "$STYLE_LINK"
fi
echo "  ~/.claude/{hooks,skills,agents,CLAUDE.md,settings.json$style_linked} -> helm/12-system/engine"

# Auto-memory belongs to Claude Code, which keeps its own folder per project. Older installs linked
# helm's folder into the vault: drop that link so the tool makes a real folder again.
MEM="$CLAUDE/projects/-home-abdullah-helm/memory"
if [ -L "$MEM" ]; then
    rm "$MEM"
    echo "  removed the old auto-memory link: ~/.claude/projects/-home-abdullah-helm/memory"
fi

# Context7 MCP server at user scope (~/.claude.json, where Claude Code reads MCP servers).
# Idempotent: skipped when already registered.
if command -v claude >/dev/null 2>&1; then
    claude mcp get context7 >/dev/null 2>&1 || claude mcp add --scope user context7 -- npx -y @upstash/context7-mcp@latest
    echo "  context7 MCP registered at user scope (~/.claude.json)"
else
    echo "  claude is not on PATH yet: re-run this script after installing it to register Context7."
fi

# Real local files.
cp "$HERE/claude/keybindings.json"       "$CLAUDE/keybindings.json"
cp "$HERE/claude/themes/dim-select.json" "$CLAUDE/themes/dim-select.json"
if [ ! -f "$CLAUDE/settings.local.json" ]; then
    cp "$HERE/claude/settings.local.json" "$CLAUDE/settings.local.json"
    echo "  ~/.claude/settings.local.json (seeded)"
fi

# pi + opencode edges (same vault).
mkdir -p "$HOME/.pi/agent/extensions"
ln -sfn "$RAI/AGENTS.md"                "$HOME/.pi/agent/AGENTS.md"
ln -sfn "$ENGINE/harness/pi/rai-bridge.ts" "$HOME/.pi/agent/extensions/rai-bridge.ts"
[ -L "$HOME/.pi/agent/prompts" ] && rm "$HOME/.pi/agent/prompts"
sync_vault_skills "$ENGINE/skills"      "$HOME/.pi/agent/skills"
ensure_linkable_dir                     "$HOME/.pi/agent/agents"
ln -sfn "$ENGINE/agents"                "$HOME/.pi/agent/agents"
ln -sfn "$HERE/pi/models.json"         "$HOME/.pi/agent/models.json"   # Ollama cloud models
ln -sfn "$HERE/pi/mcp.json"            "$HOME/.pi/agent/mcp.json"      # Context7, as in ~/.claude.json
# Merge portable defaults: model, the Ctrl+P scope (sol + Ollama, no pay-per-use OpenRouter) and
# a filter that hides everything in ~/.pi/agent/skills (Omarchy migrations drop stock links there).
# Keep this machine's packages, theme and device ID.
PI_SETTINGS="$HOME/.pi/agent/settings.json"
if [ -f "$PI_SETTINGS" ]; then
    PI_SETTINGS_TMP="$(mktemp "$HOME/.pi/agent/settings.XXXXXX")"
    jq --slurpfile defaults "$HERE/pi/settings.json" '. * $defaults[0]' \
        "$PI_SETTINGS" > "$PI_SETTINGS_TMP"
    mv "$PI_SETTINGS_TMP" "$PI_SETTINGS"
else
    install -m 0600 "$HERE/pi/settings.json" "$PI_SETTINGS"
fi
# Omarchy links every harness to ~/.agents/AGENTS.md (omarchy-agent-instructions). It skips a link
# that already reaches the same file, so pi and opencode keep theirs.
mkdir -p "$HOME/.agents"
sync_vault_skills "$ENGINE/skills"      "$HOME/.agents/skills"
ln -sfn "$RAI/AGENTS.md"                "$HOME/.agents/AGENTS.md"
echo "  ~/.pi/agent/AGENTS.md -> helm/03-rai; extensions/rai-bridge.ts,{skills,agents} & ~/.agents/skills -> helm/12-system/engine; {models,mcp}.json -> dev-env"
mkdir -p "$HOME/.config/opencode/plugin"
ln -sfn "$RAI/AGENTS.md"                "$HOME/.config/opencode/AGENTS.md"
ln -sfn "$ENGINE/harness/opencode/rai.ts"  "$HOME/.config/opencode/plugin/rai.ts"
sync_vault_skills "$ENGINE/skills"      "$HOME/.config/opencode/skills"
ensure_linkable_dir                     "$HOME/.config/opencode/agents"
ln -sfn "$ENGINE/agents"                "$HOME/.config/opencode/agents"
echo "  ~/.config/opencode/AGENTS.md -> helm/03-rai; {plugin/rai.ts,skills,agents} -> helm/12-system/engine"
AGY_PLUGIN="$HOME/.gemini/config/plugins/rai"
mkdir -p "$AGY_PLUGIN"
ln -sfn "$RAI/AGENTS.md"                "$HOME/.gemini/GEMINI.md"
ln -sfn "$ENGINE/harness/agy/plugin.json"  "$AGY_PLUGIN/plugin.json"
ln -sfn "$ENGINE/harness/agy/hooks.json"   "$AGY_PLUGIN/hooks.json"
ensure_linkable_dir                     "$AGY_PLUGIN/skills"
ln -sfn "$ENGINE/skills"                "$AGY_PLUGIN/skills"
ensure_linkable_dir                     "$AGY_PLUGIN/agents"
ln -sfn "$ENGINE/agents"                "$AGY_PLUGIN/agents"
"$ENGINE/harness/agy/agy-hook.py" render-rules "$AGY_PLUGIN" || true   # agy re-renders at its first turn anyway
echo "  ~/.gemini/GEMINI.md -> helm/03-rai; config/plugins/rai/{plugin.json,hooks.json,skills,agents} -> helm/12-system/engine"
mkdir -p "$HOME/.codex"
ln -sfn "$ENGINE/harness/codex/hooks.json" "$HOME/.codex/hooks.json"
sync_vault_skills "$ENGINE/skills"      "$HOME/.codex/skills"
# Codex subagents are TOML files in a real ~/.codex/agents/ dir, rendered from $ENGINE/agents.
if [ -L "$HOME/.codex/agents" ]; then
    case "$(readlink "$HOME/.codex/agents")" in
        "$HOME/helm/"*) rm "$HOME/.codex/agents" ;;
        *)
            echo "  !! $HOME/.codex/agents links outside ~/helm; move it out, then re-run." >&2
            exit 1
            ;;
    esac
fi
mkdir -p "$HOME/.codex/agents"
"$ENGINE/harness/codex/sync-agents.py" --source "$ENGINE/agents" --target "$HOME/.codex/agents"
grep -q '^\[mcp_servers.context7\]' "$HOME/.codex/config.toml" 2>/dev/null \
  || codex mcp add context7 -- npx -y @upstash/context7-mcp@latest   # context7 in every harness
echo "  ~/.codex/{hooks.json,skills} -> helm/12-system/engine; ~/.codex/agents/*.toml rendered (start codex once and trust the changed file)"

echo "  Claude config done. Run 'claude' once to authenticate (browser login),"
echo "  then: claude plugin marketplace add jarrodwatts/claude-hud && claude plugin install claude-hud@claude-hud"
