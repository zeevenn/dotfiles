# Shared @clack/prompts-style terminal UI helpers (pure Bash 3.2+, zero dependencies).
# Source from dotfiles scripts:
#   . "$DOTFILES_ROOT/script/lib/ui.sh"

if [ -n "${_DOTFILES_UI_SH_LOADED:-}" ]; then
  return 0
fi
_DOTFILES_UI_SH_LOADED=1

_UI_RESET='\033[0m'
_UI_BOLD='\033[1m'
_UI_DIM='\033[2m'
_UI_RED='\033[31m'
_UI_GREEN='\033[32m'
_UI_CYAN='\033[36m'
_UI_GRAY='\033[90m'

_ui_word_in_list() {
  local needle="$1"
  local list="$2"
  case " $list " in
    *" $needle "*) return 0 ;;
    *) return 1 ;;
  esac
}

ui_intro() {
  local title="$1"
  printf '\n%b┌%b  %b%s%b\n%b│%b\n' \
    "$_UI_GRAY" "$_UI_RESET" "$_UI_BOLD" "$title" "$_UI_RESET" \
    "$_UI_GRAY" "$_UI_RESET" >&2
}

ui_outro() {
  local msg="$1"
  printf '%b└%b  %b%s%b\n\n' \
    "$_UI_GRAY" "$_UI_RESET" "$_UI_GREEN" "$msg" "$_UI_RESET" >&2
}

# Interactive multi-select prompt in @clack/prompts style.
# Usage: chosen="$(ui_multiselect "Title" "preselected id1 id2" "id1 (desc1)" "id2 (desc2)")"
# Outputs space-separated selected IDs to stdout; renders UI to stderr.
# Exits 130 on cancel (q / Esc / Ctrl-C).
ui_multiselect() {
  local title="$1"
  local preselected_words="$2"
  shift 2
  local options=("$@")

  if [ "${#options[@]}" -eq 0 ]; then
    return 0
  fi

  # Interactive TTY mode
  if [ -t 0 ] && [ -t 2 ] && [ -r /dev/tty ]; then
    local count="${#options[@]}"
    local ids=()
    local metas=()
    local checked=()
    local max_id_len=0
    local i opt id meta

    for (( i = 0; i < count; i++ )); do
      opt="${options[$i]}"
      id="${opt%% *}"
      if [ "$opt" = "$id" ]; then
        meta=""
      else
        meta="${opt#"$id"}"
        meta="${meta# }"
        case "$meta" in
          \(*\))
            meta="${meta#(}"
            meta="${meta%)}"
            ;;
        esac
      fi
      ids[$i]="$id"
      metas[$i]="$meta"
      if [ "${#id}" -gt "$max_id_len" ]; then
        max_id_len="${#id}"
      fi
      if _ui_word_in_list "$id" "$preselected_words"; then
        checked[$i]=1
      else
        checked[$i]=0
      fi
    done

    local total_lines=$(( count + 2 ))
    local cursor=0
    local first_draw=1

    _ui_cancel_multiselect() {
      printf '\033[%dA\033[J' "$total_lines" >&2
      printf '%b■%b  %s\n%b│%b  %bCancelled%b\n%b└%b\n\033[?25h' \
        "$_UI_RED" "$_UI_RESET" "$title" \
        "$_UI_GRAY" "$_UI_RESET" "$_UI_DIM" "$_UI_RESET" \
        "$_UI_GRAY" "$_UI_RESET" >&2
      exit 130
    }

    trap '_ui_cancel_multiselect' INT TERM
    printf '\033[?25l' >&2

    while true; do
      if [ "$first_draw" -eq 0 ]; then
        printf '\033[%dA' "$total_lines" >&2
      fi
      first_draw=0

      # Header line
      printf '\033[2K\r%b◆%b  %b%s%b\n' \
        "$_UI_CYAN" "$_UI_RESET" "$_UI_BOLD" "$title" "$_UI_RESET" >&2

      # Option lines
      for (( i = 0; i < count; i++ )); do
        id="${ids[$i]}"
        meta="${metas[$i]}"
        local box=""
        if [ "${checked[$i]}" -eq 1 ]; then
          box="${_UI_GREEN}◼${_UI_RESET}"
        elif [ "$i" -eq "$cursor" ]; then
          box="${_UI_CYAN}◻${_UI_RESET}"
        else
          box="${_UI_GRAY}◻${_UI_RESET}"
        fi

        if [ "$i" -eq "$cursor" ]; then
          if [ -n "$meta" ]; then
            printf '\033[2K\r%b│%b  %b %b%-*s%b  %b%s%b\n' \
              "$_UI_CYAN" "$_UI_RESET" "$box" \
              "$_UI_BOLD" "$max_id_len" "$id" "$_UI_RESET" \
              "$_UI_GRAY" "$meta" "$_UI_RESET" >&2
          else
            printf '\033[2K\r%b│%b  %b %b%s%b\n' \
              "$_UI_CYAN" "$_UI_RESET" "$box" \
              "$_UI_BOLD" "$id" "$_UI_RESET" >&2
          fi
        else
          if [ -n "$meta" ]; then
            printf '\033[2K\r%b│%b  %b %b%-*s%b  %b%s%b\n' \
              "$_UI_CYAN" "$_UI_RESET" "$box" \
              "$_UI_DIM" "$max_id_len" "$id" "$_UI_RESET" \
              "$_UI_GRAY" "$meta" "$_UI_RESET" >&2
          else
            printf '\033[2K\r%b│%b  %b %b%s%b\n' \
              "$_UI_CYAN" "$_UI_RESET" "$box" \
              "$_UI_DIM" "$id" "$_UI_RESET" >&2
          fi
        fi
      done

      # Footer hint line
      printf '\033[2K\r%b└%b  %b↑/↓ move · space toggle · a all · enter confirm%b\n' \
        "$_UI_CYAN" "$_UI_RESET" "$_UI_GRAY" "$_UI_RESET" >&2

      local key=""
      if ! IFS= read -rsn1 key </dev/tty; then
        _ui_cancel_multiselect
      fi

      case "$key" in
        ""|$'\r'|$'\n')
          break
          ;;
        " ")
          checked[$cursor]=$(( 1 - checked[$cursor] ))
          ;;
        k)
          cursor=$(( (cursor - 1 + count) % count ))
          ;;
        j)
          cursor=$(( (cursor + 1) % count ))
          ;;
        a|A)
          local any_unchecked=0
          for (( i = 0; i < count; i++ )); do
            if [ "${checked[$i]}" -eq 0 ]; then
              any_unchecked=1
              break
            fi
          done
          for (( i = 0; i < count; i++ )); do
            checked[$i]=$any_unchecked
          done
          ;;
        q|Q)
          _ui_cancel_multiselect
          ;;
        $'\033')
          local seq=""
          if [ "${BASH_VERSINFO[0]:-3}" -ge 4 ]; then
            IFS= read -rsn2 -t 0.05 seq </dev/tty || seq=""
          else
            IFS= read -rsn2 -t 1 seq </dev/tty || seq=""
          fi
          case "$seq" in
            "[A"|"OA")
              cursor=$(( (cursor - 1 + count) % count ))
              ;;
            "[B"|"OB")
              cursor=$(( (cursor + 1) % count ))
              ;;
            "")
              _ui_cancel_multiselect
              ;;
          esac
          ;;
      esac
    done

    trap - INT TERM

    local chosen_ids=()
    local summary=""
    for (( i = 0; i < count; i++ )); do
      if [ "${checked[$i]}" -eq 1 ]; then
        chosen_ids+=("${ids[$i]}")
        if [ -n "$summary" ]; then
          summary="${summary}, ${ids[$i]}"
        else
          summary="${ids[$i]}"
        fi
      fi
    done

    # Collapse active prompt into a clean completed step
    printf '\033[%dA\033[J' "$total_lines" >&2
    printf '%b◇%b  %s\n%b│%b  %b%s%b\n%b│%b\n\033[?25h' \
      "$_UI_GREEN" "$_UI_RESET" "$title" \
      "$_UI_GRAY" "$_UI_RESET" "$_UI_DIM" "${summary:-none}" "$_UI_RESET" \
      "$_UI_GRAY" "$_UI_RESET" >&2

    printf '%s\n' "${chosen_ids[*]+"${chosen_ids[*]}"}"
    return 0
  fi

  # Non-TTY fallback
  echo "" >&2
  echo "$title" >&2
  local opt
  for opt in "${options[@]}"; do
    echo "  - $opt" >&2
  done
  printf "Enter space-separated names (default: %s): " "$preselected_words" >&2
  local reply=""
  read -r reply || exit 130
  if [ -z "$reply" ]; then
    printf '%s\n' "$preselected_words"
  else
    printf '%s\n' "$reply"
  fi
}
