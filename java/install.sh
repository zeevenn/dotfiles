#!/usr/bin/env bash
#
# Install JDKs via Homebrew with interactive vendor/version selection.

set -e

DOTFILES_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck source=script/lib/ui.sh
. "$DOTFILES_ROOT/script/lib/ui.sh"

if ! command -v brew &>/dev/null; then
  echo "  Homebrew not found, skipping Java installation"
  exit 0
fi

VENDORS=(
  "zulu (Azul, popular for macOS/ARM)"
  "temurin (Eclipse Adoptium, community)"
  "corretto (Amazon)"
  "oracle-jdk (Oracle, commercial)"
  "microsoft-openjdk (Microsoft)"
  "graalvm-jdk (Oracle GraalVM, native-image)"
  "semeru-jdk-open (IBM OpenJ9)"
  "sapmachine-jdk (SAP)"
)
VERSIONS=(8 11 17 21 25)

# Interactive mode with shared Clack-style TTY selector (Bash 3.2+ compatible)
if [[ -t 0 ]] && [[ -t 2 ]]; then
  ui_intro "java install"
  selected_vendors=$(ui_multiselect "Select JDK vendors" "zulu" "${VENDORS[@]}") || exit 130
  if [[ -z "$selected_vendors" ]]; then
    ui_outro "No vendor selected, skipping"
    exit 0
  fi

  selected_versions=$(ui_multiselect "Select Java versions" "17 21" "${VERSIONS[@]}") || exit 130
  if [[ -z "$selected_versions" ]]; then
    ui_outro "No version selected, skipping"
    exit 0
  fi
  ui_outro "Installing selected JDKs"

  for vendor in $selected_vendors; do
    for version in $selected_versions; do
      cask="${vendor}@${version}"
      if brew info --cask "$cask" &>/dev/null; then
        echo "  Installing $cask..."
        brew install --cask "$cask" 2>/dev/null || true
      else
        echo "  $cask not available, skipping"
      fi
    done
  done
else
  # Non-interactive fallback: install common defaults
  brew install --cask zulu@17 2>/dev/null || true
  brew install --cask temurin@21 2>/dev/null || true
fi

exit 0
