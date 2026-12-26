#!/usr/bin/env bash

# Collect all check results — do not abort on individual failures (no -e flag)
set -uo pipefail

# Script state: error/warning counters
errors=0
warnings=0

# ------------------------------------------------------------------------------
# OUTPUT FORMATTING & HELPERS
# ------------------------------------------------------------------------------

if [[ -t 1 ]]; then
  readonly RED='\033[0;31m'
  readonly YELLOW='\033[0;33m'
  readonly GREEN='\033[0;32m'
  readonly GREY='\033[0;37m'
  readonly PURPLE='\033[0;35m'
  readonly BLUE='\033[0;34m'
  readonly BOLD='\033[1m'
  readonly RESET='\033[0m'
else
  readonly RED='' YELLOW='' GREEN='' GREY='' PURPLE='' BLUE='' BOLD='' RESET=''
fi

heading() {
  echo -e "\n${BOLD}## $1${RESET}"
}

info() {
  echo -e "  ${GREY}INFO  $*${RESET}"
}

ok() {
  echo -e "  ${GREEN}${BOLD}OK${RESET}    $*"
}

warn() {
  echo -e "  ${YELLOW}${BOLD}WARN${RESET}  $*"
  ((warnings++))
}

fail() {
  echo -e "  ${RED}${BOLD}ERROR${RESET} $*"
  ((errors++))
}

# ------------------------------------------------------------------------------
# SYSTEM CHECKS
# ------------------------------------------------------------------------------

heading "System"

if [[ "$(uname -s)" == "Darwin" ]]; then
  ok "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
else
  fail "Not running macOS — detected: $(uname -s)"
fi

if [[ "$(uname -m)" == "arm64" ]]; then
  ok "Apple Silicon (arm64)"
else
  fail "Not Apple Silicon — detected: $(uname -m)"
fi

# SIP must stay on: nothing in this setup needs it disabled
if csrutil status 2>/dev/null | grep -q "status: enabled\.$"; then
  ok "System Integrity Protection enabled"
else
  fail "System Integrity Protection not (fully) enabled — reboot into Recovery and run: csrutil enable"
fi

# ------------------------------------------------------------------------------
# HOMEBREW
# ------------------------------------------------------------------------------

heading "Homebrew & Packages"

if ! command -v brew &>/dev/null; then
  fail "Homebrew not installed"
else
  ok "Homebrew $(brew --version | head -1 | awk '{print $2}') installed at ${BLUE}$(brew --prefix)${RESET}"

  if brew analytics 2>/dev/null | grep -q "disabled"; then
    ok "Analytics disabled"
  else
    warn "Analytics may be enabled — run: brew analytics off"
  fi
fi

brewfile="$HOME/.config/homebrew/Brewfile"

if [[ ! -L "$brewfile" ]]; then
  fail "${BLUE}~/.config/homebrew/Brewfile${RESET} symlink not found"
else
  ok "${BLUE}~/.config/homebrew/Brewfile${RESET} ${PURPLE}→ $(readlink "$brewfile")${RESET}"
  info "Running brew bundle check (this may take a moment)..."

  # NOTE: --no-upgrade, or outdated packages would count as missing ones
  if brew bundle check --global --no-upgrade &>/dev/null; then
    ok "All packages installed (Brewfile satisfied)"
  else
    fail "Some packages are missing:"
    brew bundle check --global --no-upgrade --verbose 2>&1 | grep "^→ " | while IFS= read -r pkg; do
      echo "        $pkg"
    done
  fi
fi

# each installed job (~/.config/work/<job>) may bring its own Brewfile
for job_brewfile in "$HOME"/.config/work/*/Brewfile; do
  [[ -f "$job_brewfile" ]] || continue
  job_name=$(basename "$(dirname "$job_brewfile")")
  if brew bundle check --file="$job_brewfile" --no-upgrade &>/dev/null; then
    ok "All ${BLUE}$job_name${RESET} job packages installed"
  else
    fail "Some ${BLUE}$job_name${RESET} job packages are missing:"
    brew bundle check --file="$job_brewfile" --no-upgrade --verbose 2>&1 | grep "^→ " | while IFS= read -r pkg; do
      echo "        $pkg"
    done
  fi
done

# Report only, never upgrade: upgrades run install scripts and can replace
# running apps, so they're meant to be reviewed and applied deliberately.
# NOTE: brew only knows about new versions as of the last `brew update`.
# NOTE: --greedy-auto-updates includes the casks that update themselves, as some
#   of them (e.g. AltTab, KeyClu) have their own updater disabled in favor of brew.
if command -v brew &>/dev/null; then
  if ! brew_outdated=$(brew outdated --json=v2 --greedy-auto-updates 2>/dev/null); then
    warn "Could not check brew packages for updates"
  else
    outdated=$(jq -r '(.formulae + .casks)[]
      | "\(.name) \(.installed_versions | last) → \(.current_version) available — review it, then run: brew upgrade \(.name)"' \
      <<<"$brew_outdated")
    if [[ -z "$outdated" ]]; then
      ok "All brew packages up to date"
    else
      while IFS= read -r pkg; do
        warn "$pkg"
      done <<<"$outdated"
    fi
  fi
fi

# `mas outdated` lines look like: <id> <app name> (<installed> -> <latest>)
if command -v mas &>/dev/null; then
  if ! mas_outdated=$(mas outdated 2>/dev/null); then
    warn "Could not check App Store apps for updates (signed out of the App Store?)"
  elif [[ -z "$mas_outdated" ]]; then
    ok "All App Store apps up to date"
  else
    while read -r app_id app_rest; do
      [[ -n "$app_id" ]] && warn "${app_rest} available — review it, then run: mas upgrade $app_id"
    done <<<"$mas_outdated"
  fi
fi

# ------------------------------------------------------------------------------
# SHELL
# ------------------------------------------------------------------------------

heading "Shell setup"

# NOTE: read from the user record, as `$SHELL` stays stale until the next login
login_shell="$(dscl . -read "$HOME" UserShell 2>/dev/null | awk '{print $2}')"

if [[ "$login_shell" == "/bin/zsh" ]]; then
  ok "Login shell is ${BLUE}/bin/zsh${RESET}"
else
  fail "Login shell is ${BLUE}${login_shell:-unknown}${RESET} (expected ${BLUE}/bin/zsh${RESET}) — run: chsh -s /bin/zsh"
fi

# ------------------------------------------------------------------------------
# GITHUB CLI
# ------------------------------------------------------------------------------

heading "GitHub CLI"

if ! command -v gh &>/dev/null; then
  warn "gh not installed"
else
  ok "gh $(gh --version | head -1 | awk '{print $3}') installed"

  if gh auth status &>/dev/null; then
    gh_user=$(gh api user --jq '.login' 2>/dev/null || echo "unknown")
    ok "Authenticated as $gh_user"

    gh_protocol=$(gh config get git_protocol -h github.com 2>/dev/null)
    if [[ "$gh_protocol" == "ssh" ]]; then
      ok "Git protocol for github.com is ${BLUE}ssh${RESET}"
    else
      fail "Git protocol for github.com is ${BLUE}${gh_protocol:-unset}${RESET} (expected ${BLUE}ssh${RESET}) — run: gh config set git_protocol ssh -h github.com"
    fi
  else
    warn "Not authenticated — run: gh auth login"
  fi
fi

# ------------------------------------------------------------------------------
# DOCKER
# ------------------------------------------------------------------------------

heading "Docker"

if ! command -v docker &>/dev/null; then
  warn "docker not installed"
else
  ok "docker $(docker --version | awk '{print $3}' | tr -d ',') installed"

  for plugin in compose buildx; do
    if docker "$plugin" version &>/dev/null; then
      ok "docker $plugin plugin available"
    else
      warn "docker $plugin plugin not linked — re-run bootstrap"
    fi
  done
fi

if ! command -v colima &>/dev/null; then
  warn "colima not installed"
else
  ok "colima $(colima version | head -1 | awk '{print $3}') installed"

  if colima status &>/dev/null; then
    ok "Colima VM running"
  else
    info "Colima VM stopped — run: dstart"
  fi
fi

# ------------------------------------------------------------------------------
# SSH
# ------------------------------------------------------------------------------

heading "SSH"

# SSH private keys live only inside 1Password, which also acts as the SSH agent.
# The ssh submodule holds the public keys, the host config and the agent config.
ssh_repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ssh"
ssh_agent_sock_link="$HOME/.config/1Password/ssh/agent.sock"
ssh_agent_config="$HOME/.config/1Password/ssh/agent.toml"

# check that $1 is a symlink pointing to $2 (labelled $3 in the output)
check_ssh_symlink() {
  local link="$1" target="$2" label="$3"
  if [[ ! -L "$link" ]]; then
    fail "$label symlink not found — run: ${BLUE}ssh/setup.sh${RESET}"
  elif [[ "$(readlink "$link")" != "$target" ]]; then
    warn "$label ${PURPLE}→ $(readlink "$link")${RESET} ${GREY}(expected → $target)${RESET}"
  else
    ok "$label ${PURPLE}→ $target${RESET}"
  fi
}

if [[ ! -d "$HOME/.ssh" ]]; then
  fail "${BLUE}~/.ssh${RESET} directory not found"
else
  ssh_dir_perms=$(stat -f "%OLp" "$HOME/.ssh")
  if [[ "$ssh_dir_perms" == "700" ]]; then
    ok "${BLUE}~/.ssh${RESET} exists ${GREY}(permissions: 700)${RESET}"
  else
    warn "${BLUE}~/.ssh${RESET} exists but has permissions $ssh_dir_perms ${GREY}(expected 700)${RESET}"
  fi

  # private keys must not be on disk (detected by content, not by file name)
  ssh_private_found=0
  for ssh_file in "$HOME"/.ssh/*; do
    [[ -f "$ssh_file" && ! -L "$ssh_file" ]] || continue
    if head -n 1 "$ssh_file" 2>/dev/null | grep -q "PRIVATE KEY"; then
      warn "Private key file found: ${BLUE}~/.ssh/$(basename "$ssh_file")${RESET} ${GREY}(should only live in 1Password)${RESET}"
      ssh_private_found=1
    fi
  done
  [[ $ssh_private_found -eq 0 ]] && ok "No private key files in ${BLUE}~/.ssh${RESET}"

  # public keys are in place and in sync with the repo
  for ssh_repo_pub in "$ssh_repo_dir"/keys/*.pub; do
    ssh_pub_name=$(basename "$ssh_repo_pub")
    ssh_local_pub="$HOME/.ssh/$ssh_pub_name"

    if [[ ! -f "$ssh_local_pub" ]]; then
      fail "$ssh_pub_name not found in ${BLUE}~/.ssh${RESET} — run: ${BLUE}ssh/setup.sh${RESET}"
    elif ! cmp -s "$ssh_repo_pub" "$ssh_local_pub"; then
      warn "$ssh_pub_name differs from the repo copy — run: ${BLUE}ssh/setup.sh${RESET}"
    else
      ssh_pub_perms=$(stat -f "%OLp" "$ssh_local_pub")
      if [[ "$ssh_pub_perms" == "644" ]]; then
        ok "$ssh_pub_name ${GREY}(permissions: 644)${RESET}"
      else
        warn "$ssh_pub_name has permissions $ssh_pub_perms ${GREY}(expected 644)${RESET}"
      fi
    fi
  done

  # config symlinks
  check_ssh_symlink "$HOME/.ssh/config" "$ssh_repo_dir/hosts/config" "${BLUE}~/.ssh/config${RESET}"

  # the agent config is generated from the base one plus each job's fragment
  if [[ -L "$ssh_agent_config" || ! -f "$ssh_agent_config" ]]; then
    fail "${BLUE}1Password agent.toml${RESET} not generated — run: ${BLUE}ssh/setup.sh${RESET}"
  elif ! cmp -s <(bash "$ssh_repo_dir/setup.sh" --agent-config) "$ssh_agent_config"; then
    warn "${BLUE}1Password agent.toml${RESET} is out of date — run: ${BLUE}ssh/setup.sh${RESET}"
  else
    ok "${BLUE}1Password agent.toml${RESET} up to date ${GREY}(base + installed jobs)${RESET}"
  fi

  # 1Password agent socket
  ssh_agent_sock_ok=0
  if [[ ! -L "$ssh_agent_sock_link" ]]; then
    fail "${BLUE}~/.config/1Password/ssh/agent.sock${RESET} symlink not found — run: ${BLUE}ssh/setup.sh${RESET}"
  elif [[ ! -S "$ssh_agent_sock_link" ]]; then
    fail "1Password agent socket not found — enable it in 1Password → Settings → Developer"
  else
    ok "${BLUE}~/.config/1Password/ssh/agent.sock${RESET} ${PURPLE}→ 1Password agent socket${RESET}"
    ssh_agent_sock_ok=1
  fi

  # the agent serves every key in the repo (matched by key material, not comment)
  # NOTE: `ssh-add -L` exits 1 when the agent serves no keys, 2 when unreachable
  ssh_agent_keys=$(SSH_AUTH_SOCK="$ssh_agent_sock_link" ssh-add -L 2>/dev/null)
  ssh_agent_rc=$?
  if [[ $ssh_agent_sock_ok -eq 0 ]]; then
    info "Skipping agent keys check (no agent socket)"
  elif [[ $ssh_agent_rc -eq 2 ]]; then
    fail "1Password SSH agent not reachable — is 1Password running with the SSH agent enabled?"
  else
    # NOTE: job keys (from ~/.config/work/<job>) are always optional, as the job's
    #   1Password account may legitimately be signed out
    for ssh_repo_pub in "$ssh_repo_dir"/keys/*.pub "$HOME"/.config/work/*/ssh/keys/*.pub; do
      [[ -f "$ssh_repo_pub" ]] || continue
      ssh_key_name=$(basename "$ssh_repo_pub" .pub)
      ssh_key_material=$(awk '{print $2}' "$ssh_repo_pub")

      if grep -qF "$ssh_key_material" <<<"$ssh_agent_keys"; then
        ok "Key ${BLUE}$ssh_key_name${RESET} served by the 1Password agent"
      elif [[ "$ssh_repo_pub" == "$HOME/.config/work/"* ]]; then
        warn "Key ${BLUE}$ssh_key_name${RESET} not served by the 1Password agent ${GREY}(optional: is its account signed in?)${RESET}"
      else
        fail "Key ${BLUE}$ssh_key_name${RESET} not served by the 1Password agent — check 1Password and agent.toml"
      fi
    done
  fi

  # shell tools (e.g. ssh-add) talk to the same agent
  if [[ "${SSH_AUTH_SOCK:-}" == "$ssh_agent_sock_link" ]]; then
    ok "SSH_AUTH_SOCK points to the 1Password agent"
  else
    warn "SSH_AUTH_SOCK is ${SSH_AUTH_SOCK:-unset} ${GREY}(expected $ssh_agent_sock_link)${RESET}"
  fi

  # NOTE: may trigger a 1Password approval prompt (BatchMode doesn't prevent it)
  ssh_test=$(ssh -T git@github.com -o ConnectTimeout=5 -o BatchMode=yes 2>&1 || true)
  if echo "$ssh_test" | grep -q "successfully authenticated"; then
    ok "GitHub SSH authentication works"
  else
    fail "GitHub SSH authentication failed — run: ssh -T git@github.com"
  fi
fi

# ------------------------------------------------------------------------------
# WORK JOBS
# ------------------------------------------------------------------------------
# Each installed job is a ~/.config/work/<job> symlink to its job repo, set up by
# the repo's own install.sh. The base picks up the job's files from there (zsh,
# ssh, agent.toml fragment, Brewfile), so a dangling link silently drops them.
# ------------------------------------------------------------------------------

heading "Work Jobs"

jobs_found=0
for job_link in "$HOME"/.config/work/*; do
  [[ -L "$job_link" ]] || continue
  jobs_found=1
  if [[ -d "$job_link" ]]; then
    ok "Job ${BLUE}$(basename "$job_link")${RESET} ${PURPLE}→ $(readlink "$job_link")${RESET}"
    # the job's git config (e.g. its identity) must be registered for its repos
    job=$(basename "$job_link")
    if [[ -f "$job_link/git/config" ]]; then
      if git config --file "$HOME/.config/work/jobs.gitconfig" --get "includeIf.gitdir:~/work/$job/repos/.path" &>/dev/null; then
        ok "Job ${BLUE}$job${RESET} git config applied to ${PURPLE}~/work/$job/repos/${RESET}"
      else
        fail "Job ${BLUE}$job${RESET} git config not registered in ~/.config/work/jobs.gitconfig — re-run its install.sh"
      fi
    fi
  else
    fail "Job ${BLUE}$(basename "$job_link")${RESET} links to a missing dir ${GREY}($(readlink "$job_link"))${RESET} — re-run its install.sh, or its uninstall.sh"
  fi
done
[[ $jobs_found -eq 0 ]] && info "No job installed ${GREY}(none linked in ~/.config/work)${RESET}"

# ------------------------------------------------------------------------------
# DOTFILES
# ------------------------------------------------------------------------------

heading "Dotfiles"

dotfiles_files=(
  ".gitconfig"
  ".zalias"
  ".zshenv"
  ".zshrc"
  ".config/starship.toml"
  "personal/.markdownlintrc"
  "personal/.prettierrc"
  "personal/mise.toml"
)

dotfiles_dirs=(
  ".config/delta"
  ".config/ghostty"
  ".config/git"
  ".config/nvim"
  ".config/zsh"
)

for dotfile in "${dotfiles_files[@]}" "${dotfiles_dirs[@]}"; do
  dotfile_path="$HOME/$dotfile"
  if [[ -L "$dotfile_path" ]]; then
    ok "${BLUE}~/$dotfile${RESET} ${PURPLE}→ $(readlink "$dotfile_path")${RESET}"
  elif [[ -e "$dotfile_path" ]]; then
    fail "${BLUE}~/$dotfile${RESET} exists but is not a symlink"
  else
    fail "${BLUE}~/$dotfile${RESET} not found"
  fi
done

# git identity rules: no global identity, and the personal one applied by rule
# (probed on this repo, which lives under ~/personal/ with a remote on my account)
if [[ "$(git config --global --get user.useConfigOnly)" == "true" ]]; then
  ok "Git refuses to commit without an identity ${GREY}(user.useConfigOnly)${RESET}"
else
  fail "Git may guess an identity from the hostname — set user.useConfigOnly in ~/.gitconfig"
fi

sysenv_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
expected_name=$(git config --file "$HOME/.config/git/identity.personal.gitconfig" --get user.name 2>/dev/null)
IFS=$'\t' read -r applied_scope applied_name < <(git -C "$sysenv_dir" config --show-scope --get user.name 2>/dev/null)
if [[ -z "$expected_name" ]]; then
  fail "Personal git identity not found in ~/.config/git/identity.personal.gitconfig"
elif [[ "${applied_name:-}" != "$expected_name" ]]; then
  fail "Personal git identity not applied in ${BLUE}${sysenv_dir/#$HOME/\~}${RESET} ${GREY}(got: ${applied_name:-none})${RESET} — check the identity rules in ~/.gitconfig"
elif [[ "$applied_scope" != "global" ]]; then
  warn "Personal git identity applied in ${BLUE}${sysenv_dir/#$HOME/\~}${RESET} by a repo override, not by rule ${GREY}(run: git set-none)${RESET}"
else
  ok "Personal git identity ${BLUE}$expected_name${RESET} applied by rule"
fi

# ------------------------------------------------------------------------------
# MISE TOOLS
# ------------------------------------------------------------------------------
# Report only, never upgrade: updates within the pinned range (e.g. node 24.x
# security patches) are warnings, newer releases outside it are just info as
# they're meant to be bumped deliberately.
# ------------------------------------------------------------------------------

heading "mise tools"

mise_dir="$HOME/personal"

if ! command -v mise &>/dev/null; then
  fail "mise not installed"
elif ! mise_outdated=$(mise -C "$mise_dir" outdated --json 2>/dev/null) ||
  ! mise_bumps=$(mise -C "$mise_dir" outdated --bump --json 2>/dev/null); then
  warn "Could not check mise tools for updates (offline?)"
else
  ok "mise $(mise --version 2>/dev/null | awk '{print $1}') installed"

  outdated=$(jq -r '.[] | "\(.name) \(.current) → \(.latest)"' <<<"$mise_outdated")
  bumps=$(jq -r '.[] | select(.bump != null and .bump != .requested)
    | "\(.name) \(.requested) → \(.bump) released — review it, then: mise -C ~/personal upgrade --bump \(.name)"' <<<"$mise_bumps")

  if [[ -z "$outdated" ]]; then
    ok "All mise tools up to date within their pinned versions"
  else
    while IFS= read -r tool; do
      warn "$tool available — run: mise -C ~/personal upgrade"
    done <<<"$outdated"
  fi

  while IFS= read -r tool; do
    [[ -n "$tool" ]] && info "$tool"
  done <<<"$bumps"
fi

# ------------------------------------------------------------------------------
# USER TOOLS DIRS
# ------------------------------------------------------------------------------
# The dirs where my own CLI tools get linked must exist and be on path/fpath
# (see USER TOOLS in .zshenv).
# ------------------------------------------------------------------------------

heading "User tools dirs"

user_bin_dir="$HOME/.local/bin"
user_comp_dir="${XDG_DATA_HOME:-$HOME/.local/share}/zsh/site-functions"

for dir in "$user_bin_dir" "$user_comp_dir"; do
  if [[ -d "$dir" ]]; then
    ok "$dir exists"
  else
    fail "$dir not found (run bootstrap.sh)"
  fi
done

if [[ ":$PATH:" == *":$user_bin_dir:"* ]]; then
  ok "$user_bin_dir is on PATH"
else
  fail "$user_bin_dir is not on PATH (see USER TOOLS in .zshenv)"
fi

# NOTE: tools are linked from their repos, so moving a repo leaves dangling
#   links behind (and zsh drops a dangling completion silently).
for dir in "$user_bin_dir" "$user_comp_dir"; do
  [[ -d "$dir" ]] || continue
  broken="$(find "$dir" -maxdepth 1 -type l ! -exec test -e {} \; -print)"
  if [[ -z "$broken" ]]; then
    ok "No broken links in $dir"
  else
    while IFS= read -r link; do
      warn "Broken link ${BLUE}$link${RESET} -> $(readlink "$link") (re-link it to its repo, or remove it)"
    done <<<"$broken"
  fi
done

# ------------------------------------------------------------------------------
# VSCODE
# ------------------------------------------------------------------------------
# The live settings.json must be a real file (not a symlink) holding every
# setting from the repo's prefs/apps/vscode/settings.json, as applied by
# load-prefs.sh. Extra live settings are fine.
# ------------------------------------------------------------------------------

heading "VSCode"

vscode_repo_settings="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prefs/apps/vscode/settings.json"
vscode_live_settings="$HOME/Library/Application Support/Code/User/settings.json"

# VS Code settings are JSONC: strip full-line `//` comments and trailing commas for jq
vscode_to_json() {
  grep -v '^[[:space:]]*//' "$1" | perl -0777 -pe 's/,(\s*[}\]])/$1/g'
}

if [[ -L "$vscode_live_settings" ]]; then
  fail "${BLUE}settings.json${RESET} is still a symlink (remove it and run load-prefs.sh)"
elif [[ ! -f "$vscode_live_settings" ]]; then
  fail "${BLUE}settings.json${RESET} not found (run load-prefs.sh)"
elif ! vscode_unapplied="$(jq -rn \
  --slurpfile live <(vscode_to_json "$vscode_live_settings") \
  --slurpfile repo <(vscode_to_json "$vscode_repo_settings") \
  '($live[0] // {}) as $l | $repo[0] as $r | ($l * $r) as $m
    | $r | keys[] | select($m[.] != $l[.])' 2>/dev/null)"; then
  fail "${BLUE}settings.json${RESET} could not be parsed"
elif [[ -z "$vscode_unapplied" ]]; then
  ok "${BLUE}settings.json${RESET} has all repo settings applied"
else
  warn "${BLUE}settings.json${RESET} differs from repo on: ${PURPLE}$(echo "$vscode_unapplied" | paste -sd ',' - | sed 's/,/, /g')${RESET} (run load-prefs.sh)"
fi

# ------------------------------------------------------------------------------
# TOUCH ID FOR SUDO
# ------------------------------------------------------------------------------

heading "Touch ID for sudo"

# NOTE: `grep >/dev/null` rather than `grep -q`: with pipefail, `-q` exits on the
#   first match and `hidutil` dies of SIGPIPE, which fails the whole pipeline.
if ! hidutil list 2>/dev/null | grep -i "Apple Internal Keyboard" >/dev/null; then
  info "Apple keyboard not detected — Touch ID check skipped"
else
  sudo_local="/etc/pam.d/sudo_local"

  if [[ ! -f "$sudo_local" ]]; then
    warn "Touch ID not enabled for sudo: ${BLUE}$sudo_local${RESET} not found (run prefs/system/macos/touchid-sudo.sh)"
  elif grep -qE '^[[:space:]]*auth[[:space:]]+sufficient[[:space:]]+pam_tid\.so' "$sudo_local"; then
    ok "Touch ID enabled for sudo (${BLUE}$sudo_local${RESET})"
  else
    warn "Touch ID not enabled for sudo (run prefs/system/macos/touchid-sudo.sh)"
  fi
fi

# ------------------------------------------------------------------------------
# PREFERENCES CHECKS
# ------------------------------------------------------------------------------
# Verifies that all preferences applied by load-prefs.sh are in effect.
# ------------------------------------------------------------------------------

# Usage: check_default <domain> <key> <expected> <label> where <domain> is either
#   a bundle ID, a full plist path, or NSGlobalDomain.
# Expected values follow what `defaults read` returns:
#   -bool true/false → "1"/"0", -string "S" → "S", -int/-float N → "N"
check_default() {
  local domain="$1" key="$2" expected="$3" label="$4" extra=()
  shift 4
  [[ "${1:-}" == "--" ]] && {
    shift
    extra=("$@")
  }
  local actual
  actual="$(defaults "${extra[@]+"${extra[@]}"}" read "$domain" "$key" 2>/dev/null)"
  # case-insensitive comparison
  if [[ "$(tr '[:lower:]' '[:upper:]' <<<"$actual")" == "$(tr '[:lower:]' '[:upper:]' <<<"$expected")" ]]; then
    ok "$label"
  else
    warn "$label (got: ${actual:-<not set>})"
  fi
}

heading "macOS system preferences"

# Rapport
rapport_name="$(defaults read "com.apple.rapport" "familySyncedName" 2>/dev/null)"
if [[ "$rapport_name" == *"amheklerior"* ]]; then
  ok "Rapport: name contains 'amheklerior' (${rapport_name})"
else
  warn "Rapport: wtf dude! name '${rapport_name}' does not contain 'amheklerior'"
fi

# Software updates
check_default /Library/Preferences/com.apple.SoftwareUpdate AutomaticCheckEnabled "1" "Updates: automatic check enabled"
check_default /Library/Preferences/com.apple.SoftwareUpdate AutomaticDownload "1" "Updates: automatic download enabled"
check_default /Library/Preferences/com.apple.SoftwareUpdate ConfigDataInstall "1" "Updates: config data install enabled"
check_default /Library/Preferences/com.apple.SoftwareUpdate CriticalUpdateInstall "1" "Updates: critical update install enabled"
check_default /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates "1" "Updates: macOS updates installed automatically"
check_default /Library/Preferences/com.apple.commerce AutoUpdate "0" "Updates: App Store apps not updated automatically"

# Locale
check_default NSGlobalDomain AppleLocale "en_IT" "Locale: en_IT"
check_default NSGlobalDomain AKLastLocale "en_IT" "Locale: AK last locale = en_IT"
check_default com.apple.dock region "IT" "Locale: dock region = IT"
check_default com.apple.iCal NotificationsLastLocale "en_IT" "Locale: iCal notifications locale = en_IT"
check_default com.apple.iCal BirthdayEventsGenerationLastLocale "en_IT" "Locale: iCal birthday events locale = en_IT"

# Timezone
check_default /Library/Preferences/com.apple.timezone.auto Active "1" "Timezone: auto-detect enabled"

# Display
check_default NSGlobalDomain AppleFontSmoothing "1" "Display: font smoothing enabled"
check_default /Library/Preferences/com.apple.windowserver DisplayResolutionEnabled "1" "Display: HiDPI resolution enabled"

# Sound
check_default NSGlobalDomain com.apple.sound.uiaudio.enabled "1" "Sound: UI audio enabled"
check_default NSGlobalDomain com.apple.sound.beep.feedback "0" "Sound: beep feedback disabled"
check_default NSGlobalDomain com.apple.sound.beep.volume "0.7" "Sound: beep volume = 0.7"
check_default com.apple.BluetoothAudioAgent "Apple Bitpool Min (editable)" "40" "Bluetooth: audio bitpool min = 40"

# Keyboard
check_default NSGlobalDomain AppleKeyboardUIMode "2" "Keyboard: full keyboard access enabled"
check_default NSGlobalDomain com.apple.keyboard.fnState "0" "Keyboard: fn key = media keys"
check_default com.apple.HIToolbox AppleFnUsageType "0" "Keyboard: fn usage type = 0"

# Text corrections
check_default NSGlobalDomain NSAutomaticSpellingCorrectionEnabled "0" "Text: auto spell-correct disabled"
check_default NSGlobalDomain NSAutomaticCapitalizationEnabled "0" "Text: auto-capitalize disabled"
check_default NSGlobalDomain NSAutomaticDashSubstitutionEnabled "0" "Text: auto dash substitution disabled"
check_default NSGlobalDomain NSAutomaticPeriodSubstitutionEnabled "0" "Text: auto period substitution disabled"
check_default NSGlobalDomain NSAutomaticQuoteSubstitutionEnabled "0" "Text: auto quote substitution disabled"

# Trackpad — internal
check_default NSGlobalDomain com.apple.trackpad.scaling "2.5" "Trackpad: tracking speed = 2.5"
check_default com.apple.AppleMultitouchTrackpad Clicking "0" "Trackpad: tap-to-click disabled (internal)"
check_default com.apple.AppleMultitouchTrackpad FirstClickThreshold "1" "Trackpad: click threshold = 1 (internal)"
check_default com.apple.AppleMultitouchTrackpad SecondClickThreshold "1" "Trackpad: second-click threshold = 1 (internal)"
check_default com.apple.AppleMultitouchTrackpad ActuationStrength "0" "Trackpad: actuation strength = 0 (internal)"
check_default com.apple.AppleMultitouchTrackpad ActuateDetents "0" "Trackpad: actuate detents disabled (internal)"
check_default com.apple.AppleMultitouchTrackpad ForceSuppressed "1" "Trackpad: force touch suppressed (internal)"
check_default com.apple.AppleMultitouchTrackpad USBMouseStopsTrackpad "1" "Trackpad: USB mouse stops trackpad (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadRightClick "1" "Trackpad: right click enabled (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadPinch "1" "Trackpad: pinch enabled (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadTwoFingerDoubleTapGesture "1" "Trackpad: two-finger double tap enabled (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadRotate "1" "Trackpad: rotate gesture enabled (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadThreeFingerHorizSwipeGesture "0" "Trackpad: three-finger horiz swipe disabled (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadTwoFingerFromRightEdgeSwipeGesture "3" "Trackpad: right-edge swipe = 3 (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadThreeFingerVertSwipeGesture "0" "Trackpad: three-finger vert swipe disabled (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadFourFingerVertSwipeGesture "0" "Trackpad: four-finger vert swipe disabled (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadFourFingerPinchGesture "0" "Trackpad: four-finger pinch disabled (internal)"
check_default com.apple.AppleMultitouchTrackpad TrackpadFiveFingerPinchGesture "0" "Trackpad: five-finger pinch disabled (internal)"

# Trackpad — bluetooth
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad Clicking "0" "Trackpad: tap-to-click disabled (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad USBMouseStopsTrackpad "1" "Trackpad: USB mouse stops trackpad (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadRightClick "1" "Trackpad: right click enabled (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadPinch "1" "Trackpad: pinch enabled (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadTwoFingerDoubleTapGesture "1" "Trackpad: two-finger double tap enabled (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadRotate "1" "Trackpad: rotate gesture enabled (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerHorizSwipeGesture "0" "Trackpad: three-finger horiz swipe disabled (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadTwoFingerFromRightEdgeSwipeGesture "3" "Trackpad: right-edge swipe = 3 (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadThreeFingerVertSwipeGesture "0" "Trackpad: three-finger vert swipe disabled (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFourFingerVertSwipeGesture "0" "Trackpad: four-finger vert swipe disabled (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFourFingerPinchGesture "0" "Trackpad: four-finger pinch disabled (bluetooth)"
check_default com.apple.driver.AppleBluetoothMultitouch.trackpad TrackpadFiveFingerPinchGesture "0" "Trackpad: five-finger pinch disabled (bluetooth)"

# Trackpad — scroll & gestures
check_default NSGlobalDomain AppleScrollerPagingBehavior "1" "Trackpad: paging by scrollbar click enabled"
check_default NSGlobalDomain com.apple.swipescrolldirection "1" "Trackpad: natural scroll direction enabled"
check_default NSGlobalDomain ContextMenuGesture "1" "Trackpad: context menu gesture enabled"
check_default NSGlobalDomain AppleEnableSwipeNavigateWithScrolls "1" "Trackpad: swipe navigation enabled"

# Login window
check_default /Library/Preferences/com.apple.loginwindow HideUserAvatarAndName "1" "Login: user avatar and name hidden"
check_default /Library/Preferences/com.apple.loginwindow LoginwindowText "" "Login: login window text empty"
check_default /Library/Preferences/com.apple.loginwindow RetriesUntilHint "0" "Login: password hint disabled"
check_default /Library/Preferences/com.apple.loginwindow PowerOffDisabled "0" "Login: power-off button enabled"

# Screenshots
check_default com.apple.screencapture type "png" "Screenshots: format = png"
check_default com.apple.screencapture location "$HOME/Desktop" "Screenshots: save to Desktop"
check_default com.apple.screencapture include-date "1" "Screenshots: date included in filename"
check_default com.apple.screencapture disable-shadow "1" "Screenshots: shadow disabled"

# No widgets
check_default com.apple.WindowManager StandardHideWidgets "1" "Widget: disabled in desktop"
check_default com.apple.WindowManager StageManagerHideWidgets "1" "Widget: disabled in stage manager"

# Siri
check_default com.apple.assistant.support "Assistant Enabled" "0" "Siri: disabled"
check_default com.apple.Siri StatusMenuVisible "0" "Siri: status menu hidden"
check_default com.apple.Siri VoiceTriggerUserEnabled "0" "Siri: voice trigger disabled"
check_default com.apple.Siri SiriPrefStashedStatusMenuVisible "0" "Siri: stashed menu not visible"

# Hot corners (all off)
check_default com.apple.dock wvous-tl-corner "0" "Hot corner: wvous-tl-corner = 0"
check_default com.apple.dock wvous-tl-modifier "0" "Hot corner: wvous-tl-modifier = 0"
check_default com.apple.dock wvous-tr-corner "0" "Hot corner: wvous-tr-corner = 0"
check_default com.apple.dock wvous-tr-modifier "0" "Hot corner: wvous-tr-modifier = 0"
check_default com.apple.dock wvous-bl-corner "0" "Hot corner: wvous-bl-corner = 0"
check_default com.apple.dock wvous-bl-modifier "0" "Hot corner: wvous-bl-modifier = 0"
check_default com.apple.dock wvous-br-corner "0" "Hot corner: wvous-br-corner = 0"
check_default com.apple.dock wvous-br-modifier "0" "Hot corner: wvous-br-modifier = 0"

# Dock gestures
check_default com.apple.dock showMissionControlGestureEnabled "0" "Dock: mission control gesture disabled"
check_default com.apple.dock showAppExposeGestureEnabled "0" "Dock: app expose gesture disabled"
check_default com.apple.dock showLaunchpadGestureEnabled "0" "Dock: launchpad gesture disabled"
check_default com.apple.dock showDesktopGestureEnabled "0" "Dock: show desktop gesture disabled"

# Dock appearance & behaviour
check_default com.apple.dock orientation "bottom" "Dock: position = bottom"
check_default com.apple.dock autohide "1" "Dock: auto-hide enabled"
check_default com.apple.dock autohide-delay "1000" "Dock: auto-hide delay = 1000"
check_default com.apple.dock tilesize "36" "Dock: tile size = 36"
check_default com.apple.dock magnification "1" "Dock: magnification enabled"
check_default com.apple.dock largesize "48" "Dock: magnified size = 48"
check_default com.apple.dock launchanim "1" "Dock: launch animation enabled"
check_default com.apple.dock show-process-indicators "1" "Dock: process indicators shown"
check_default com.apple.dock minimize-to-application "1" "Dock: minimize to application icon"
check_default com.apple.dock mineffect "scale" "Dock: minimize effect = scale"
check_default com.apple.dock show-recents "0" "Dock: recent apps hidden"

# Mission Control / Spaces
check_default NSGlobalDomain AppleWindowTabbingMode "fullscreen" "Windows: tab mode = fullscreen"
check_default com.apple.WindowManager EnableStandardClickToShowDesktop "1" "Windows: click desktop to show enabled"
check_default NSGlobalDomain AppleSpacesSwitchOnActivate "1" "Spaces: switch on activate"
check_default com.apple.dock expose-group-apps "1" "Spaces: Exposé grouped by app"
check_default com.apple.dock mru-spaces "0" "Spaces: auto-rearrange disabled"
check_default com.apple.spaces spans-displays "0" "Spaces: spans displays disabled"

# Finder
check_default com.apple.finder CreateDesktop "0" "Finder: no items on desktop"
check_default com.apple.finder _FXSortFoldersFirstOnDesktop "1" "Finder: folders first on desktop"
check_default com.apple.finder ShowHardDrivesOnDesktop "0" "Finder: hard drives hidden on desktop"
check_default com.apple.finder ShowExternalHardDrivesOnDesktop "0" "Finder: external drives hidden on desktop"
check_default com.apple.finder ShowRemovableMediaOnDesktop "0" "Finder: removable media hidden on desktop"
check_default com.apple.finder ShowMountedServersOnDesktop "0" "Finder: mounted servers hidden on desktop"
check_default com.apple.finder NewWindowTarget "PfLo" "Finder: new window target = home"
check_default com.apple.finder NewWindowTargetPath "file://$HOME/" "Finder: new window path = home"
check_default com.apple.finder QuitMenuItem "0" "Finder: quit menu item hidden"
check_default com.apple.finder ShowPathbar "1" "Finder: path bar shown"
check_default com.apple.finder ShowStatusBar "1" "Finder: status bar shown"
check_default com.apple.finder FinderSpawnTab "0" "Finder: folders open in new window"
check_default com.apple.finder FXPreferredViewStyle "Nlsv" "Finder: default view = list"
check_default NSGlobalDomain AppleShowAllExtensions "1" "Finder: all file extensions shown"
check_default com.apple.finder FXEnableExtensionChangeWarning "0" "Finder: extension change warning disabled"
check_default com.apple.finder FXDefaultSearchScope "SCcf" "Finder: search current folder by default"
check_default NSGlobalDomain com.apple.springing.enabled "1" "Finder: spring loading enabled"
check_default NSGlobalDomain com.apple.springing.delay "0" "Finder: spring loading delay = 0"
check_default com.apple.desktopservices DSDontWriteNetworkStores "1" "Finder: no .DS_Store on network drives"
check_default com.apple.desktopservices DSDontWriteUSBStores "1" "Finder: no .DS_Store on USB drives"
check_default com.apple.frameworks.diskimages auto-open-ro-root "1" "Finder: auto-open read-only disk images"
check_default com.apple.frameworks.diskimages auto-open-rw-root "1" "Finder: auto-open read-write disk images"
check_default com.apple.finder OpenWindowForNewRemovableDisk "1" "Finder: auto-open new removable disk"
check_default com.apple.finder DisableAllAnimations "1" "Finder: animations disabled"

# Screensaver
check_default com.apple.screensaver idleTime "300" "Screensaver: idle time = 300s"
check_default com.apple.screensaver askForPassword "1" "Screensaver: password required"
check_default com.apple.screensaver askForPasswordDelay "0" "Screensaver: password delay = 0"

# Appearance
check_default NSGlobalDomain AppleInterfaceStyle "Dark" "Appearance: dark mode"
check_default NSGlobalDomain NSTableViewDefaultSizeMode "1" "Appearance: sidebar icon size = small"
check_default NSGlobalDomain AppleShowScrollBars "WhenScrolling" "Appearance: scroll bars when scrolling"
check_default NSGlobalDomain AppleReduceDesktopTinting "0" "Appearance: desktop tinting not reduced"
check_default com.apple.WindowManager StandardHideDesktopIcons "0" "Appearance: desktop icons shown"
check_default com.apple.widgets widgetAppearance "2" "Appearance: widgets monochrome"
check_default NSGlobalDomain NSUseAnimatedFocusRing "0" "Appearance: animated focus ring disabled"
check_default NSGlobalDomain AppleMenuBarVisibleInFullscreen "0" "Appearance: menu bar hidden in fullscreen"
check_default NSGlobalDomain _HIHideMenuBar "0" "Appearance: menu bar visible"

# Misc
check_default NSGlobalDomain NSDisableAutomaticTermination "1" "System: automatic app termination disabled"
check_default com.apple.ncprefs content_visibility "2" "Notifications: content visibility = 2"
check_default com.apple.systempreferences NSQuitAlwaysKeepsWindows "0" "System Prefs: quit doesn't keep windows"
check_default com.apple.donotdisturb disableCloudSync "0" "Do Not Disturb: cloud sync enabled"
check_default com.apple.chronod remoteWidgetsEnabled "1" "Widgets: remote widgets enabled"
check_default com.apple.ImageCapture disableHotPlug "1" "Image Capture: auto-open on connect disabled" -- -currentHost
check_default NSGlobalDomain AppleLiveTextEnabled "1" "Live Text: enabled"
check_default NSGlobalDomain AppleActionOnDoubleClick "None" "Windows: double-click title bar = none"
check_default com.apple.TimeMachine DoNotOfferNewDisksForBackup "1" "Time Machine: no disk backup prompts"
check_default NSGlobalDomain NSDocumentSaveNewDocumentsToCloud "0" "iCloud: don't auto-save to cloud"

# ------------------------------------------------------------------------------

heading "Contacts"

check_default NSGlobalDomain NSPersonNameDefaultShortNameEnabled "1" "Short names enabled"
check_default NSGlobalDomain NSPersonNameDefaultShortNameFormat "1" "Short name format: first name & last initial"

# ------------------------------------------------------------------------------

heading "Alt-Tab"

check_default com.lwouis.alt-tab-macos startAtLogin "true" "Start at login"
check_default com.lwouis.alt-tab-macos screenRecordingPermissionSkipped "true" "Screen recording permission skipped"
check_default com.lwouis.alt-tab-macos menubarIconShown "false" "Menu bar icon hidden"
check_default com.lwouis.alt-tab-macos "NSStatusItem Visible Item-0" "0" "Status item not visible"
check_default com.lwouis.alt-tab-macos updatePolicy "0" "Update policy = 0"
check_default com.lwouis.alt-tab-macos crashPolicy "0" "Crash policy = 0"
check_default com.lwouis.alt-tab-macos SUAutomaticallyUpdate "0" "Auto update disabled"
check_default com.lwouis.alt-tab-macos SUEnableAutomaticChecks "0" "Automatic update checks disabled"
check_default com.lwouis.alt-tab-macos windowDisplayDelay "100" "Window display delay = 100ms"
check_default com.lwouis.alt-tab-macos appearanceSize "0" "Appearance size = 0"
check_default com.lwouis.alt-tab-macos appearanceStyle "2" "Appearance style = 2"
check_default com.lwouis.alt-tab-macos windowOrder "2" "Window order = 2"
check_default com.lwouis.alt-tab-macos windowOrder2 "2" "Window order 2 = 2"
check_default com.lwouis.alt-tab-macos appearanceVisibility "0" "Appearance visibility = 0"
check_default com.lwouis.alt-tab-macos fadeOutAnimation "true" "Fade out animation enabled"
check_default com.lwouis.alt-tab-macos hideStatusIcons "true" "Status icons hidden"
check_default com.lwouis.alt-tab-macos hideSpaceNumberLabels "true" "Space number labels hidden"
check_default com.lwouis.alt-tab-macos hideWindowlessApps "true" "Windowless apps hidden"
check_default com.lwouis.alt-tab-macos showTabsAsWindows "false" "Tabs as windows disabled"
check_default com.lwouis.alt-tab-macos previewFocusedWindow "false" "Preview focused window disabled"
check_default com.lwouis.alt-tab-macos hideAppBadges "false" "App badges shown"
check_default com.lwouis.alt-tab-macos showAppsOrWindows "1" "Show apps or windows = 1"
check_default com.lwouis.alt-tab-macos showTitles "2" "Show titles = 2"
check_default com.lwouis.alt-tab-macos titleTruncation "1" "Title truncation = 1"
check_default com.lwouis.alt-tab-macos holdShortcut "\\U2318" "Hold shortcut = ⌘"
check_default com.lwouis.alt-tab-macos arrowKeysEnabled "false" "Arrow keys disabled"
check_default com.lwouis.alt-tab-macos vimKeysEnabled "true" "Vim keys enabled"
check_default com.lwouis.alt-tab-macos shortcutStyle "0" "Shortcut style = 0"
check_default com.lwouis.alt-tab-macos quitAppShortcut "Q" "Quit app shortcut = Q"
check_default com.lwouis.alt-tab-macos closeWindowShortcut "W" "Close window shortcut = W"
check_default com.lwouis.alt-tab-macos toggleFullscreenWindowShortcut "F" "Fullscreen shortcut = F"
check_default com.lwouis.alt-tab-macos minDeminWindowShortcut "M" "Minimize shortcut = M"
check_default com.lwouis.alt-tab-macos hideShowAppShortcut "" "Hide/show app shortcut = empty"

# ------------------------------------------------------------------------------

heading "KeyClu"

check_default com.0804Team.KeyClu SUSendProfileInfo "0" "Profile info not sent"
check_default com.0804Team.KeyClu SUAutomaticallyUpdate "0" "Auto update disabled"
check_default com.0804Team.KeyClu SUEnableAutomaticChecks "0" "Automatic update checks disabled"
check_default com.0804Team.KeyClu launchAtLogin "1" "Launch at login"
check_default com.0804Team.KeyClu hideMenuIcon "1" "Menu icon hidden"
check_default com.0804Team.KeyClu silentLaunchQuit "1" "Silent launch/quit"
check_default com.0804Team.KeyClu activationKeyId "4" "Activation key = Globe/Fn"
check_default com.0804Team.KeyClu activationKeyType "1" "Activation key type = 1"
check_default com.0804Team.KeyClu activationPersistentKeyType "0" "Persistent key type = 0"
check_default com.0804Team.KeyClu keyHoldingDelay "0.5" "Key holding delay = 0.5s"
check_default com.0804Team.KeyClu dismissKeyType "1" "Dismiss key type = 1"
check_default com.0804Team.KeyClu appearance "system" "Appearance = system"
check_default com.0804Team.KeyClu amountOfColumns "4" "Columns = 4"
check_default com.0804Team.KeyClu fontSize "12" "Font size = 12"
check_default com.0804Team.KeyClu showHotkeyOnTheRight "1" "Hotkey shown on right"
check_default com.0804Team.KeyClu showHighlight "1" "Highlight shown"
check_default com.0804Team.KeyClu highlightAccentColor "2" "Highlight accent color = 2"
check_default com.0804Team.KeyClu showInactiveMenu "1" "Inactive menu shown"
check_default com.0804Team.KeyClu showAppIcon "0" "App icon hidden"
check_default com.0804Team.KeyClu showBookmarks "0" "Bookmarks hidden"
check_default com.0804Team.KeyClu showUserHiddenElements "0" "User-hidden elements not shown"
check_default com.0804Team.KeyClu enableMacosShortcuts "1" "macOS shortcuts enabled"
check_default com.0804Team.KeyClu enableCustomShortcuts "1" "Custom shortcuts enabled"
check_default com.0804Team.KeyClu enableMyShortcuts "1" "My shortcuts enabled"

# ------------------------------------------------------------------------------

heading "HiddenBar"

check_default com.dwarvesv.minimalbar isAutoStart "1" "Auto-start enabled"
check_default com.dwarvesv.minimalbar isShowPreferences "0" "Preferences not shown on start"
check_default com.dwarvesv.minimalbar isAutoHide "1" "Auto-hide enabled"
check_default com.dwarvesv.minimalbar numberOfSecondForAutoHide "10" "Auto-hide delay = 10s"

# ------------------------------------------------------------------------------
# SUMMARY
# ------------------------------------------------------------------------------

echo -e "\n${BOLD}$(printf '─%.0s' {1..50})${RESET}"
if [[ $errors -eq 0 && $warnings -eq 0 ]]; then
  echo -e "  ${GREEN}${BOLD}All checks passed!${RESET}"
elif [[ $errors -eq 0 ]]; then
  echo -e "  ${YELLOW}${BOLD}$warnings warning(s) — no errors${RESET}"
else
  echo -e "  ${RED}${BOLD}$errors error(s)${RESET}, ${YELLOW}$warnings warning(s)${RESET} found"
fi
echo -e "${BOLD}$(printf '─%.0s' {1..50})${RESET}\n"

[[ $errors -eq 0 ]] && exit 0 || exit 1
