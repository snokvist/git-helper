#!/usr/bin/env bash
# git-daily.sh — switch / pull / test toolbox (agent-friendly)
set -euo pipefail
IFS=$'\n\t'

die() { echo "error: $*" >&2; exit 1; }
has() { command -v "$1" >/dev/null 2>&1; }
run() { echo "+ $*"; "$@"; }

require_repo() {
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not in a git repo"
}

confirm() {
  local q="${1:-Are you sure?}"
  local ans
  read -r -p "$q [y/N] " ans || true
  [[ "${ans,,}" == "y" || "${ans,,}" == "yes" ]]
}

confirm_twice() {
  confirm "${1:-This is destructive. Continue?}" && confirm "${2:-Really continue?}"
}

branch() { git rev-parse --abbrev-ref HEAD; }

upstream() {
  git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true
}

default_remote() { echo "origin"; }

default_branch_guess() {
  # Prefer remote HEAD; fall back to main; then master
  local r; r="$(default_remote)"
  local d
  d="$(git symbolic-ref -q --short "refs/remotes/${r}/HEAD" 2>/dev/null | sed "s#^${r}/##")" || true
  if [[ -n "${d:-}" ]]; then echo "$d"; return; fi
  git show-ref --verify --quiet refs/heads/main && { echo "main"; return; }
  git show-ref --verify --quiet refs/heads/master && { echo "master"; return; }
  echo "main"
}

cmd_help() {
  cat <<'EOF'
git-daily.sh — your “switch / pull / test” toolbox

Basics:
  status                   show branch + upstream + short status
  branches                 list local branches w/ upstream + ahead/behind
  branches-all             list local + remote branches (unique)
  branches-remote          list remote branches (origin/*)
  branches-available       fetch + list all (local+remote) branches

  switch [branch]          switch (interactive if omitted)
  swup [branch]            switch + update (ff-only)
  update                   safe update current branch (ff-only)
  update-main              switch to default branch + update (ff-only), then switch back

Agent-friendly:
  agent-diff [N]           show what changed since last update (default N=20 commits)
  agent-log [N]            compact log between HEAD and upstream (default N=30)
  agent-reset              HARD reset to upstream + clean -fd (CONFIRM TWICE)
  agent-reset-all          HARD reset to upstream + clean -fdx (CONFIRM TWICE)  (VERY DESTRUCTIVE)

Safety / hygiene:
  discard                  git reset --hard        (discard tracked changes) (CONFIRM)
  clean                    git clean -fd          (remove untracked) (CONFIRM)
  resync                   fetch + reset --hard @{u} + clean -fdx (CONFIRM TWICE)

Branch helpers:
  track [remote]           set upstream to origin/<branch> (or specified remote)
  new <name> [from]         create & switch branch

Worktrees (optional but great for testing):
  wt-add <branch> [dir]    add a worktree for branch (default dir: ../<repo>-<branch>)
  wt-list                  list worktrees
  wt-remove <dir>          remove a worktree (CONFIRM)

Git defaults (optional):
  defaults                 set: pull.ff=only, fetch.prune=true, init.defaultBranch=main

GitHub helpers (optional):
  setup-ssh                generate ed25519 key if missing + show next steps
  setup-gh                 gh auth login + upload SSH key (if gh installed)

EOF
}

cmd_status() {
  require_repo
  echo "branch:   $(branch)"
  echo "upstream: $(upstream || true)"
  run git status -sb
}

cmd_fetch() {
  require_repo
  run git fetch --all --prune
}

pick_branch() {
  local branches
  branches="$(git for-each-ref --format='%(refname:short)' refs/heads | sort)"
  [[ -n "$branches" ]] || die "no local branches"
  if has fzf; then
    echo "$branches" | fzf --prompt="switch> " --height=40% --reverse
  else
    echo "Tip: install fzf for a nicer picker."
    local arr=() b
    while IFS= read -r b; do arr+=("$b"); done <<<"$branches"
    select b in "${arr[@]}"; do
      [[ -n "${b:-}" ]] && { echo "$b"; return; }
      echo "Invalid selection."
    done
  fi
}

cmd_branches() {
  require_repo
  run git branch -vv --sort=refname
}

cmd_branches_remote() {
  require_repo
  local r; r="$(default_remote)"
  run git branch -r --sort=refname | sed 's/^[ *]*//'
}

cmd_branches_all() {
  require_repo
  # Unique combined listing: local names, plus remote names without "origin/"
  local r; r="$(default_remote)"
  {
    git for-each-ref --format='L %(refname:short)' refs/heads
    git for-each-ref --format="R %(refname:short)" "refs/remotes/${r}" \
      | sed "s#^R ${r}/#R #"
  } | sort -u
}

cmd_branches_available() {
  cmd_fetch
  cmd_branches_all
}

cmd_switch() {
  require_repo
  local b="${1:-}"
  [[ -n "$b" ]] || b="$(pick_branch)"
  run git switch "$b"
  cmd_status
}

cmd_update() {
  require_repo
  cmd_fetch
  run git pull --ff-only || {
    echo
    echo "Not a fast-forward. Common reasons:"
    echo "  - you have local commits not on remote"
    echo "  - remote history was rewritten"
    echo
    echo "Options:"
    echo "  - resolve manually (rebase/merge)"
    echo "  - or use: ./git-daily.sh agent-reset  (DESTRUCTIVE)"
    exit 2
  }
  cmd_status
}

cmd_swup() {
  require_repo
  local b="${1:-}"
  [[ -n "$b" ]] || b="$(pick_branch)"
  run git switch "$b"
  cmd_update
}

cmd_update_main() {
  require_repo
  local cur; cur="$(branch)"
  local def; def="$(default_branch_guess)"
  if [[ "$cur" != "$def" ]]; then
    run git switch "$def"
  fi
  cmd_update
  if [[ "$cur" != "$def" ]]; then
    run git switch "$cur"
    echo "Back to: $cur"
  fi
}

cmd_discard() {
  require_repo
  run git status -sb
  confirm "Discard ALL tracked changes with 'git reset --hard'?" || { echo "Cancelled."; return 0; }
  run git reset --hard
  cmd_status
}

cmd_clean() {
  require_repo
  echo "Preview:"
  run git clean -ndf
  confirm "Remove these untracked files/dirs with 'git clean -fd'?" || { echo "Cancelled."; return 0; }
  run git clean -fd
  cmd_status
}

cmd_resync() {
  require_repo
  local u; u="$(upstream)"
  [[ -n "$u" ]] || die "no upstream set; run: ./git-daily.sh track"
  echo "This will HARD reset to '$u' and remove untracked+ignored files (clean -fdx)."
  confirm_twice "Proceed (DESTRUCTIVE)?" "Really proceed? Last chance." || { echo "Cancelled."; return 0; }
  cmd_fetch
  run git reset --hard "$u"
  run git clean -fdx
  cmd_status
}

cmd_track() {
  require_repo
  local remote="${1:-$(default_remote)}"
  local b; b="$(branch)"
  if git show-ref --verify --quiet "refs/remotes/$remote/$b"; then
    run git branch --set-upstream-to="$remote/$b" "$b"
  else
    die "remote branch not found: $remote/$b (push first or pick a different branch)"
  fi
  cmd_status
}

cmd_new() {
  require_repo
  local name="${1:-}"; local from="${2:-}"
  [[ -n "$name" ]] || die "usage: new <name> [from]"
  if [[ -n "$from" ]]; then
    run git switch -c "$name" "$from"
  else
    run git switch -c "$name"
  fi
  cmd_status
}

# ----- agent-friendly additions -----

cmd_agent_log() {
  require_repo
  local u; u="$(upstream)"
  [[ -n "$u" ]] || die "no upstream set for this branch (run: ./git-daily.sh track)"
  local n="${1:-30}"
  [[ "$n" =~ ^[0-9]+$ ]] || die "N must be a number"
  echo "Upstream: $u"
  echo
  # Shows only commits that are different between your branch and upstream
  run git log --oneline --decorate --graph --max-count="$n" "$u..HEAD"
}

cmd_agent_diff() {
  require_repo
  local u; u="$(upstream)"
  [[ -n "$u" ]] || die "no upstream set for this branch (run: ./git-daily.sh track)"
  local n="${1:-20}"
  [[ "$n" =~ ^[0-9]+$ ]] || die "N must be a number"
  cmd_fetch
  echo "Diff vs upstream ($u):"
  echo
  run git --no-pager diff --stat "$u..HEAD" || true
  echo
  echo "Recent commit summary (max $n):"
  run git log --oneline --max-count="$n" "$u..HEAD" || true
}

cmd_agent_reset_common() {
  require_repo
  local mode="${1:-fd}" # fd or fdx
  local u; u="$(upstream)"
  [[ -n "$u" ]] || die "no upstream set for this branch (run: ./git-daily.sh track)"
  echo "This will:"
  echo "  - git fetch --all --prune"
  echo "  - git reset --hard $u"
  echo "  - git clean -$mode"
  echo
  confirm_twice "Proceed HARD reset of '$(branch)' to '$u'?" "Last chance: wipe local changes/untracked files?" || {
    echo "Cancelled."
    return 0
  }
  cmd_fetch
  run git reset --hard "$u"
  run git clean "-$mode"
  cmd_status
}

cmd_agent_reset() {
  # keeps ignored files (build caches) by default
  cmd_agent_reset_common "fd"
}

cmd_agent_reset_all() {
  # removes ignored files too
  cmd_agent_reset_common "fdx"
}

# ----- worktree helpers -----
repo_basename() {
  basename "$(git rev-parse --show-toplevel)"
}

safe_dir_name() {
  # replace slashes with dashes for branch names like feature/foo
  echo "$1" | tr '/' '-'
}

cmd_wt_add() {
  require_repo
  local b="${1:-}"
  [[ -n "$b" ]] || die "usage: wt-add <branch> [dir]"
  local dir="${2:-}"
  if [[ -z "$dir" ]]; then
    dir="../$(repo_basename)-$(safe_dir_name "$b")"
  fi
  cmd_fetch
  # If branch doesn't exist locally but exists remotely, create local tracking branch.
  local r; r="$(default_remote)"
  if ! git show-ref --verify --quiet "refs/heads/$b"; then
    if git show-ref --verify --quiet "refs/remotes/$r/$b"; then
      echo "Creating local branch '$b' tracking '$r/$b'"
      run git branch --track "$b" "$r/$b"
    fi
  fi
  run git worktree add "$dir" "$b"
  echo "Worktree created: $dir"
  (cd "$dir" && git status -sb) || true
}

cmd_wt_list() {
  require_repo
  run git worktree list
}

cmd_wt_remove() {
  require_repo
  local dir="${1:-}"
  [[ -n "$dir" ]] || die "usage: wt-remove <dir>"
  run git worktree list
  echo
  confirm "Remove worktree at '$dir'?" || { echo "Cancelled."; return 0; }
  run git worktree remove "$dir"
}

# ----- defaults + GitHub setup (optional) -----
cmd_defaults() {
  run git config --global init.defaultBranch main
  run git config --global pull.ff only
  run git config --global fetch.prune true
  echo "Set global defaults: init.defaultBranch=main, pull.ff=only, fetch.prune=true"
}

cmd_setup_ssh() {
  local key="${HOME}/.ssh/id_ed25519"
  if [[ -f "$key" ]]; then
    echo "SSH key exists: $key"
  else
    local email=""
    email="$(git config --global user.email || true)"
    echo "Generating SSH key (ed25519)."
    echo "Key comment email: ${email:-<none set in git config>}"
    if [[ -z "$email" ]]; then
      read -r -p "Enter email for key comment (or leave blank): " email || true
    fi
    run mkdir -p "${HOME}/.ssh"
    run ssh-keygen -t ed25519 -C "${email:-}" -f "$key"
  fi

  if [[ -z "${SSH_AUTH_SOCK:-}" ]]; then
    echo "Starting ssh-agent..."
    eval "$(ssh-agent -s)" >/dev/null
  fi
  run ssh-add "$key" || true

  echo
  echo "Public key (add this to GitHub -> Settings -> SSH and GPG keys):"
  echo "------------------------------------------------------------"
  cat "${key}.pub"
  echo "------------------------------------------------------------"
  echo
  echo "Test after adding:"
  echo "  ssh -T git@github.com"
}

cmd_setup_gh() {
  require_repo
  has gh || die "gh not installed. On Ubuntu: sudo apt install gh"
  echo "Logging into GitHub via gh (browser flow)."
  run gh auth login
  local key="${HOME}/.ssh/id_ed25519.pub"
  [[ -f "$key" ]] || die "no ${key} found (run: ./git-daily.sh setup-ssh)"
  local title
  title="$(hostname)-$(date +%F)"
  echo "Uploading SSH key via gh..."
  run gh ssh-key add "$key" --title "$title" --type authentication
  run gh auth status || true
}

main() {
  local cmd="${1:-help}"
  shift || true
  case "$cmd" in
    help|-h|--help) cmd_help ;;

    status) cmd_status ;;
    fetch) cmd_fetch ;;
    branches) cmd_branches ;;
    branches-remote) cmd_branches_remote ;;
    branches-all) cmd_branches_all ;;
    branches-available) cmd_branches_available ;;

    switch) cmd_switch "${1:-}" ;;
    update) cmd_update ;;
    swup) cmd_swup "${1:-}" ;;
    update-main) cmd_update_main ;;

    agent-diff) cmd_agent_diff "${1:-20}" ;;
    agent-log) cmd_agent_log "${1:-30}" ;;
    agent-reset) cmd_agent_reset ;;
    agent-reset-all) cmd_agent_reset_all ;;

    discard) cmd_discard ;;
    clean) cmd_clean ;;
    resync) cmd_resync ;;

    track) cmd_track "${1:-$(default_remote)}" ;;
    new) cmd_new "${1:-}" "${2:-}" ;;

    wt-add) cmd_wt_add "${1:-}" "${2:-}" ;;
    wt-list) cmd_wt_list ;;
    wt-remove) cmd_wt_remove "${1:-}" ;;

    defaults) cmd_defaults ;;
    setup-ssh) cmd_setup_ssh ;;
    setup-gh) cmd_setup_gh ;;

    *) die "unknown command: $cmd (run: $0 help)" ;;
  esac
}

main "$@"
