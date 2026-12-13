# dotfiles

Mac setup for development. Inspired by [Zach Holman](https://github.com/holman)'s [dotfiles](https://github.com/holman/dotfiles).

## What's inside

- **Shell & Terminal**: Zsh (with Zinit plugin manager), Tmux, Ghostty terminal
- **Editor**: Neovim with complete configuration (Including LSP, Treesitter, Git integration, AI and etc.)
- **Basic Tools**: Git configuration and SSH setup
- **Development Tools**: Node.js, Python, Ruby, Rust, Docker, React Native
- **System**: macOS defaults, proxy configuration, useful commands and scripts
- **AI Skills**: Declarative `Skillsfile` managing skills & plugins across Claude Code, Codex, and Antigravity

## Improvements over Holman's dotfiles

This setup improves upon the original with better handling of modern XDG-compliant configurations:

### Dot Directory Linking (`.config/`, `.ssh/`)

**Original Holman approach:**

- Only supports `*.symlink` files in the root directory
- No built-in support for XDG Base Directory specification
- Config directories like `.config/` must be managed manually

**This implementation:**

- Automatically handles dot directories (starting with `.`)
- **Always creates target directory as real directory, then symlinks contents individually**
- Example: `.config/nvim/` → `~/.config/nvim/` (subdirectory symlink)
- **Why this is better:**
  - [x] Prevents other apps from polluting your dotfiles repo
  - [x] Allows non-managed configs to coexist (e.g., `~/.config/github-copilot/`)
  - [x] Safer: no risk of entire directory being replaced by apps
  - [x] Follows XDG Base Directory specification

### SSH Configuration

**This implementation adds:**

- Special handling for `.ssh/` directory → linked to `~/.ssh/`
- Example: `.ssh/config` → `~/.ssh/config`
- Keeps SSH keys separate from version control while managing config files

### Directory Structure Example

```text
~/.dotfiles/
├── .config/
│   ├── nvim/          → symlinked to ~/.config/nvim/
│   ├── tmux/          → symlinked to ~/.config/tmux/
│   └── ghostty/       → symlinked to ~/.config/ghostty/
└── .ssh/
    └── config         → symlinked to ~/.ssh/config
```

Result in `$HOME`:

```text
~/
├── .config/              (real directory, can contain other apps' configs)
│   ├── nvim/             → ~/.dotfiles/.config/nvim/
│   ├── tmux/             → ~/.dotfiles/.config/tmux/
│   ├── ghostty/          → ~/.dotfiles/.config/ghostty/
│   ├── github-copilot/   (managed by other app, not in dotfiles)
│   └── ...
└── .ssh/                 (real directory, contains keys)
    ├── config            → ~/.dotfiles/.ssh/config
    ├── id_ed25519        (private key, not in dotfiles)
    └── ...
```

## Topical

Everything's built around topic areas. If you're adding a new area to your forked dotfiles — say,
"Java" — you can simply add a `java` directory and put files in there.

And some special filenames have special meanings:

- **bin/**: Anything in `bin/` will get added to your `$PATH`
- **topic/\*.zsh**: Any `.zsh` files get loaded into your environment
- **topic/path.zsh**: Loaded first to setup `$PATH`
- **topic/completion.zsh**: Loaded last to setup autocomplete
- **topic/\*.symlink**: Gets symlinked to `$HOME` (e.g., `gitconfig.symlink` → `~/.gitconfig`)
- **topic/install.sh**: Executed when you run `script/install`

## Quick Start

### Bootstrap

```bash
git clone https://github.com/YOUR_USERNAME/dotfiles.git ~/.dotfiles
cd ~/.dotfiles

# Run the bootstrap script (setup configs and symlinks)
script/bootstrap

# Install dependencies
script/install

# Now restart shell
exec zsh
```

### Sync Dotfiles

If you want to sync your dotfiles with the latest version from the original repository, run `dot`,
you can find this script in `bin/`.

```bash
dot
```

## Rust

Rust is managed with [rustup](https://rust-lang.org/tools/install/). The installer
is included in `script/install`, or can be run separately:

```bash
bash rust/install.sh
exec zsh
```

This installs the stable toolchain with Cargo, rustfmt, Clippy, rust-analyzer,
and standard library sources. Re-running the installer preserves an existing
default toolchain. Zsh loads the Cargo binary path and Rust/Cargo completions
automatically, respecting a custom `CARGO_HOME`.

```bash
rustup update stable        # Update stable Rust
rustup show                 # Show toolchains and the active version
cargo new hello-rust        # Create a project
cd hello-rust
cargo run                   # Build and run
cargo test                  # Run tests
cargo fmt                   # Format code
cargo clippy                # Lint code
```

For a project-specific toolchain, add a `rust-toolchain.toml` in that project;
rustup selects it automatically. Cargo caches and installed toolchains stay
outside this repository in `~/.cargo` and `~/.rustup`.

Neovim enables LazyVim's Rust extra for rust-analyzer completion, navigation,
diagnostics, formatting, and Cargo.toml dependency assistance. Open a Rust file
after installation to load the language support.

## AI Skills

Global AI skills and plugins are declared in [`skills/Skillsfile`](skills/Skillsfile) and synced by [`skills/install.sh`](skills/install.sh) across **Claude Code**, **Codex**, and **Antigravity** (whichever are installed on the machine):

- **Native Marketplace Plugins (`marketplace` + `plugin`)**: Installed natively in Claude Code and Codex (preserving slash namespaces and lifecycle hooks), and mounted zero-copy into Antigravity via `~/.gemini/config/skills.json` without duplicating files in `~/.agents/skills/`.
- **Standard `SKILL.md` Packages (`skill`)**: Installed globally via `npx skills add -g` into `~/.agents/skills/` and `~/.claude/skills/`.
- **Dedicated CLI Installers (`impeccable`)**: Runs Impeccable's official installer per agent build and warms its engine cache.
- **Local Custom Skills (`skills/<name>/SKILL.md`)**: Auto-discovered alongside `Skillsfile` and symlinked into `~/.agents/skills/<name>` (and `~/.claude/skills/<name>` if `claude` is enabled).

### Included by Default

| Source                                                 | Directive                           | Purpose                                                                                                |
| ------------------------------------------------------ | ----------------------------------- | ------------------------------------------------------------------------------------------------------ |
| [PM Skills](https://github.com/phuryn/pm-skills)       | `marketplace` + 8 `plugin` packs    | Discovery, strategy, execution, market research, analytics, GTM, marketing, and PM toolkit             |
| [Ponytail](https://github.com/DietrichGebert/ponytail) | `marketplace` + `ponytail@ponytail` | Minimal, complete code changes, reviews, and repo audits (trust hooks via `/hooks` on first Codex run) |
| [Impeccable](https://github.com/pbakaus/impeccable)    | `impeccable latest --no-hooks`      | Frontend design, critique, polish, and UI audits without background edit hooks                         |

### Lifecycle & Commands

`skills/Skillsfile` serves as the catalog, while each machine stores its own selected target agents, enabled packages, and managed receipt ledger in `~/.local/state/dotfiles-skills/` (outside Git):

```bash
dot skills                  # Sync enabled skills (prompts interactively on first run)
dot skills select           # Re-select target agents & enabled packages on this machine
dot skills add [pkg...]     # Enable & install package(s) from Skillsfile
dot skills remove [pkg...]  # Uninstall package(s) from this machine
dot skills --status         # Show target agents, enabled packages, and versions
dot skills --update         # Upgrade all enabled marketplaces, plugins, and skills
```

- **First-Time Initialization**: Prompts interactively to pick which detected agents (defaults to `codex` and `antigravity`; `claude` can also be toggled or enabled via `--all`) and which `Skillsfile` / local skill packages to enable on the current machine (for example, keeping a work laptop minimal).
- **Switching Agents / Uninstalling**: Unchecking an agent or package via `dot skills select` (or running `dot skills remove`, or deleting an entry from `Skillsfile`) diffs against `~/.local/state/dotfiles-skills/managed.list` and uninstalls only items previously managed by `Skillsfile`, leaving manually installed skills untouched.
- **Adding Future Skills**: Append a line to [`skills/Skillsfile`](skills/Skillsfile) or create `skills/<name>/SKILL.md`, then run `dot skills add <name>` (or `dot skills select`).

## ZSH Plugins

Plugins are managed by [Zinit](https://github.com/zdharma-continuum/zinit) in `zsh/zinit.zsh`:

- `zsh-users/zsh-autosuggestions` - Command suggestions as you type
- `zsh-users/zsh-syntax-highlighting` - Syntax highlighting
- `paulirish/git-open` - Open repo in browser

Update plugins:

```bash
zinit update
```

## Customization

### Private Configuration

Sensitive data goes in `~/.localrc` or `~/.dotfiles/xxx/env.local` (automatically sourced firstly, not tracked):

```bash
# ~/.localrc
export SECRET = ***

# Or ~/.dotfiles/xxx/env.local
export SECRET = ***
```

### Add New Topics

Create a new directory (e.g., `rust/`) and add files:

- `rust/install.sh` - Toolchain and component installation
- `rust/completion.zsh` - Command completions
- `rust/path.zsh` - PATH additions

They'll be automatically loaded!

## License

MIT - see [LICENSE](LICENSE)
