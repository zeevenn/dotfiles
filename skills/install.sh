#!/usr/bin/env bash
#
# Declarative installer, selector & uninstaller for global AI Agent skills.
# Reads `skills/Skillsfile` (catalog) and stores machine-local choices &
# managed receipts in `~/.local/state/dotfiles-skills/`.
#
# Commands:
#   skills/install.sh                  Sync (prompts on first run; reconciles installs/removals)
#   skills/install.sh select           Re-select target agents & packages interactively
#   skills/install.sh add [pkg...]     Enable & install package(s) from Skillsfile
#   skills/install.sh remove [pkg...]  Disable & uninstall package(s) on this machine
#   skills/install.sh --update         Upgrade all currently enabled packages
#   skills/install.sh --status         Show target agents, package states & versions
#   skills/install.sh --all            Non-interactive: enable all detected agents & packages

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
DOTFILES_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
SKILLSFILE="$SCRIPT_DIR/Skillsfile"

# shellcheck source=../script/lib/ui.sh
. "$DOTFILES_ROOT/script/lib/ui.sh"

STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles-skills"
SELECTION_FILE="$STATE_DIR/selection.env"
MANAGED_FILE="$STATE_DIR/managed.list"

MODE="sync"
USE_ALL=0
ACTION_ARGS=()

usage() {
  cat <<'EOF'
Usage: dot skills [command|options]

Commands:
  (default)             Sync skills for this machine (prompts on first run)
  select                Interactively choose target agents & skills
  add [pkg...]          Enable & install package(s) from Skillsfile
  remove, rm [pkg...]   Disable & uninstall package(s) from this machine
  update, -u, --update  Upgrade all enabled marketplaces, plugins, and skills
  status, list, -s, --status, -l, --list
                        Show target agents, enabled packages, and versions

Options:
  -a, --all             Enable all detected agents and all Skillsfile packages
  -f, --file <path>     Use an alternate Skillsfile
  -h, --help            Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
  install | sync)
    MODE="sync"
    ;;
  select | configure | config)
    MODE="select"
    ;;
  add)
    MODE="add"
    shift
    while [ $# -gt 0 ]; do
      case "$1" in
      -*) break ;;
      *)
        ACTION_ARGS+=("$1")
        shift
        ;;
      esac
    done
    continue
    ;;
  remove | rm | uninstall)
    MODE="remove"
    shift
    while [ $# -gt 0 ]; do
      case "$1" in
      -*) break ;;
      *)
        ACTION_ARGS+=("$1")
        shift
        ;;
      esac
    done
    continue
    ;;
  update | -u | --update)
    MODE="update"
    ;;
  status | list | -s | --status | -l | --list)
    MODE="status"
    ;;
  -a | --all)
    USE_ALL=1
    ;;
  -f | --file)
    shift
    if [ $# -eq 0 ]; then
      echo "Missing path after --file" >&2
      exit 1
    fi
    SKILLSFILE="$1"
    ;;
  -h | --help)
    usage
    exit 0
    ;;
  *)
    echo "Unknown option or command: $1" >&2
    usage >&2
    exit 1
    ;;
  esac
  shift
done

info() {
  printf "  [ \033[00;34m..\033[0m ] %s\n" "$1"
}

ok() {
  printf "  [ \033[00;32mOK\033[0m ] %s\n" "$1"
}

warn() {
  printf "  [ \033[0;33m!!\033[0m ] %s\n" "$1"
}

# ----------------------------------------------------------------------------
# Environment bootstrap (works inside non-interactive script/bootstrap shells)
# ----------------------------------------------------------------------------
for bin_dir in \
  "$HOME/.local/bin" \
  "$HOME/.npm-global/bin" \
  "$HOME/.local/share/fnm/aliases/default/bin" \
  "/opt/homebrew/bin" \
  "/usr/local/bin"; do
  if [ -d "$bin_dir" ] && [[ ":$PATH:" != *":$bin_dir:"* ]]; then
    export PATH="$bin_dir:$PATH"
  fi
done

if command -v fnm >/dev/null 2>&1 && ! command -v npx >/dev/null 2>&1; then
  eval "$(fnm env)" 2>/dev/null || true
fi

if [ -z "${HTTP_PROXY:-}" ] && [ -f "$DOTFILES_ROOT/proxy/env.local" ]; then
  # shellcheck disable=SC1091
  . "$DOTFILES_ROOT/proxy/env.local"
  if [ -n "${DOTFILES_PROXY_URL:-}" ]; then
    export HTTP_PROXY="$DOTFILES_PROXY_URL"
    export HTTPS_PROXY="$DOTFILES_PROXY_URL"
    export http_proxy="$DOTFILES_PROXY_URL"
    export https_proxy="$DOTFILES_PROXY_URL"
    export NO_PROXY="${NO_PROXY:-localhost,127.0.0.1,*.local}"
    export no_proxy="$NO_PROXY"
  fi
fi

# ----------------------------------------------------------------------------
# Detect installed agents & helper tools
# ----------------------------------------------------------------------------
DET_CLAUDE=0
DET_CODEX=0
DET_ANTIGRAVITY=0
HAS_NPX=0
HAS_JQ=0

if command -v claude >/dev/null 2>&1; then DET_CLAUDE=1; fi
if command -v codex >/dev/null 2>&1; then DET_CODEX=1; fi
if [ -d "$HOME/.gemini/antigravity" ] || command -v agy >/dev/null 2>&1; then
  DET_ANTIGRAVITY=1
fi
if command -v npx >/dev/null 2>&1; then HAS_NPX=1; fi
if command -v jq >/dev/null 2>&1; then HAS_JQ=1; fi

DETECTED_AGENTS=()
if [ "$DET_CLAUDE" -eq 1 ]; then DETECTED_AGENTS+=("claude"); fi
if [ "$DET_CODEX" -eq 1 ]; then DETECTED_AGENTS+=("codex"); fi
if [ "$DET_ANTIGRAVITY" -eq 1 ]; then DETECTED_AGENTS+=("antigravity"); fi

DEFAULT_AGENTS=()
if [ "$DET_CODEX" -eq 1 ]; then DEFAULT_AGENTS+=("codex"); fi
if [ "$DET_ANTIGRAVITY" -eq 1 ]; then DEFAULT_AGENTS+=("antigravity"); fi

if [ "${#DETECTED_AGENTS[@]}" -eq 0 ]; then
  warn "No supported AI agent (claude, codex, antigravity) found; skipping skills setup."
  exit 0
fi

if [ ! -f "$SKILLSFILE" ]; then
  warn "Skillsfile not found at $SKILLSFILE; nothing to do."
  exit 0
fi

# ----------------------------------------------------------------------------
# Helper utilities (Bash 3.2 safe)
# ----------------------------------------------------------------------------
to_tilde_path() {
  local p="$1"
  case "$p" in
  "$HOME"/*) printf '~/%s\n' "${p#"$HOME"/}" ;;
  *) printf '%s\n' "$p" ;;
  esac
}

word_in_list() {
  local needle="$1"
  local list="$2"
  case " $list " in
  *" $needle "*) return 0 ;;
  *) return 1 ;;
  esac
}

line_in_array() {
  local needle="$1"
  shift
  [ $# -gt 0 ] || return 1
  local item
  for item in "$@"; do
    if [ "$item" = "$needle" ]; then
      return 0
    fi
  done
  return 1
}

# ----------------------------------------------------------------------------
# Parse Skillsfile into logical packages (Bash 3.2 indexed arrays)
# ----------------------------------------------------------------------------
PKG_IDS=()
PKG_LABELS=()

MP_ALIASES=()
MP_REPOS=()
PLUGINS=()          # <plugin_name>@<alias>
NPX_SKILLS=()       # <pkg_id>|<repo>|<args>
IMPECCABLE_SPECS=() # <pkg_id>|<ver>|<extra_flags>
LOCAL_SKILLS=()     # <skill_name> (skills/<skill_name>/SKILL.md)

register_pkg() {
  local id="$1"
  local desc="$2"
  if ! line_in_array "$id" ${PKG_IDS[@]+"${PKG_IDS[@]}"}; then
    PKG_IDS+=("$id")
    PKG_LABELS+=("${id} (${desc})")
  fi
}

while IFS= read -r raw_line || [ -n "$raw_line" ]; do
  line="$(printf '%s' "$raw_line" | sed -E 's/(^|[[:space:]])#.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//')"
  if [ -z "$line" ]; then
    continue
  fi

  # shellcheck disable=SC2206
  parts=($line)
  directive="${parts[0]}"

  case "$directive" in
  marketplace)
    if [ "${#parts[@]}" -lt 3 ]; then
      warn "Invalid marketplace entry in Skillsfile: $line"
      continue
    fi
    MP_ALIASES+=("${parts[1]}")
    MP_REPOS+=("${parts[2]}")
    register_pkg "${parts[1]}" "${parts[2]}"
    ;;
  plugin)
    if [ "${#parts[@]}" -lt 2 ]; then
      warn "Invalid plugin entry in Skillsfile: $line"
      continue
    fi
    spec="${parts[1]}"
    alias="${spec#*@}"
    PLUGINS+=("$spec")
    register_pkg "$alias" "plugin marketplace"
    ;;
  skill)
    if [ "${#parts[@]}" -lt 2 ]; then
      warn "Invalid skill entry in Skillsfile: $line"
      continue
    fi
    repo="${parts[1]}"
    rest=""
    if [ "${#parts[@]}" -gt 2 ]; then
      rest="${parts[*]:2}"
    fi
    pkg_id="$repo"
    if line_in_array "$pkg_id" ${PKG_IDS[@]+"${PKG_IDS[@]}"} && [ -n "$rest" ] && [ "$rest" != "--all" ]; then
      pkg_id="${repo}@${parts[2]}"
    fi
    NPX_SKILLS+=("${pkg_id}|${repo}|${rest}")
    register_pkg "$pkg_id" "${rest:---all}"
    ;;
  impeccable)
    ver="${parts[1]:-latest}"
    rest=""
    if [ "${#parts[@]}" -gt 2 ]; then
      rest="${parts[*]:2}"
    fi
    IMPECCABLE_SPECS+=("impeccable|${ver}|${rest}")
    register_pkg "impeccable" "pbakaus/impeccable @ ${ver}"
    ;;
  *)
    warn "Unknown directive '$directive' in Skillsfile: $line"
    ;;
  esac
done <"$SKILLSFILE"

for skill_dir in "$SCRIPT_DIR"/*/; do
  [ -d "$skill_dir" ] || continue
  skill_dir="${skill_dir%/}"
  [ -f "$skill_dir/SKILL.md" ] || continue
  s_name="$(basename "$skill_dir")"
  if line_in_array "$s_name" ${PKG_IDS[@]+"${PKG_IDS[@]}"}; then
    warn "Local skill '$s_name' conflicts with a Skillsfile package ID; skipping."
    continue
  fi
  LOCAL_SKILLS+=("$s_name")
  register_pkg "$s_name" "local skill (skills/$s_name)"
done

resolve_pkg_query() {
  local q="$1"
  local id entry repo rest
  if line_in_array "$q" ${PKG_IDS[@]+"${PKG_IDS[@]}"}; then
    printf '%s\n' "$q"
    return 0
  fi
  # Match by short repo name or skill name (e.g. `find-skills` -> `vercel-labs/skills`)
  for id in ${PKG_IDS[@]+"${PKG_IDS[@]}"}; do
    if [ "${id#*/}" = "$q" ]; then
      printf '%s\n' "$id"
      return 0
    fi
  done
  for entry in ${NPX_SKILLS[@]+"${NPX_SKILLS[@]}"}; do
    id="${entry%%|*}"
    rest="${entry##*|}"
    if word_in_list "$q" "$rest"; then
      printf '%s\n' "$id"
      return 0
    fi
  done
  return 1
}

# ----------------------------------------------------------------------------
# Load / Save machine selection & managed ledger
# ----------------------------------------------------------------------------
SELECTED_AGENTS=""
SELECTED_PACKAGES=""
HAS_SELECTION_FILE=0

if [ -f "$SELECTION_FILE" ]; then
  # shellcheck disable=SC1090
  . "$SELECTION_FILE"
  HAS_SELECTION_FILE=1
fi

save_selection() {
  mkdir -p "$STATE_DIR"
  cat >"$SELECTION_FILE" <<EOF
# Machine-local AI skills selection (managed by 'dot skills')
SELECTED_AGENTS="${SELECTED_AGENTS}"
SELECTED_PACKAGES="${SELECTED_PACKAGES}"
EOF
}

PREV_MANAGED=()
if [ -f "$MANAGED_FILE" ]; then
  while IFS= read -r mline || [ -n "$mline" ]; do
    if [ -n "$mline" ]; then
      PREV_MANAGED+=("$mline")
    fi
  done <"$MANAGED_FILE"
fi

save_managed() {
  mkdir -p "$STATE_DIR"
  local tmp_m="${MANAGED_FILE}.tmp.$$"
  : >"$tmp_m"
  if [ $# -gt 0 ]; then
    local item
    for item in "$@"; do
      if [ -n "$item" ]; then
        printf '%s\n' "$item" >>"$tmp_m"
      fi
    done
  fi
  mv -f "$tmp_m" "$MANAGED_FILE"
}

run_interactive_select() {
  local default_agents="$1"
  local default_pkgs="$2"

  ui_intro "dot skills"

  local chosen_agents
  chosen_agents="$(ui_multiselect \
    "Select target AI agents" \
    "$default_agents" \
    "${DETECTED_AGENTS[@]}")"

  local chosen_pkgs=""
  if [ "${#PKG_LABELS[@]}" -gt 0 ]; then
    chosen_pkgs="$(ui_multiselect \
      "Select skills/packages" \
      "$default_pkgs" \
      "${PKG_LABELS[@]}")"
  fi

  SELECTED_AGENTS="$chosen_agents"
  SELECTED_PACKAGES="$chosen_pkgs"
  save_selection
  ui_outro "Saved selection"
}

# ----------------------------------------------------------------------------
# Inspection helpers
# ----------------------------------------------------------------------------
claude_has_marketplace() {
  local alias="$1"
  local file="$HOME/.claude/plugins/known_marketplaces.json"
  if [ "$HAS_JQ" -eq 1 ] && [ -f "$file" ]; then
    jq -e --arg k "$alias" 'has($k)' "$file" >/dev/null 2>&1 && return 0
    return 1
  fi
  [ -d "$HOME/.claude/plugins/marketplaces/$alias" ]
}

claude_plugin_version() {
  local spec="$1"
  local file="$HOME/.claude/plugins/installed_plugins.json"
  if [ "$HAS_JQ" -eq 1 ] && [ -f "$file" ]; then
    jq -r --arg k "$spec" '.plugins[$k][0].version // empty' "$file" 2>/dev/null || true
  fi
}

claude_has_plugin() {
  local spec="$1"
  local installed_file="$HOME/.claude/plugins/installed_plugins.json"
  local settings_file="$HOME/.claude/settings.json"
  [ -f "$installed_file" ] || return 1
  if [ "$HAS_JQ" -eq 1 ]; then
    jq -e --arg k "$spec" '.plugins | has($k)' "$installed_file" >/dev/null 2>&1 || return 1
    if [ -f "$settings_file" ]; then
      local enabled
      enabled="$(jq -r --arg k "$spec" 'if (.enabledPlugins | type) == "object" and (.enabledPlugins | has($k)) then (.enabledPlugins[$k] | tostring) else "true" end' "$settings_file" 2>/dev/null || echo "true")"
      [ "$enabled" = "true" ] || return 1
    fi
    return 0
  fi
  grep -Fq "\"$spec\"" "$installed_file"
}

claude_any_plugin_in_marketplace() {
  local alias="$1"
  local installed_file="$HOME/.claude/plugins/installed_plugins.json"
  [ -f "$installed_file" ] || return 1
  if [ "$HAS_JQ" -eq 1 ]; then
    jq -e --arg sfx "@${alias}" '.plugins | keys | any(endswith($sfx))' "$installed_file" >/dev/null 2>&1
    return $?
  fi
  grep -Fq "@${alias}\"" "$installed_file"
}

codex_has_marketplace() {
  local alias="$1"
  local cfg="$HOME/.codex/config.toml"
  [ -f "$cfg" ] || return 1
  grep -Eq "^\[marketplaces\.(\"${alias}\"|${alias})\]" "$cfg"
}

codex_has_plugin() {
  local spec="$1"
  local plugin_name="${spec%@*}"
  local alias="${spec#*@}"
  local cfg="$HOME/.codex/config.toml"
  [ -f "$cfg" ] || return 1
  grep -Eq "^\[plugins\.(\"${spec}\"|${spec})\]" "$cfg" || return 1
  [ -d "$HOME/.codex/plugins/cache/$alias/$plugin_name" ]
}

codex_any_plugin_in_marketplace() {
  local alias="$1"
  local cfg="$HOME/.codex/config.toml"
  [ -f "$cfg" ] || return 1
  grep -Eq "^\[plugins\.\"?[^]\"]+@${alias}\"?\]" "$cfg"
}

impeccable_installed_version() {
  local base_dir="$1"
  local skill_md="$base_dir/impeccable/SKILL.md"
  local ver_file="$base_dir/impeccable/scripts/VERSION"
  if [ -f "$skill_md" ]; then
    local v
    v="$(sed -nE 's/^[[:space:]]*version:[[:space:]]*([^[:space:]"]+).*$/\1/p' "$skill_md" | head -n 1)"
    if [ -n "$v" ]; then
      printf '%s\n' "$v"
      return 0
    fi
  fi
  if [ -f "$ver_file" ]; then
    tr -d '[:space:]' <"$ver_file"
  fi
}

# Antigravity's global ~/.gemini/config/skills.json loader requires absolute
# paths (it does not expand `~/`), so return absolute paths directly.
resolve_plugin_skills_dir() {
  local spec="$1"
  local plugin_name="${spec%@*}"
  local alias="${spec#*@}"
  local root mp_json src_rel candidate

  for root in \
    "$HOME/.claude/plugins/marketplaces/$alias" \
    "$HOME/.local/share/agent-marketplaces/$alias"; do
    if [ ! -d "$root" ]; then
      continue
    fi
    mp_json="$root/.claude-plugin/marketplace.json"
    if [ "$HAS_JQ" -eq 1 ] && [ -f "$mp_json" ]; then
      src_rel="$(jq -r --arg p "$plugin_name" '.plugins[]? | select(.name == $p) | .source // empty' "$mp_json" 2>/dev/null | head -n 1 || true)"
      src_rel="${src_rel#./}"
      src_rel="${src_rel%/}"
      if [ -n "$src_rel" ]; then
        candidate="$root/$src_rel/skills"
      else
        candidate="$root/skills"
      fi
      if [ -d "$candidate" ]; then
        printf '%s\n' "$candidate"
        return 0
      fi
    fi

    for candidate in "$root/$plugin_name/skills" "$root/skills"; do
      if [ -d "$candidate" ]; then
        printf '%s\n' "$candidate"
        return 0
      fi
    done
  done

  local codex_cache="$HOME/.codex/plugins/cache/$alias/$plugin_name"
  if [ -d "$codex_cache" ]; then
    candidate="$(ls -1dt "$codex_cache"/*/skills 2>/dev/null | head -n 1 || true)"
    if [ -n "$candidate" ] && [ -d "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  fi

  return 1
}

lockfile_skills_for_repo() {
  local repo="$1"
  local lock="$HOME/.agents/.skill-lock.json"
  if [ "$HAS_JQ" -eq 1 ] && [ -f "$lock" ]; then
    jq -r --arg src "$repo" '.skills | to_entries[] | select(.value.source == $src) | .key' "$lock" 2>/dev/null || true
  fi
}

local_skill_is_linked() {
  local dst="$1"
  local src="$2"
  [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]
}

sync_local_skill_link() {
  local s_name="$1"
  local src="$2"
  local dst="$3"
  if local_skill_is_linked "$dst" "$src"; then
    return 0
  fi
  if [ -e "$dst" ] && [ ! -L "$dst" ]; then
    warn "Skipping local skill '$s_name': $(to_tilde_path "$dst") exists and is not a symlink."
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  ln -sfn "$src" "$dst"
  ok "Linked local skill '$s_name' -> $(to_tilde_path "$dst")"
}

# Collect pre-existing installations of a package when explicitly running `remove`
seed_prev_managed_for_package() {
  local pkg="$1"
  local idx=0 spec entry id repo raw_args s_name

  while [ "$idx" -lt "${#MP_ALIASES[@]}" ]; do
    if [ "${MP_ALIASES[$idx]}" = "$pkg" ]; then
      if [ "$DET_CLAUDE" -eq 1 ] && claude_has_marketplace "$pkg"; then
        PREV_MANAGED+=("marketplace|claude|$pkg")
      fi
      if [ "$DET_CODEX" -eq 1 ] && codex_has_marketplace "$pkg"; then
        PREV_MANAGED+=("marketplace|codex|$pkg")
      fi
      if [ -d "$HOME/.local/share/agent-marketplaces/$pkg" ]; then
        PREV_MANAGED+=("marketplace|antigravity|$pkg")
      fi
    fi
    idx=$((idx + 1))
  done

  for spec in ${PLUGINS[@]+"${PLUGINS[@]}"}; do
    if [ "${spec#*@}" = "$pkg" ]; then
      if [ "$DET_CLAUDE" -eq 1 ] && claude_has_plugin "$spec"; then
        PREV_MANAGED+=("plugin|claude|$spec")
      fi
      if [ "$DET_CODEX" -eq 1 ] && codex_has_plugin "$spec"; then
        PREV_MANAGED+=("plugin|codex|$spec")
      fi
    fi
  done

  for entry in ${NPX_SKILLS[@]+"${NPX_SKILLS[@]}"}; do
    id="${entry%%|*}"
    if [ "$id" = "$pkg" ]; then
      repo="${entry#*|}"
      repo="${repo%%|*}"
      raw_args="${entry##*|}"
      if [ -z "$raw_args" ] || [ "$raw_args" = "--all" ]; then
        while IFS= read -r s_name; do
          if [ -n "$s_name" ]; then
            PREV_MANAGED+=("skill|claude|$s_name" "skill|codex|$s_name" "skill|antigravity|$s_name")
          fi
        done <<<"$(lockfile_skills_for_repo "$repo")"
      else
        for s_name in $raw_args; do
          PREV_MANAGED+=("skill|claude|$s_name" "skill|codex|$s_name" "skill|antigravity|$s_name")
        done
      fi
    fi
  done

  if [ "$pkg" = "impeccable" ]; then
    if [ -d "$HOME/.claude/skills/impeccable" ]; then
      PREV_MANAGED+=("impeccable|claude|impeccable")
    fi
    if [ -d "$HOME/.agents/skills/impeccable" ]; then
      PREV_MANAGED+=("impeccable|agents|impeccable")
    fi
  fi

  for s_name in ${LOCAL_SKILLS[@]+"${LOCAL_SKILLS[@]}"}; do
    if [ "$s_name" = "$pkg" ]; then
      if local_skill_is_linked "$HOME/.claude/skills/$s_name" "$SCRIPT_DIR/$s_name"; then
        PREV_MANAGED+=("local|claude|$s_name")
      fi
      if local_skill_is_linked "$HOME/.agents/skills/$s_name" "$SCRIPT_DIR/$s_name"; then
        PREV_MANAGED+=("local|agents|$s_name")
      fi
    fi
  done
}

# ----------------------------------------------------------------------------
# Status / List mode (read-only)
# ----------------------------------------------------------------------------
if [ "$MODE" = "status" ]; then
  printf "Detected agents:  %s\n" "${DETECTED_AGENTS[*]}"
  if [ "$HAS_SELECTION_FILE" -eq 1 ]; then
    printf "Selected agents:  %s\n" "${SELECTED_AGENTS:-none}"
    printf "Enabled packages: %s\n" "${SELECTED_PACKAGES:-none}"
  else
    printf "Selection state:  uninitialized (run 'dot skills' or 'dot skills select')\n"
  fi
  echo ""

  STAT_CLAUDE=0
  STAT_CODEX=0
  STAT_ANTIGRAVITY=0
  if [ "$DET_CLAUDE" -eq 1 ] && { [ "$HAS_SELECTION_FILE" -eq 0 ] || word_in_list "claude" "$SELECTED_AGENTS"; }; then
    STAT_CLAUDE=1
  fi
  if [ "$DET_CODEX" -eq 1 ] && { [ "$HAS_SELECTION_FILE" -eq 0 ] || word_in_list "codex" "$SELECTED_AGENTS"; }; then
    STAT_CODEX=1
  fi
  if [ "$DET_ANTIGRAVITY" -eq 1 ] && { [ "$HAS_SELECTION_FILE" -eq 0 ] || word_in_list "antigravity" "$SELECTED_AGENTS"; }; then
    STAT_ANTIGRAVITY=1
  fi

  pkg_is_enabled() {
    local pkg_id="$1"
    [ "$HAS_SELECTION_FILE" -eq 0 ] || word_in_list "$pkg_id" "$SELECTED_PACKAGES"
  }

  if [ "${#MP_ALIASES[@]}" -gt 0 ]; then
    echo "Marketplaces:"
    idx=0
    while [ "$idx" -lt "${#MP_ALIASES[@]}" ]; do
      alias="${MP_ALIASES[$idx]}"
      repo="${MP_REPOS[$idx]}"
      c_state="-"
      x_state="-"
      pkg_on=0
      if pkg_is_enabled "$alias"; then pkg_on=1; fi
      if [ "$DET_CLAUDE" -eq 1 ]; then
        if claude_has_marketplace "$alias"; then
          c_state="ok"
        elif [ "$STAT_CLAUDE" -eq 1 ] && [ "$pkg_on" -eq 1 ]; then
          c_state="missing"
        fi
      fi
      if [ "$DET_CODEX" -eq 1 ]; then
        if codex_has_marketplace "$alias"; then
          x_state="ok"
        elif [ "$STAT_CODEX" -eq 1 ] && [ "$pkg_on" -eq 1 ]; then
          x_state="missing"
        fi
      fi
      enabled_tag=""
      if [ "$pkg_on" -eq 0 ]; then
        enabled_tag=" [disabled]"
      fi
      printf "  %-16s %-28s claude:%-8s codex:%s%s\n" "$alias" "($repo)" "$c_state" "$x_state" "$enabled_tag"
      idx=$((idx + 1))
    done
    echo ""
  fi

  if [ "${#PLUGINS[@]}" -gt 0 ]; then
    echo "Plugins:"
    for spec in "${PLUGINS[@]}"; do
      alias="${spec#*@}"
      pkg_on=0
      if pkg_is_enabled "$alias"; then pkg_on=1; fi
      c_state="-"
      x_state="-"
      a_state="-"
      if [ "$DET_CLAUDE" -eq 1 ]; then
        if claude_has_plugin "$spec"; then
          ver="$(claude_plugin_version "$spec")"
          c_state="${ver:-ok}"
        elif [ "$STAT_CLAUDE" -eq 1 ] && [ "$pkg_on" -eq 1 ]; then
          c_state="missing"
        fi
      fi
      if [ "$DET_CODEX" -eq 1 ]; then
        if codex_has_plugin "$spec"; then
          x_state="ok"
        elif [ "$STAT_CODEX" -eq 1 ] && [ "$pkg_on" -eq 1 ]; then
          x_state="missing"
        fi
      fi
      if [ "$DET_ANTIGRAVITY" -eq 1 ]; then
        agy_cfg="$HOME/.gemini/config/skills.json"
        resolved="$(resolve_plugin_skills_dir "$spec" || true)"
        if [ -n "$resolved" ] && [ -f "$agy_cfg" ] && [ "$HAS_JQ" -eq 1 ] &&
          jq -e --arg p "$resolved" '(.entries // []) | any(.path == $p)' "$agy_cfg" >/dev/null 2>&1; then
          a_state="mounted"
        elif [ "$STAT_ANTIGRAVITY" -eq 1 ] && [ "$pkg_on" -eq 1 ]; then
          a_state="unmounted"
        fi
      fi
      enabled_tag=""
      if [ "$pkg_on" -eq 0 ]; then
        enabled_tag=" [disabled]"
      fi
      printf "  %-34s claude:%-8s codex:%-8s antigravity:%s%s\n" "$spec" "$c_state" "$x_state" "$a_state" "$enabled_tag"
    done
    echo ""
  fi

  if [ "${#NPX_SKILLS[@]}" -gt 0 ]; then
    echo "Skills (npx skills):"
    for entry in "${NPX_SKILLS[@]}"; do
      id="${entry%%|*}"
      rest="${entry#*|}"
      repo="${rest%%|*}"
      args="${rest#*|}"
      pkg_on=0
      if pkg_is_enabled "$id"; then pkg_on=1; fi

      target_skills=()
      if [ -z "$args" ] || [ "$args" = "--all" ]; then
        while IFS= read -r s_name; do
          if [ -n "$s_name" ]; then
            target_skills+=("$s_name")
          fi
        done <<<"$(lockfile_skills_for_repo "$repo")"
      else
        # shellcheck disable=SC2206
        target_skills=($args)
      fi

      total="${#target_skills[@]}"
      c_present=0
      a_present=0
      for s_name in ${target_skills[@]+"${target_skills[@]}"}; do
        if [ -d "$HOME/.claude/skills/$s_name" ] || [ -L "$HOME/.claude/skills/$s_name" ]; then
          c_present=$((c_present + 1))
        fi
        if [ -d "$HOME/.agents/skills/$s_name" ]; then
          a_present=$((a_present + 1))
        fi
      done

      c_state="-"
      if [ "$total" -gt 0 ] && [ "$c_present" -gt 0 ]; then
        if [ "$c_present" -eq "$total" ]; then
          c_state="ok ($c_present)"
        else
          c_state="${c_present}/${total}"
        fi
      elif [ "$STAT_CLAUDE" -eq 1 ] && [ "$pkg_on" -eq 1 ]; then
        c_state="missing"
      fi

      a_state="-"
      if [ "$total" -gt 0 ] && [ "$a_present" -gt 0 ]; then
        if [ "$a_present" -eq "$total" ]; then
          a_state="ok ($a_present)"
        else
          a_state="${a_present}/${total}"
        fi
      elif { [ "$STAT_CODEX" -eq 1 ] || [ "$STAT_ANTIGRAVITY" -eq 1 ]; } && [ "$pkg_on" -eq 1 ]; then
        a_state="missing"
      fi

      enabled_tag=""
      if [ "$pkg_on" -eq 0 ]; then
        enabled_tag=" [disabled]"
      fi
      label="$repo"
      if [ -n "$args" ] && [ "$args" != "--all" ]; then
        label="$repo ($args)"
      fi
      printf "  %-34s claude:%-8s agents/codex/agy:%s%s\n" "$label" "$c_state" "$a_state" "$enabled_tag"
    done
    echo ""
  fi

  if [ "${#IMPECCABLE_SPECS[@]}" -gt 0 ]; then
    echo "Custom installers:"
    for entry in "${IMPECCABLE_SPECS[@]}"; do
      rest="${entry#*|}"
      ver="${rest%%|*}"
      c_ver="$(impeccable_installed_version "$HOME/.claude/skills")"
      a_ver="$(impeccable_installed_version "$HOME/.agents/skills")"
      c_state="${c_ver:--}"
      a_state="${a_ver:--}"
      pkg_on=0
      if pkg_is_enabled "impeccable"; then pkg_on=1; fi
      if [ -z "$c_ver" ] && [ "$STAT_CLAUDE" -eq 1 ] && [ "$pkg_on" -eq 1 ]; then
        c_state="missing"
      fi
      if [ -z "$a_ver" ] && { [ "$STAT_CODEX" -eq 1 ] || [ "$STAT_ANTIGRAVITY" -eq 1 ]; } && [ "$pkg_on" -eq 1 ]; then
        a_state="missing"
      fi
      enabled_tag=""
      if [ "$pkg_on" -eq 0 ]; then
        enabled_tag=" [disabled]"
      fi
      printf "  impeccable (target: %-8s)      claude:%-8s agents/codex/agy:%s%s\n" \
        "$ver" "$c_state" "$a_state" "$enabled_tag"
    done
    echo ""
  fi

  if [ "${#LOCAL_SKILLS[@]}" -gt 0 ]; then
    echo "Local skills (skills/*/SKILL.md):"
    for s_name in "${LOCAL_SKILLS[@]}"; do
      pkg_on=0
      if pkg_is_enabled "$s_name"; then pkg_on=1; fi
      c_state="-"
      a_state="-"
      if [ "$DET_CLAUDE" -eq 1 ]; then
        if local_skill_is_linked "$HOME/.claude/skills/$s_name" "$SCRIPT_DIR/$s_name"; then
          c_state="linked"
        elif [ -e "$HOME/.claude/skills/$s_name" ] || [ -L "$HOME/.claude/skills/$s_name" ]; then
          c_state="conflict"
        elif [ "$STAT_CLAUDE" -eq 1 ] && [ "$pkg_on" -eq 1 ]; then
          c_state="missing"
        fi
      fi
      if [ "$DET_CODEX" -eq 1 ] || [ "$DET_ANTIGRAVITY" -eq 1 ]; then
        if local_skill_is_linked "$HOME/.agents/skills/$s_name" "$SCRIPT_DIR/$s_name"; then
          a_state="linked"
        elif [ -e "$HOME/.agents/skills/$s_name" ] || [ -L "$HOME/.agents/skills/$s_name" ]; then
          a_state="conflict"
        elif { [ "$STAT_CODEX" -eq 1 ] || [ "$STAT_ANTIGRAVITY" -eq 1 ]; } && [ "$pkg_on" -eq 1 ]; then
          a_state="missing"
        fi
      fi
      enabled_tag=""
      if [ "$pkg_on" -eq 0 ]; then
        enabled_tag=" [disabled]"
      fi
      printf "  %-34s claude:%-8s agents/codex/agy:%s%s\n" "$s_name" "$c_state" "$a_state" "$enabled_tag"
    done
  fi
  exit 0
fi

# ----------------------------------------------------------------------------
# Resolve Selection (first-run init, `select`, `add`, `remove`, `--all`)
# ----------------------------------------------------------------------------
ALL_PKGS_STR="${PKG_IDS[*]+"${PKG_IDS[*]}"}"

if [ "$USE_ALL" -eq 1 ]; then
  SELECTED_AGENTS="${DETECTED_AGENTS[*]}"
  SELECTED_PACKAGES="$ALL_PKGS_STR"
  save_selection
elif [ "$MODE" = "select" ]; then
  if [ "$HAS_SELECTION_FILE" -eq 0 ]; then
    def_agents="${DEFAULT_AGENTS[*]+"${DEFAULT_AGENTS[*]}"}"
    def_pkgs="$ALL_PKGS_STR"
  else
    def_agents="$SELECTED_AGENTS"
    def_pkgs="$SELECTED_PACKAGES"
  fi
  run_interactive_select "$def_agents" "$def_pkgs"
  for id in ${PKG_IDS[@]+"${PKG_IDS[@]}"}; do
    seed_prev_managed_for_package "$id"
  done
elif [ "$MODE" = "add" ]; then
  if [ "$HAS_SELECTION_FILE" -eq 0 ]; then
    SELECTED_AGENTS="${DEFAULT_AGENTS[*]+"${DEFAULT_AGENTS[*]}"}"
  fi
  if [ "${#ACTION_ARGS[@]}" -gt 0 ]; then
    for raw_q in "${ACTION_ARGS[@]}"; do
      if resolved_id="$(resolve_pkg_query "$raw_q")"; then
        if ! word_in_list "$resolved_id" "$SELECTED_PACKAGES"; then
          SELECTED_PACKAGES="${SELECTED_PACKAGES:+$SELECTED_PACKAGES }$resolved_id"
        fi
      else
        warn "Package '$raw_q' not found in Skillsfile (available: $ALL_PKGS_STR)"
        exit 1
      fi
    done
  else
    UNSELECTED_LABELS=()
    idx=0
    while [ "$idx" -lt "${#PKG_IDS[@]}" ]; do
      id="${PKG_IDS[$idx]}"
      if ! word_in_list "$id" "$SELECTED_PACKAGES"; then
        UNSELECTED_LABELS+=("${PKG_LABELS[$idx]}")
      fi
      idx=$((idx + 1))
    done
    if [ "${#UNSELECTED_LABELS[@]}" -eq 0 ]; then
      ok "All packages in Skillsfile are already enabled on this machine."
      exit 0
    fi
    ui_intro "dot skills add"
    added="$(ui_multiselect \
      "Select packages to add" \
      "" \
      "${UNSELECTED_LABELS[@]}")"
    ui_outro "Adding selected packages"
    for id in $added; do
      if ! word_in_list "$id" "$SELECTED_PACKAGES"; then
        SELECTED_PACKAGES="${SELECTED_PACKAGES:+$SELECTED_PACKAGES }$id"
      fi
    done
  fi
  save_selection
elif [ "$MODE" = "remove" ]; then
  if [ "$HAS_SELECTION_FILE" -eq 0 ]; then
    SELECTED_AGENTS="${DEFAULT_AGENTS[*]+"${DEFAULT_AGENTS[*]}"}"
    SELECTED_PACKAGES="$ALL_PKGS_STR"
  fi
  TO_DISABLE=()
  if [ "${#ACTION_ARGS[@]}" -gt 0 ]; then
    for raw_q in "${ACTION_ARGS[@]}"; do
      if resolved_id="$(resolve_pkg_query "$raw_q")"; then
        TO_DISABLE+=("$resolved_id")
      else
        TO_DISABLE+=("$raw_q")
      fi
    done
  else
    ENABLED_LABELS=()
    idx=0
    while [ "$idx" -lt "${#PKG_IDS[@]}" ]; do
      id="${PKG_IDS[$idx]}"
      if word_in_list "$id" "$SELECTED_PACKAGES"; then
        ENABLED_LABELS+=("${PKG_LABELS[$idx]}")
      fi
      idx=$((idx + 1))
    done
    if [ "${#ENABLED_LABELS[@]}" -eq 0 ]; then
      ok "No packages are currently enabled on this machine."
      exit 0
    fi
    ui_intro "dot skills remove"
    removed="$(ui_multiselect \
      "Select packages to remove" \
      "" \
      "${ENABLED_LABELS[@]}")"
    ui_outro "Removing selected packages"
    for id in $removed; do
      TO_DISABLE+=("$id")
    done
  fi

  if [ "${#TO_DISABLE[@]}" -eq 0 ]; then
    ok "Nothing selected to remove."
    exit 0
  fi

  NEW_PKGS=()
  for id in $SELECTED_PACKAGES; do
    if ! line_in_array "$id" "${TO_DISABLE[@]}"; then
      NEW_PKGS+=("$id")
    fi
  done
  SELECTED_PACKAGES="${NEW_PKGS[*]+"${NEW_PKGS[*]}"}"
  for id in "${TO_DISABLE[@]}"; do
    seed_prev_managed_for_package "$id"
  done
  save_selection
elif [ "$HAS_SELECTION_FILE" -eq 0 ]; then
  # First-time initialization!
  if [ -t 0 ] && [ -t 2 ]; then
    info "First-time AI skills setup for this machine:"
    run_interactive_select "${DEFAULT_AGENTS[*]+"${DEFAULT_AGENTS[*]}"}" "$ALL_PKGS_STR"
    for id in ${PKG_IDS[@]+"${PKG_IDS[@]}"}; do
      seed_prev_managed_for_package "$id"
    done
  else
    SELECTED_AGENTS="${DEFAULT_AGENTS[*]+"${DEFAULT_AGENTS[*]}"}"
    SELECTED_PACKAGES="$ALL_PKGS_STR"
    save_selection
  fi
fi

# Determine active target agents for this run (Selected ∩ Detected)
ACT_CLAUDE=0
ACT_CODEX=0
ACT_ANTIGRAVITY=0

if [ "$DET_CLAUDE" -eq 1 ] && word_in_list "claude" "$SELECTED_AGENTS"; then ACT_CLAUDE=1; fi
if [ "$DET_CODEX" -eq 1 ] && word_in_list "codex" "$SELECTED_AGENTS"; then ACT_CODEX=1; fi
if [ "$DET_ANTIGRAVITY" -eq 1 ] && word_in_list "antigravity" "$SELECTED_AGENTS"; then ACT_ANTIGRAVITY=1; fi

# ----------------------------------------------------------------------------
# Compute desired managed keys (for diff uninstall against PREV_MANAGED)
# ----------------------------------------------------------------------------
DESIRED_MANAGED=()

add_desired() {
  local key="$1"
  if ! line_in_array "$key" ${DESIRED_MANAGED[@]+"${DESIRED_MANAGED[@]}"}; then
    DESIRED_MANAGED+=("$key")
  fi
}

idx=0
while [ "$idx" -lt "${#MP_ALIASES[@]}" ]; do
  alias="${MP_ALIASES[$idx]}"
  if word_in_list "$alias" "$SELECTED_PACKAGES"; then
    if [ "$ACT_CLAUDE" -eq 1 ]; then add_desired "marketplace|claude|$alias"; fi
    if [ "$ACT_CODEX" -eq 1 ]; then add_desired "marketplace|codex|$alias"; fi
    if [ "$ACT_ANTIGRAVITY" -eq 1 ] && [ "$ACT_CLAUDE" -eq 0 ] && [ "$ACT_CODEX" -eq 0 ]; then
      add_desired "marketplace|antigravity|$alias"
    fi
  fi
  idx=$((idx + 1))
done

if [ "${#PLUGINS[@]}" -gt 0 ]; then
  for spec in "${PLUGINS[@]}"; do
    alias="${spec#*@}"
    if word_in_list "$alias" "$SELECTED_PACKAGES"; then
      if [ "$ACT_CLAUDE" -eq 1 ]; then add_desired "plugin|claude|$spec"; fi
      if [ "$ACT_CODEX" -eq 1 ]; then add_desired "plugin|codex|$spec"; fi
      if [ "$ACT_ANTIGRAVITY" -eq 1 ]; then add_desired "plugin|antigravity|$spec"; fi
    fi
  done
fi

if [ "${#NPX_SKILLS[@]}" -gt 0 ]; then
  for entry in "${NPX_SKILLS[@]}"; do
    id="${entry%%|*}"
    rest="${entry#*|}"
    repo="${rest%%|*}"
    raw_args="${rest#*|}"
    if word_in_list "$id" "$SELECTED_PACKAGES"; then
      if [ -z "$raw_args" ] || [ "$raw_args" = "--all" ]; then
        while IFS= read -r s_name; do
          if [ -n "$s_name" ]; then
            if [ "$ACT_CLAUDE" -eq 1 ]; then add_desired "skill|claude|$s_name"; fi
            if [ "$ACT_CODEX" -eq 1 ]; then add_desired "skill|codex|$s_name"; fi
            if [ "$ACT_ANTIGRAVITY" -eq 1 ]; then add_desired "skill|antigravity|$s_name"; fi
          fi
        done <<<"$(lockfile_skills_for_repo "$repo")"
      else
        for s_name in $raw_args; do
          if [ "$ACT_CLAUDE" -eq 1 ]; then add_desired "skill|claude|$s_name"; fi
          if [ "$ACT_CODEX" -eq 1 ]; then add_desired "skill|codex|$s_name"; fi
          if [ "$ACT_ANTIGRAVITY" -eq 1 ]; then add_desired "skill|antigravity|$s_name"; fi
        done
      fi
    fi
  done
fi

if [ "${#IMPECCABLE_SPECS[@]}" -gt 0 ] && word_in_list "impeccable" "$SELECTED_PACKAGES"; then
  if [ "$ACT_CLAUDE" -eq 1 ]; then add_desired "impeccable|claude|impeccable"; fi
  if [ "$ACT_CODEX" -eq 1 ] || [ "$ACT_ANTIGRAVITY" -eq 1 ]; then
    add_desired "impeccable|agents|impeccable"
  fi
fi

if [ "${#LOCAL_SKILLS[@]}" -gt 0 ]; then
  for s_name in "${LOCAL_SKILLS[@]}"; do
    if word_in_list "$s_name" "$SELECTED_PACKAGES"; then
      if [ "$ACT_CLAUDE" -eq 1 ]; then add_desired "local|claude|$s_name"; fi
      if [ "$ACT_CODEX" -eq 1 ] || [ "$ACT_ANTIGRAVITY" -eq 1 ]; then
        add_desired "local|agents|$s_name"
      fi
    fi
  done
fi

# ----------------------------------------------------------------------------
# Step 0: Uninstall items in (PREV_MANAGED - DESIRED_MANAGED)
# ----------------------------------------------------------------------------
if [ "${#PREV_MANAGED[@]}" -gt 0 ]; then
  # 0a. Uninstall native plugins first
  for item in "${PREV_MANAGED[@]}"; do
    if line_in_array "$item" ${DESIRED_MANAGED[@]+"${DESIRED_MANAGED[@]}"}; then
      continue
    fi
    kind="${item%%|*}"
    rest="${item#*|}"
    agent="${rest%%|*}"
    target="${rest#*|}"

    if [ "$kind" = "plugin" ]; then
      if [ "$agent" = "claude" ] && [ "$DET_CLAUDE" -eq 1 ] && claude_has_plugin "$target"; then
        info "Uninstalling Claude plugin: $target"
        claude plugin uninstall "$target" || warn "Failed to uninstall Claude plugin: $target"
        ok "Uninstalled Claude plugin: $target"
      elif [ "$agent" = "codex" ] && [ "$DET_CODEX" -eq 1 ] && codex_has_plugin "$target"; then
        info "Removing Codex plugin: $target"
        codex plugin remove "$target" 2>/dev/null || codex plugin remove "${target%@*}" || warn "Failed to remove Codex plugin: $target"
        ok "Removed Codex plugin: $target"
      fi
    fi
  done

  # 0b. Remove marketplaces (only if no remaining plugins depend on them)
  for item in "${PREV_MANAGED[@]}"; do
    if line_in_array "$item" ${DESIRED_MANAGED[@]+"${DESIRED_MANAGED[@]}"}; then
      continue
    fi
    kind="${item%%|*}"
    rest="${item#*|}"
    agent="${rest%%|*}"
    target="${rest#*|}"

    if [ "$kind" = "marketplace" ]; then
      if [ "$agent" = "claude" ] && [ "$DET_CLAUDE" -eq 1 ] && claude_has_marketplace "$target"; then
        if ! claude_any_plugin_in_marketplace "$target"; then
          info "Removing Claude marketplace: $target"
          claude plugin marketplace remove "$target" || warn "Failed to remove Claude marketplace: $target"
          ok "Removed Claude marketplace: $target"
        fi
      elif [ "$agent" = "codex" ] && [ "$DET_CODEX" -eq 1 ] && codex_has_marketplace "$target"; then
        if ! codex_any_plugin_in_marketplace "$target"; then
          info "Removing Codex marketplace: $target"
          codex plugin marketplace remove "$target" || warn "Failed to remove Codex marketplace: $target"
          ok "Removed Codex marketplace: $target"
        fi
      elif [ "$agent" = "antigravity" ] && [ -d "$HOME/.local/share/agent-marketplaces/$target" ]; then
        rm -rf "$HOME/.local/share/agent-marketplaces/$target"
        ok "Removed Antigravity marketplace checkout: $target"
      fi
    fi
  done

  # 0c. Remove npx skills & impeccable
  for item in "${PREV_MANAGED[@]}"; do
    if line_in_array "$item" ${DESIRED_MANAGED[@]+"${DESIRED_MANAGED[@]}"}; then
      continue
    fi
    kind="${item%%|*}"
    rest="${item#*|}"
    agent="${rest%%|*}"
    target="${rest#*|}"

    if [ "$kind" = "skill" ]; then
      if [ "$agent" = "claude" ]; then
        if [ -d "$HOME/.claude/skills/$target" ] || [ -L "$HOME/.claude/skills/$target" ]; then
          info "Removing skill '$target' from Claude"
          if [ "$HAS_NPX" -eq 1 ]; then
            npx -y skills remove "$target" --agent claude-code -g -y >/dev/null 2>&1 || rm -rf "$HOME/.claude/skills/$target"
          else
            rm -rf "$HOME/.claude/skills/$target"
          fi
          ok "Removed skill '$target' from Claude"
        fi
      elif [ "$agent" = "codex" ] || [ "$agent" = "antigravity" ]; then
        if [ "$HAS_NPX" -eq 1 ]; then
          npx -y skills remove "$target" --agent "$agent" -g -y >/dev/null 2>&1 || true
        fi
      fi
      # Delete canonical ~/.agents/skills/<target> only when NO active agent desires it
      if ! line_in_array "skill|claude|$target" ${DESIRED_MANAGED[@]+"${DESIRED_MANAGED[@]}"} &&
        ! line_in_array "skill|codex|$target" ${DESIRED_MANAGED[@]+"${DESIRED_MANAGED[@]}"} &&
        ! line_in_array "skill|antigravity|$target" ${DESIRED_MANAGED[@]+"${DESIRED_MANAGED[@]}"}; then
        if [ -d "$HOME/.agents/skills/$target" ]; then
          rm -rf "$HOME/.agents/skills/$target"
          ok "Removed skill '$target' from ~/.agents/skills"
        fi
      fi
    elif [ "$kind" = "impeccable" ]; then
      if [ "$agent" = "claude" ] && [ -d "$HOME/.claude/skills/impeccable" ]; then
        rm -rf "$HOME/.claude/skills/impeccable"
        ok "Uninstalled impeccable from Claude (~/.claude/skills/impeccable)"
      elif [ "$agent" = "agents" ] && [ -d "$HOME/.agents/skills/impeccable" ]; then
        rm -rf "$HOME/.agents/skills/impeccable"
        ok "Uninstalled impeccable from ~/.agents/skills/impeccable"
      fi
      if [ ! -d "$HOME/.claude/skills/impeccable" ] && [ ! -d "$HOME/.agents/skills/impeccable" ] && [ -d "$HOME/.impeccable" ]; then
        rm -rf "$HOME/.impeccable"
      fi
    elif [ "$kind" = "local" ]; then
      if [ "$agent" = "claude" ]; then
        dst="$HOME/.claude/skills/$target"
        if local_skill_is_linked "$dst" "$SCRIPT_DIR/$target"; then
          rm -f "$dst"
          ok "Unlinked local skill '$target' from Claude (~/.claude/skills/$target)"
        fi
      elif [ "$agent" = "agents" ]; then
        dst="$HOME/.agents/skills/$target"
        if local_skill_is_linked "$dst" "$SCRIPT_DIR/$target"; then
          rm -f "$dst"
          ok "Unlinked local skill '$target' from ~/.agents/skills/$target"
        fi
      fi
    fi
  done
fi

# ----------------------------------------------------------------------------
# Step 1: Sync Marketplaces (for enabled packages & active agents)
# ----------------------------------------------------------------------------
idx=0
while [ "$idx" -lt "${#MP_ALIASES[@]}" ]; do
  alias="${MP_ALIASES[$idx]}"
  repo="${MP_REPOS[$idx]}"

  if word_in_list "$alias" "$SELECTED_PACKAGES"; then
    if [ "$ACT_CLAUDE" -eq 1 ]; then
      if claude_has_marketplace "$alias"; then
        if [ "$MODE" = "update" ]; then
          info "Updating Claude marketplace: $alias ($repo)"
          claude plugin marketplace update "$alias"
          ok "Updated Claude marketplace: $alias"
        fi
      else
        info "Adding Claude marketplace: $alias ($repo)"
        claude plugin marketplace add "$repo"
        ok "Added Claude marketplace: $alias"
      fi
    fi

    if [ "$ACT_CODEX" -eq 1 ]; then
      if codex_has_marketplace "$alias"; then
        if [ "$MODE" = "update" ]; then
          info "Upgrading Codex marketplace: $alias ($repo)"
          codex plugin marketplace upgrade "$alias"
          ok "Upgraded Codex marketplace: $alias"
        fi
      else
        info "Adding Codex marketplace: $alias ($repo)"
        codex plugin marketplace add "$repo"
        ok "Added Codex marketplace: $alias"
      fi
    fi

    if [ "$ACT_ANTIGRAVITY" -eq 1 ] && [ "$ACT_CLAUDE" -eq 0 ] && [ "$ACT_CODEX" -eq 0 ]; then
      fallback_dir="$HOME/.local/share/agent-marketplaces/$alias"
      if [ -d "$fallback_dir/.git" ]; then
        if [ "$MODE" = "update" ]; then
          info "Updating marketplace checkout for Antigravity: $alias"
          git -C "$fallback_dir" pull --ff-only
        fi
      else
        info "Cloning marketplace for Antigravity: $alias ($repo)"
        mkdir -p "$(dirname "$fallback_dir")"
        git clone "https://github.com/${repo}.git" "$fallback_dir"
      fi
    fi
  fi

  idx=$((idx + 1))
done

# ----------------------------------------------------------------------------
# Step 2: Sync Native Plugins (Claude + Codex)
# ----------------------------------------------------------------------------
if [ "${#PLUGINS[@]}" -gt 0 ]; then
  for spec in "${PLUGINS[@]}"; do
    alias="${spec#*@}"
    if ! word_in_list "$alias" "$SELECTED_PACKAGES"; then
      continue
    fi

    if [ "$ACT_CLAUDE" -eq 1 ]; then
      if claude_has_plugin "$spec"; then
        if [ "$MODE" = "update" ]; then
          info "Updating Claude plugin: $spec"
          claude plugin update "$spec"
          ok "Updated Claude plugin: $spec"
        fi
      else
        info "Installing Claude plugin: $spec"
        claude plugin install "$spec"
        ok "Installed Claude plugin: $spec"
      fi
    fi

    if [ "$ACT_CODEX" -eq 1 ]; then
      if codex_has_plugin "$spec"; then
        if [ "$MODE" = "update" ]; then
          info "Refreshing Codex plugin: $spec"
          codex plugin add "$spec"
          ok "Refreshed Codex plugin: $spec"
        fi
      else
        info "Installing Codex plugin: $spec"
        codex plugin add "$spec"
        ok "Installed Codex plugin: $spec"
      fi
    fi
  done
fi

# ----------------------------------------------------------------------------
# Step 3: Reconcile Antigravity (~/.gemini/config/skills.json)
# ----------------------------------------------------------------------------
if [ "$DET_ANTIGRAVITY" -eq 1 ]; then
  if [ "$HAS_JQ" -eq 0 ]; then
    if [ "$ACT_ANTIGRAVITY" -eq 1 ]; then
      warn "jq not installed; skipping ~/.gemini/config/skills.json sync for Antigravity."
    fi
  else
    AGY_PATHS=()
    if [ "$ACT_ANTIGRAVITY" -eq 1 ] && [ "${#PLUGINS[@]}" -gt 0 ]; then
      for spec in "${PLUGINS[@]}"; do
        alias="${spec#*@}"
        if ! word_in_list "$alias" "$SELECTED_PACKAGES"; then
          continue
        fi
        if resolved="$(resolve_plugin_skills_dir "$spec")"; then
          if ! line_in_array "$resolved" ${AGY_PATHS[@]+"${AGY_PATHS[@]}"}; then
            AGY_PATHS+=("$resolved")
          fi
        fi
      done
    fi

    agy_cfg="$HOME/.gemini/config/skills.json"
    if [ "${#AGY_PATHS[@]}" -gt 0 ] || [ -f "$agy_cfg" ]; then
      mkdir -p "$(dirname "$agy_cfg")"
      base_json="{}"
      if [ -f "$agy_cfg" ]; then
        base_json="$(cat "$agy_cfg")"
      fi

      paths_json="[]"
      if [ "${#AGY_PATHS[@]}" -gt 0 ]; then
        paths_json="$(printf '%s\n' "${AGY_PATHS[@]}" | jq -R . | jq -s 'map({path: .})')"
      fi

      new_json="$(
        printf '%s\n' "$base_json" | jq \
          --arg home "$HOME" \
          --argjson managed "$paths_json" \
          '
          def is_managed_path($p):
            ($p | startswith("~/.claude/plugins/marketplaces/")) or
            ($p | startswith("\\~/.claude/plugins/marketplaces/")) or
            ($p | startswith("~/.codex/plugins/cache/")) or
            ($p | startswith("\\~/.codex/plugins/cache/")) or
            ($p | startswith("~/.local/share/agent-marketplaces/")) or
            ($p | startswith("\\~/.local/share/agent-marketplaces/")) or
            ($p | startswith($home + "/.claude/plugins/marketplaces/")) or
            ($p | startswith($home + "/.codex/plugins/cache/")) or
            ($p | startswith($home + "/.local/share/agent-marketplaces/"));

          .entries = (
            [ (.entries // [])[] | select((.path // "") as $p | (is_managed_path($p) | not)) ]
            + $managed
          )
          '
      )"

      if [ ! -f "$agy_cfg" ] || [ "$new_json" != "$(cat "$agy_cfg")" ]; then
        tmp_cfg="${agy_cfg}.tmp.$$"
        printf '%s\n' "$new_json" >"$tmp_cfg"
        mv -f "$tmp_cfg" "$agy_cfg"
        ok "Synced Antigravity global skills config (~/.gemini/config/skills.json)"
      fi
    fi
  fi
fi

# ----------------------------------------------------------------------------
# Step 4: Sync Standard SKILL.md Packages (`npx skills`)
# ----------------------------------------------------------------------------
npx_skill_installed() {
  local s_name="$1"
  if [ "$ACT_CODEX" -eq 1 ] || [ "$ACT_ANTIGRAVITY" -eq 1 ]; then
    [ -d "$HOME/.agents/skills/$s_name" ] || return 1
  fi
  if [ "$ACT_CLAUDE" -eq 1 ]; then
    if [ ! -d "$HOME/.claude/skills/$s_name" ] && [ ! -L "$HOME/.claude/skills/$s_name" ]; then
      return 1
    fi
  fi
  return 0
}

npx_repo_installed() {
  local repo="$1"
  local names
  names="$(lockfile_skills_for_repo "$repo")"
  if [ -z "$names" ]; then
    return 1
  fi

  local s_name
  while IFS= read -r s_name; do
    if [ -z "$s_name" ]; then
      continue
    fi
    npx_skill_installed "$s_name" || return 1
  done <<<"$names"
  return 0
}

ANY_NPX_ENABLED=0
if [ "${#NPX_SKILLS[@]}" -gt 0 ]; then
  AGENT_FLAGS=()
  if [ "$ACT_CLAUDE" -eq 1 ]; then AGENT_FLAGS+=("--agent" "claude-code"); fi
  if [ "$ACT_CODEX" -eq 1 ]; then AGENT_FLAGS+=("--agent" "codex"); fi
  if [ "$ACT_ANTIGRAVITY" -eq 1 ]; then AGENT_FLAGS+=("--agent" "antigravity"); fi

  if [ "${#AGENT_FLAGS[@]}" -gt 0 ]; then
    for entry in "${NPX_SKILLS[@]}"; do
      id="${entry%%|*}"
      rest="${entry#*|}"
      repo="${rest%%|*}"
      raw_args="${rest#*|}"

      if ! word_in_list "$id" "$SELECTED_PACKAGES"; then
        continue
      fi
      ANY_NPX_ENABLED=1

      if [ "$HAS_NPX" -eq 0 ]; then
        warn "npx not found; skipping '$id'."
        continue
      fi

      if [ -z "$raw_args" ] || [ "$raw_args" = "--all" ]; then
        if ! npx_repo_installed "$repo"; then
          info "Installing all skills from $repo"
          npx -y skills add "$repo" --skill '*' "${AGENT_FLAGS[@]}" -g -y
          ok "Installed skills from $repo"
        fi
        # Record newly discovered --all skill names into DESIRED_MANAGED
        while IFS= read -r s_name; do
          if [ -n "$s_name" ]; then
            if [ "$ACT_CLAUDE" -eq 1 ]; then add_desired "skill|claude|$s_name"; fi
            if [ "$ACT_CODEX" -eq 1 ]; then add_desired "skill|codex|$s_name"; fi
            if [ "$ACT_ANTIGRAVITY" -eq 1 ]; then add_desired "skill|antigravity|$s_name"; fi
          fi
        done <<<"$(lockfile_skills_for_repo "$repo")"
      else
        # shellcheck disable=SC2206
        skill_names=($raw_args)
        missing_any=0
        for s_name in "${skill_names[@]}"; do
          if ! npx_skill_installed "$s_name"; then
            missing_any=1
            break
          fi
        done

        if [ "$missing_any" -eq 1 ]; then
          info "Installing skills (${skill_names[*]}) from $repo"
          npx -y skills add "$repo" --skill "${skill_names[@]}" "${AGENT_FLAGS[@]}" -g -y
          ok "Installed skills (${skill_names[*]}) from $repo"
        fi
      fi
    done

    if [ "$ANY_NPX_ENABLED" -eq 1 ] && [ "$MODE" = "update" ] && [ "$HAS_NPX" -eq 1 ]; then
      info "Updating global npx skills packages..."
      npx -y skills update -g
      ok "Updated global npx skills packages"
    fi
  fi
fi

# ----------------------------------------------------------------------------
# Step 5: Sync Impeccable CLI Installer
# ----------------------------------------------------------------------------
if [ "${#IMPECCABLE_SPECS[@]}" -gt 0 ] && word_in_list "impeccable" "$SELECTED_PACKAGES"; then
  PROVIDERS=()
  if [ "$ACT_CLAUDE" -eq 1 ]; then PROVIDERS+=("claude"); fi
  if [ "$ACT_CODEX" -eq 1 ] || [ "$ACT_ANTIGRAVITY" -eq 1 ]; then
    PROVIDERS+=("codex")
  fi

  if [ "${#PROVIDERS[@]}" -gt 0 ]; then
    if [ "$HAS_NPX" -eq 0 ]; then
      warn "npx not found; skipping impeccable installation."
    else
      PROVIDERS_CSV="$(
        IFS=,
        echo "${PROVIDERS[*]}"
      )"

      for entry in "${IMPECCABLE_SPECS[@]}"; do
        rest="${entry#*|}"
        target_ver="${rest%%|*}"
        extra_raw="${rest#*|}"

        need_install=0
        if [ "$MODE" = "update" ]; then
          need_install=1
        else
          if [ "$ACT_CLAUDE" -eq 1 ]; then
            c_ver="$(impeccable_installed_version "$HOME/.claude/skills")"
            if [ -z "$c_ver" ] || { [ "$target_ver" != "latest" ] && [ "$c_ver" != "$target_ver" ]; }; then
              need_install=1
            fi
          fi
          if [ "$ACT_CODEX" -eq 1 ] || [ "$ACT_ANTIGRAVITY" -eq 1 ]; then
            a_ver="$(impeccable_installed_version "$HOME/.agents/skills")"
            if [ -z "$a_ver" ] || { [ "$target_ver" != "latest" ] && [ "$a_ver" != "$target_ver" ]; }; then
              need_install=1
            fi
          fi
        fi

        if [ "$need_install" -eq 1 ]; then
          info "Installing impeccable@${target_ver} (providers: $PROVIDERS_CSV)"
          EXTRA_ARGS=()
          if [ -n "$extra_raw" ]; then
            # shellcheck disable=SC2206
            EXTRA_ARGS=($extra_raw)
          fi
          npx -y "impeccable@${target_ver}" install -y \
            --providers="$PROVIDERS_CSV" \
            --scope=global \
            --force \
            ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
          ok "Installed impeccable@${target_ver}"
        fi

        for launcher in \
          "$HOME/.agents/skills/impeccable/scripts/impeccable" \
          "$HOME/.claude/skills/impeccable/scripts/impeccable"; do
          if [ -f "$launcher" ]; then
            sh "$launcher" engine-probe >/dev/null 2>&1 || true
            break
          fi
        done
      done
    fi
  fi
fi

# ----------------------------------------------------------------------------
# Step 6: Sync Local Dotfiles Skills (skills/*/SKILL.md)
# ----------------------------------------------------------------------------
if [ "${#LOCAL_SKILLS[@]}" -gt 0 ]; then
  for s_name in "${LOCAL_SKILLS[@]}"; do
    if ! word_in_list "$s_name" "$SELECTED_PACKAGES"; then
      continue
    fi
    src="$SCRIPT_DIR/$s_name"
    if [ "$ACT_CODEX" -eq 1 ] || [ "$ACT_ANTIGRAVITY" -eq 1 ]; then
      sync_local_skill_link "$s_name" "$src" "$HOME/.agents/skills/$s_name"
    fi
    if [ "$ACT_CLAUDE" -eq 1 ]; then
      sync_local_skill_link "$s_name" "$src" "$HOME/.claude/skills/$s_name"
    fi
  done
fi

# ----------------------------------------------------------------------------
# Persist updated managed ledger & surface unselected catalog hints
# ----------------------------------------------------------------------------
save_managed ${DESIRED_MANAGED[@]+"${DESIRED_MANAGED[@]}"}

UNENABLED=()
for id in ${PKG_IDS[@]+"${PKG_IDS[@]}"}; do
  if ! word_in_list "$id" "$SELECTED_PACKAGES"; then
    UNENABLED+=("$id")
  fi
done

ok "AI skills sync complete ($MODE)"
if [ "${#UNENABLED[@]}" -gt 0 ]; then
  info "Disabled on this machine: ${UNENABLED[*]} (use 'dot skills add' or 'dot skills select' to enable)"
fi
