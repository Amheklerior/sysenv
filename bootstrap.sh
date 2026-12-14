#!/usr/bin/env bash

# Prevent the script from continuing silently after something goes wrong
#   -e            exit immediately on any error
#   -u            treat unset vars as errors
#   -o pipefail   make pipelines fail if any command in them fails
set -euo pipefail

TARGET_DIR="$HOME/dev/personal/sysenv"

# ------------------------------------------------------------------------------
# COLORS & FORMATTING
# ------------------------------------------------------------------------------
# Color and style variables for terminal output (when run on interactive shells).
# ------------------------------------------------------------------------------

if [[ -t 1 ]]; then
  readonly RED=$'\033[0;31m'
  readonly YELLOW=$'\033[0;33m'
  readonly GREEN=$'\033[0;32m'
  readonly GREY=$'\033[0;37m'
  readonly BOLD=$'\033[1m'
  readonly RESET=$'\033[0m'
else
  readonly RED='' YELLOW='' GREEN='' GREY='' BOLD='' RESET=''
fi

# ------------------------------------------------------------------------------
# LOGGING
# ------------------------------------------------------------------------------
# Helpers for consistent, color-coded log output.
# ------------------------------------------------------------------------------

log() { echo -e "${BOLD}[INFO] $*${RESET}"; }
trace() { echo -e "${GREY}$*${RESET}"; }
success() { echo -e "${GREEN}${BOLD}[OK] $*${RESET}"; }
warn() { echo -e "${YELLOW}${BOLD}[WARN] $*${RESET}" >&2; }
error() { echo -e "${RED}${BOLD}[ERROR] $*${RESET}" >&2; }

# ------------------------------------------------------------------------------
# PARSE FLAGS
# ------------------------------------------------------------------------------
# Reads optional flags passed to the bootstrap script and sets up env variables.
# ------------------------------------------------------------------------------

usage() {
  cat <<EOF
${BOLD}Usage:${RESET} $(basename "$0") [OPTIONS]

Bootstrap a new macOS machine with the full development environment.

${BOLD}Options:${RESET}
  ${BOLD}--use-local-repo${RESET}   Skip cloning/updating the repo and its submodules.
                     Use this when the repository is already present at $TARGET_DIR.
  ${BOLD}-h, --help${RESET}         Show this help message and exit
EOF
}

USE_LOCAL_REPO=0

while [[ $# -gt 0 ]]; do
  case "$1" in
  -h | --help)
    usage
    exit 0
    ;;
  --use-local-repo)
    USE_LOCAL_REPO=1
    shift
    ;;
  *)
    warn "Unknown flag: $1. Ignored."
    shift
    ;;
  esac
done

readonly USE_LOCAL_REPO

# ------------------------------------------------------------------------------
# CHECK OS REQUIREMENTS
# ------------------------------------------------------------------------------
# This script is intended for macOS systems running on Apple Silicon only.
# Exits early with an error if the requirements are not met.
# ------------------------------------------------------------------------------

log "checking system requirements..."

if [ "$(uname -s)" != "Darwin" ]; then
  error "This script requires macOS. Detected OS: $(uname -s)"
  exit 1
else
  trace "OS check passed."
fi

if [ "$(uname -m)" != "arm64" ]; then
  error "This script requires an Apple Silicon processor. Detected architecture: $(uname -m)"
  exit 1
else
  trace "Architecture check passed."
fi

success "Running on a MacOS system with Apple Silicon architecture!"

# ------------------------------------------------------------------------------
# SUDO AUTHENTICATION
# ------------------------------------------------------------------------------
# Prompt for sudo credentials upfront and keep the session alive for the entire
# duration of the script, so subsequent sudo calls never prompt mid-run.
# ------------------------------------------------------------------------------

log "Requesting sudo credentials..."
trace "The bootstrap script requires sudo privileges for things like:"
trace "   - installing homebrew and some applications"
trace "   - setup zsh as the default shell"
trace "   - setup touch-id for sudo access"
trace "   - setup broad system preferences"
trace "   - etc..."

sudo -v
while true; do
  sudo -n true
  sleep 60
  kill -0 "$$" || exit
done 2>/dev/null &

# kill background process immediately when main script exits
SUDO_KEEPALIVE_PID=$!
trap 'kill "$SUDO_KEEPALIVE_PID" 2>/dev/null' EXIT

# ------------------------------------------------------------------------------
# HOMEBREW
# ------------------------------------------------------------------------------
# Homebrew is the package manager used to install any other dependency and tool.
# If it is not already present, install it and make it available on the PATH.
# Homebrew-managed binaries take precedence over system ones. Finally,
# analytics are disabled.
# ------------------------------------------------------------------------------

# install homebrew
if ! command -v brew &>/dev/null; then
  log "Installing Homebrew..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  eval "$(/opt/homebrew/bin/brew shellenv)"
  success "Homebrew installed."
else
  trace "Homebrew already installed."
fi

# disable homebrew analytics
if ! brew analytics state | grep -q "disabled"; then
  brew analytics off
  trace "disabled homebrew analytics"
fi

# ------------------------------------------------------------------------------
# DEPENDENCIES
# ------------------------------------------------------------------------------
# Installs the tools required by the bootstrap itself via Homebrew.
#   - stow:       symlink farm manager, used to link dotfiles into $HOME.
#   - 1password:  password manager, holding the SSH keys and acting as SSH agent.
#   - 1password-cli: the `op` CLI to interact with 1Password.
# ------------------------------------------------------------------------------

trace "Installing script dependencies..."
brew install stow
brew install --cask 1password 1password-cli

# ------------------------------------------------------------------------------
# 1PASSWORD SSH AGENT
# ------------------------------------------------------------------------------
# SSH private keys live only inside 1Password, which also acts as the SSH agent.
# The agent must be up before cloning, as the repo and its private submodules
# are cloned over SSH. This requires a manual step: signing into 1Password and
# enabling its SSH agent. The script waits until the agent serves the keys.
#
# WARN: no agent config (agent.toml) is installed yet at this point, so the agent
#   only serves keys from the default vaults (Private/Personal, and Employee for
#   business accounts). The `github-auth` key MUST live in the personal account's
#   Private vault, or the clone below fails.
#
# NOTE: `ssh-add -l` exits 0 when the agent lists keys, 1 when it's reachable but
#   serves no keys, and 2 when it's not reachable at all.
# ------------------------------------------------------------------------------

# the real 1Password agent socket (the ssh setup later symlinks it to a
# space-free path, referenced by the ssh config)
OP_AGENT_SOCK="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"

log "Checking the 1Password SSH agent..."

until SSH_AUTH_SOCK="$OP_AGENT_SOCK" ssh-add -l &>/dev/null; do
  warn "The 1Password SSH agent isn't serving any keys yet."
  trace "Manual steps required:"
  trace "   1. open 1Password and sign in to your personal account (and the work one, optionally)"
  trace "   2. go to Settings → Developer, and enable 'Use the SSH agent'"
  trace "   3. make sure 1Password is unlocked"
  trace "   4. make sure the 'github-auth' key is in the personal account's Private vault"
  open -a "1Password" || true
  read -r -p "Press Enter once done to check again (Ctrl+C to abort)..." </dev/tty
done

trace "1Password SSH agent is serving the following keys:"
SSH_AUTH_SOCK="$OP_AGENT_SOCK" ssh-add -l

success "1Password SSH agent ready."

# ------------------------------------------------------------------------------
# PIN GITHUB SSH HOST KEYS
# ------------------------------------------------------------------------------
# Adds GitHub's official SSH host keys to known_hosts before the first SSH
# connection, so ssh never asks to blindly trust an unknown host key. The keys
# come from GitHub's public meta API over HTTPS (no authentication needed), and
# are parsed with macOS's built-in `plutil` (no jq required).
#
# NOTE: `plutil -extract <array> raw` returns the number of items in the array.
#
# Docs: https://docs.github.com/en/rest/meta/meta#get-github-meta-information
# ------------------------------------------------------------------------------

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"

if ssh-keygen -F github.com &>/dev/null; then
  trace "GitHub's SSH host keys already in ~/.ssh/known_hosts."
else
  GH_META="$(curl -fsSL https://api.github.com/meta)"
  GH_HOST_KEYS_COUNT="$(plutil -extract ssh_keys raw -o - - <<<"$GH_META")"

  if [[ ! "$GH_HOST_KEYS_COUNT" =~ ^[1-9][0-9]*$ ]]; then
    error "Couldn't read GitHub's SSH host keys from its meta API."
    exit 1
  fi

  for ((i = 0; i < GH_HOST_KEYS_COUNT; i++)); do
    echo "github.com $(plutil -extract "ssh_keys.$i" raw -o - - <<<"$GH_META")" >>"$HOME/.ssh/known_hosts"
  done

  unset GH_META GH_HOST_KEYS_COUNT
  trace "Added GitHub's SSH host keys to ~/.ssh/known_hosts."
fi

# ------------------------------------------------------------------------------
# REPOSITORY SETUP
# ------------------------------------------------------------------------------
# Clones my development environment repo into the new machine, including its
# submodules, over SSH. In case the repo already exists, just update it with the
# latest changes, making sure to also update its submodules.
#
# NOTE: `bootstrap_git` runs git with an SSH setup that only applies to these
#   commands, as the real ssh config (from the ssh submodule) isn't installed yet:
#   - SSH_AUTH_SOCK points ssh to the real 1Password agent socket
#   - `-F /dev/null` ignores any existing (possibly stale) ssh config
#   - `StrictHostKeyChecking=yes` refuses any host key not pinned above
# ------------------------------------------------------------------------------

bootstrap_git() {
  SSH_AUTH_SOCK="$OP_AGENT_SOCK" \
    GIT_SSH_COMMAND="ssh -F /dev/null -o StrictHostKeyChecking=yes" \
    git "$@"
}

if ((USE_LOCAL_REPO)); then
  trace "Using local repository (--use-local-repo); skipping clone/update."
else
  if [ ! -d "$TARGET_DIR" ]; then
    log "Cloning the 'sysenv' repository..."
    mkdir -p "$(dirname "$TARGET_DIR")"
    bootstrap_git clone --recurse-submodules git@github.com:Amheklerior/sysenv.git "$TARGET_DIR"
  else
    log "Repo 'sysenv' already present. Updating..."
    bootstrap_git -C "$TARGET_DIR" pull --ff-only
    git -C "$TARGET_DIR" submodule sync --recursive
    bootstrap_git -C "$TARGET_DIR" submodule update --init --recursive
  fi

  success "Repository ready."
fi

# ------------------------------------------------------------------------------
# SSH SETUP
# ------------------------------------------------------------------------------
# Wires ssh to the 1Password agent: host config, public keys, agent config (the
# agent.toml, narrowing the served keys down to the listed ones), and the
# space-free agent socket symlink. Then verifies GitHub access through it.
# ------------------------------------------------------------------------------

log "Setting up SSH..."

bash "$TARGET_DIR/ssh/setup.sh" || {
  error "SSH setup failed."
  exit 1
}

# check ssh access
trace "Checking GitHub SSH access (approve the 1Password prompt)..."
gh_auth_output=$(ssh -T git@github.com 2>&1 || true)
if ! echo "$gh_auth_output" | grep -q "successfully authenticated"; then
  error "SSH connection to GitHub failed. Check the 1Password SSH agent and run again."
  exit 1
else
  trace "SSH connection to GitHub verified."
fi

success "SSH configured."

# ------------------------------------------------------------------------------
# INSTALL PACKAGES
# ------------------------------------------------------------------------------
# Install all packages, applications, Mac App Store apps, and VS Code extensions
# defined in the Brewfile. The bundle is globally available where Homebrew expects
# it (~/.config/homebrew/Brewfile) via a symlink.
#
# NOTE: the script won't interrupt on packages installation failures.
# NOTE: HOMEBREW_CASK_OPTS is set to bypass macOS Gatekeeper for cask installs.
#
# ------------------------------------------------------------------------------

export HOMEBREW_BUNDLE_FILE_GLOBAL="$HOME/.config/homebrew/Brewfile"
export HOMEBREW_CASK_OPTS="--no-quarantine"
mkdir -p "$(dirname "$HOMEBREW_BUNDLE_FILE_GLOBAL")"

# symlink the Brewfile bundle to be globally available
trace "Symlinking the Brewfile to $HOMEBREW_BUNDLE_FILE_GLOBAL"
ln -sf "$TARGET_DIR/packages/Brewfile" "$HOMEBREW_BUNDLE_FILE_GLOBAL"

# install all packages, application, and vscode extensions from the bundle
if ! brew bundle check --global; then
  log "Installing missing packages from Brewfile..."
  brew bundle install --global --verbose ||
    warn "Some packages failed to install, continuing..."
fi

success "Packages installed."

# ------------------------------------------------------------------------------
# SETUP DOCKER
# ------------------------------------------------------------------------------
# Makes the Homebrew-installed docker CLI plugins (compose, buildx) discoverable
# by the docker CLI, by symlinking them into ~/.docker/cli-plugins, and sets the
# macOS keychain as the registry credentials store.
#
# NOTE: ~/.docker/config.json is rewritten by docker itself, so it's created
#       here only if missing rather than being managed as a dotfile.
# NOTE: the colima VM is not started here, it's started on demand (`dstart`).
#
# ------------------------------------------------------------------------------

DOCKER_PLUGINS_DIR="$HOME/.docker/cli-plugins"
mkdir -p "$DOCKER_PLUGINS_DIR"

trace "Linking docker CLI plugins into $DOCKER_PLUGINS_DIR"
for plugin in docker-compose docker-buildx; do
  ln -sfn "$(brew --prefix)/opt/$plugin/bin/$plugin" "$DOCKER_PLUGINS_DIR/$plugin"
done

if [[ ! -f "$HOME/.docker/config.json" ]]; then
  trace "Creating docker config with the keychain credentials store"
  echo '{ "credsStore": "osxkeychain" }' >"$HOME/.docker/config.json"
fi

success "Docker set up."

# ------------------------------------------------------------------------------
# USER TOOLS DIRS
# ------------------------------------------------------------------------------
# Creates the dirs where my own CLI tools get linked: commands into ~/.local/bin
# and zsh completions into ~/.local/share/zsh/site-functions. Both are added to
# path/fpath in .zshenv.
# ------------------------------------------------------------------------------

mkdir -p "$HOME/.local/bin"
mkdir -p "${XDG_DATA_HOME:-$HOME/.local/share}/zsh/site-functions"

success "User tools dirs ready."

# ------------------------------------------------------------------------------
# SETUP SHELL
# ------------------------------------------------------------------------------
# Configures Zsh (Homebrew-managed) as the default shell, and updates the
# /var/select/sh symlink so that `sh` resolves to zsh system-wide.
#
# NOTE: the /var/select/sh symlink intentionally points to Apple's system zsh
#   (/bin/zsh), not Homebrew's. This is because that symlink is resolved at early
#   boot before Homebrew paths are available.
#
# ------------------------------------------------------------------------------

log "Configuring Zsh as the default shell..."

# set ZSH as the default system shell
if ! grep -Fxq "$(brew --prefix)/bin/zsh" /etc/shells; then
  trace "setting ZSH as the default system shell"
  echo "$(brew --prefix)/bin/zsh" | sudo tee -a /etc/shells >/dev/null
fi

# set ZSH as the default login shell
if ! [ "$SHELL" = "$(brew --prefix)/bin/zsh" ]; then
  trace "setting ZSH as the default login shell"
  chsh -s "$(brew --prefix)/bin/zsh"
fi

# update `sh` symlink to point to zsh instead of bash
if ! sh --version | grep -q zsh; then
  trace "switch the '/var/select/sh' symlink to '/bin/zsh' over '/bin/bash'"
  sudo ln -sfv /bin/zsh /var/select/sh
fi

success "Zsh configured as the default shell."

# ------------------------------------------------------------------------------
# INSTALL ZSH PLUGINS
# ------------------------------------------------------------------------------
# Installs third-party Zsh plugins that are sourced by .zshrc but not managed
# by Homebrew. Plugins are cloned into ~/.config/plugins/ (matching the
# SHELL_PLUGINS path defined in .zshenv).
#
# Plugins to install are listed in the PLUGINS array below:
#   - fzf-tab: replaces zsh's default completion menu with fzf-powered fuzzy search
#
# NOTE: --depth 1 fetches only the latest commit, skipping full history since
#   we only need the working tree of a third-party plugin, not its git history.
#
# ------------------------------------------------------------------------------

log "Installing Zsh plugins..."

PLUGINS=(
  "Aloxaf/fzf-tab"
)

ZSH_PLUGINS_DIR="$HOME/.config/plugins"
mkdir -p "$ZSH_PLUGINS_DIR"

for plugin in "${PLUGINS[@]}"; do
  repo="$(basename "$plugin")"
  if [ ! -d "$ZSH_PLUGINS_DIR/$repo" ]; then
    git clone --depth 1 "https://github.com/${plugin}.git" "$ZSH_PLUGINS_DIR/$repo"
  else
    trace "Repo $plugin already present."
  fi
done

success "Zsh plugins installed."

# ------------------------------------------------------------------------------
# BACKUP PRE-EXISTING DOTFILES
# ------------------------------------------------------------------------------
# Before symlinking, check for any pre-existing files or directories at the
# stow target locations. If found and not already stow symlinks, move them
# into a `~/.dotbak/<timestamp>/` backup dir to avoid conflicts.
# ------------------------------------------------------------------------------

DOTFILES_BACKUP_DIR="$HOME/.dotbak/$(date +%Y%m%d_%H%M%S)"

# these are the actual dot-files that will be symlinked with stow
DOTFILES_FILES=(
  ".gitconfig"
  ".zalias"
  ".zshenv"
  ".zshrc"
  ".config/starship.toml"
  "dev/personal/.markdownlintrc"
  "dev/personal/.prettierrc"
  "dev/personal/mise.toml"
)

# these are the dirs that will be symlinked as is with stow, so check these
# as single units rather than dealing with their files directly
DOTFILES_DIRS=(
  ".config/delta"
  ".config/ghostty"
  ".config/git"
  ".config/nvim"
  ".config/zsh"
)

for f in "${DOTFILES_FILES[@]}"; do
  if [ -e "$HOME/$f" ] && [ ! -L "$HOME/$f" ]; then
    mkdir -p "$(dirname "$DOTFILES_BACKUP_DIR/$f")"
    mv "$HOME/$f" "$DOTFILES_BACKUP_DIR/$f"
    warn "Backed up ~/$f → $DOTFILES_BACKUP_DIR/$f"
  fi
done

for d in "${DOTFILES_DIRS[@]}"; do
  if [ -d "$HOME/$d" ] && [ ! -L "$HOME/$d" ]; then
    mkdir -p "$(dirname "$DOTFILES_BACKUP_DIR/$d")"
    mv "$HOME/$d" "$DOTFILES_BACKUP_DIR/$d"
    warn "Backed up ~/$d → $DOTFILES_BACKUP_DIR/$d"
  fi
done

# ------------------------------------------------------------------------------
# LINK DOTFILES
# ------------------------------------------------------------------------------
# Symlinks all dotfiles from the dotfiles submodule into $HOME using GNU Stow.
# The `~/.config/` is ensured to exist as a real directory so stow descends
# into it and symlinks its subdirectories individually, rather than symlinking
# the entire `~/.config/` dir. Same goes for the `~/dev/personal/` dir.
# ------------------------------------------------------------------------------

log "Linking dotfiles..."

mkdir -p "$HOME/.config"
mkdir -p "$HOME/dev/personal"

stow -R -d "$TARGET_DIR/dotfiles" -t "$HOME" home

success "Dotfiles linked."

# ------------------------------------------------------------------------------
# TOUCH ID SUDO SETUP
# ------------------------------------------------------------------------------
# Enables Touch ID for sudo authentication. Uses /etc/pam.d/sudo_local, which is
# included by macOS and survives system updates (unlike /etc/pam.d/sudo).
#
# NOTE: only enable it on systems where Touch ID hardware is present, silently
#   skip on machines without it (e.g. Mac mini with a third-party keyboard).
#
# ------------------------------------------------------------------------------

PAM_TID_LINE="auth       sufficient     pam_tid.so"
SUDO_LOCAL="/etc/pam.d/sudo_local"

if hidutil list 2>/dev/null | grep -qi "Apple Internal Keyboard"; then
  log "Enabling Touch ID for sudo..."

  # create the `sudo_local` file if doesn't exist (use the template if present)
  if [ ! -f "$SUDO_LOCAL" ] && [ -f "${SUDO_LOCAL}.template" ]; then
    trace "$SUDO_LOCAL file not found. Creating it from template..."
    sudo cp "${SUDO_LOCAL}.template" "$SUDO_LOCAL"
  elif [ ! -f "$SUDO_LOCAL" ]; then
    trace "$SUDO_LOCAL file not found. Creating it from scratch..."
    sudo touch "$SUDO_LOCAL"
  fi

  # add touch-id authorization for sudo rights
  if ! grep -qF "$PAM_TID_LINE" "$SUDO_LOCAL"; then
    echo "$PAM_TID_LINE" | sudo tee -a "$SUDO_LOCAL" >/dev/null
  else
    trace "Touch ID already enabled for sudo."
  fi

  success "Touch ID for sudo enabled."
else
  warn "Touch ID hardware not detected, skipping."
fi

# ------------------------------------------------------------------------------
# WORK ENV SETUP
# ------------------------------------------------------------------------------

log "Setting up work environment..."
trace "You'll be prompted to log in to the company npm registry..."

bash "$TARGET_DIR/work/setup.sh" || {
  error "Work environment setup failed."
  exit 1
}
success "Work environment is configured."

# ------------------------------------------------------------------------------
# THE END
# ------------------------------------------------------------------------------
# ...and they lived happily ever after!
# ------------------------------------------------------------------------------

success "🤘 Bootstrap complete!"
trace "Restart the system to apply all changes."
