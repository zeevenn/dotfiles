# GRC colorizes nifty unix tools all over the place
if (( $+commands[grc] )); then
  if [[ -r /opt/homebrew/etc/grc.zsh ]]; then
    source /opt/homebrew/etc/grc.zsh
  elif [[ -r /usr/local/etc/grc.zsh ]]; then
    source /usr/local/etc/grc.zsh
  elif (( $+commands[brew] )); then
    source "$(brew --prefix)/etc/grc.zsh"
  fi
fi
