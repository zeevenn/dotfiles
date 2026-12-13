# Loaded after compinit by zshrc.
if (( $+commands[rustup] )); then
  _dotfiles_cache_completion rustup rustup rustup completions zsh

  # Cargo's script invokes _cargo itself, so load it lazily on first completion.
  _cargo() {
    eval "$(rustup completions zsh cargo)"
  }
  compdef _cargo cargo
fi
