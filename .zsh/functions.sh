#!/usr/bin/env zsh

cds() {
  cd ~/src/$1
}

cd() {
  builtin cd "$@" || return
  # loadenv's exit status reflects its last env check, not whether cd worked,
  # so don't let it leak out (it made `cd dir && ...` silently fail).
  loadenv
  return 0
}

cdabs() {
  SYMPATH=$(pwd)
  REALPATH=$(pwd -P)
  if [[ "$SYMPATH" == "$REALPATH" ]]; then
    echo "You are already in REALPATH"
  else
    echo "resolving to $REALPATH"
    cd $REALPATH
  fi
}



# macos and other tools can interfere with PATH, so we force ordering
function normalize_path() {
  LOCAL_BIN="./node_modules/.bin"
  if [[ "$OSTYPE" == darwin* ]]; then
    SHIMS_BIN="$HOME/.nodenv/shims:$HOME/.rbenv/shims"
    HOMEBREW_BIN="/opt/homebrew/bin:/usr/local/sbin:/usr/local/bin"
    PNPM_HOME="$HOME/Library/pnpm"
    export PATH=$LOCAL_BIN:$PNPM_HOME:$SHIMS_BIN:$HOMEBREW_BIN:$PATH
  else
    # Linux: mise manages runtimes; ~/.local/bin holds user-installed CLIs.
    MISE_SHIMS="$HOME/.local/share/mise/shims"
    USER_BIN="$HOME/.local/bin"
    export PATH=$LOCAL_BIN:$MISE_SHIMS:$USER_BIN:/usr/local/bin:$PATH
  fi

  # Remove duplicate paths and trailing slashes
  path_array=("${(@s/:/)PATH}")
  declare -A seen
  new_path=""
  for dir in "${path_array[@]}"; do
    # Remove trailing slash
    dir="${dir%/}"
    # Skip if already seen
    if [[ -z "${seen[$dir]}" ]]; then
      seen[$dir]=1
      if [[ -z "$new_path" ]]; then
        new_path="$dir"
      else
        new_path="$new_path:$dir"
      fi
    fi
  done
  export PATH="$new_path"
}

# Check if a path is allowed by direnv (pure zsh, no subprocesses)
direnv_path_allowed() {
  # Force null_glob locally so an empty/missing allow dir expands to nothing
  # instead of throwing a fatal "no matches found" (which aborts cd-prefixed
  # commands under shells that don't honor the (N) qualifier, e.g. Claude's).
  emulate -L zsh
  setopt local_options null_glob
  local allow_dir=$HOME/.local/share/direnv/allow
  local f allowed_path
  for f in $allow_dir/*; do
    allowed_path=$(<$f)
    allowed_path=${allowed_path%/.envrc}
    [[ "$1" == "$allowed_path" ]] && return 0
  done
  return 1
}

loadenv() {
  # No-op under Claude Code / agents. loadenv can get wired into a chpwd hook
  # that persists in Claude's frozen shell snapshot; returning early keeps cd
  # from triggering direnv/env work in non-interactive Bash-tool shells.
  [[ -n "$CLAUDECODE" || -n "$AI_AGENT" || -n "$CLAUDE_CODE_ENTRYPOINT" ]] && return

  normalize_path

  # Detect symlinked directories
  # This comes up quite a lot when working with Go
  SYMPATH=$(pwd)
  REALPATH=$(pwd -P)
  [[ "$SYMPATH" == "$REALPATH" ]] || echo "\x1b[33mYou have entered a symlink directory. Real path is \x1b[1m${REALPATH/$HOME/~}\x1b[0m"

  # Only continue if the path is allowed by direnv
  if direnv_path_allowed $PWD -eq 0; then
    if [[ "$PRINT_TRUSTED_DIR" -ne "false" ]]; then
      echo "Trusted directory."
    fi
  else
    return
  fi

  if [[ -f .zshenv.local ]]; then; source .zshenv.local; fi
  if [[ -f Gemfile ]]; then; +env ruby; fi
  if [[ -f .ruby-version ]]; then; +env ruby; fi
  if [[ -f backend/Gemfiile ]]; then; +env ruby; fi
  if [[ -f package.json ]]; then; +env node; fi
  if [[ -f .node-version ]]; then; +env node; fi
  if [[ -f frontend/package.json ]]; then; +env node; fi
  # if [[ $(ls -1 | grep '.go$' | wc -l | awk '{$1=$1};1') != '0' ]]; then; +env go; fi

  # Load everything when inside a vscode terminal
  # if [[ "$TERM_PROGRAM" == "vscode" ]]; then
  #   +env ruby
  #   +env node
  #   +env go
  #   +env python
  # fi
}



# https://marcqualie.com/2015/08/remove-deleted-git-branches
# Cleanup local branches whose upstream has been deleted from the remote.
# git always pads the marker column to 2 chars (* current, + worktree), so
# strip those before reading the name to avoid grabbing the "+" sign.
git-branch-cleanup() {
  local gbc_gone_branches gbc_branch_line gbc_branch_name gbc_confirm gbc_worktree_path
  local -a gbc_plain_branches gbc_worktree_branches
  gbc_gone_branches=$(git --no-pager branch -vv | grep ': gone]')

  if [[ -z "$gbc_gone_branches" ]]; then
    echo "No gone branches to clean up."
    return 0
  fi

  echo "The following branches have been deleted from the remote:"
  while IFS= read -r gbc_branch_line; do
    gbc_branch_name=$(echo "$gbc_branch_line" | cut -c3- | awk '{print $1}')
    if [[ "$gbc_branch_line" == "+"* ]]; then
      gbc_worktree_branches+=("$gbc_branch_name")
      echo "  $gbc_branch_name (worktree)"
    else
      gbc_plain_branches+=("$gbc_branch_name")
      echo "  $gbc_branch_name"
    fi
  done <<< "$gbc_gone_branches"

  echo -n "Delete all of these branches? [y/N] "
  read -r gbc_confirm
  if [[ "$gbc_confirm" != [yY] ]]; then
    echo "Aborted."
    return 0
  fi

  # Plain branches can be deleted directly.
  for gbc_branch_name in "${gbc_plain_branches[@]}"; do
    git branch -D "$gbc_branch_name"
  done

  # Worktree branches are checked out elsewhere, so remove the worktree first,
  # then delete the now-detached branch.
  for gbc_branch_name in "${gbc_worktree_branches[@]}"; do
    gbc_worktree_path=$(git worktree list --porcelain | awk -v br="refs/heads/$gbc_branch_name" '
      $1 == "worktree" { wt = $2 }
      $1 == "branch" && $2 == br { print wt }')
    if [[ -n "$gbc_worktree_path" ]]; then
      git worktree remove "$gbc_worktree_path" && git branch -D "$gbc_branch_name"
    else
      git branch -D "$gbc_branch_name"
    fi
  done
}

git-checkout-main-pull() {
  local gcomp_git_dir gcomp_common_dir gcomp_main_root

  # Bail early if we're not inside a git repository.
  if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "Not inside a git repository."
    return 1
  fi

  # In a linked worktree the per-worktree git dir differs from the shared
  # common dir. main is already checked out in the primary worktree, so cd
  # there first to avoid "main is already checked out" errors. Ask git for
  # absolute paths directly rather than resolving via cd, which would invoke
  # the custom cd() override and mask the result.
  gcomp_git_dir=$(git rev-parse --path-format=absolute --git-dir)
  gcomp_common_dir=$(git rev-parse --path-format=absolute --git-common-dir)
  if [[ "$gcomp_git_dir" != "$gcomp_common_dir" ]]; then
    gcomp_main_root=$(dirname "$gcomp_common_dir")
    if [[ -z "$gcomp_main_root" || "$gcomp_main_root" == "." ]]; then
      echo "Failed to resolve primary worktree path (common dir: '$gcomp_common_dir')." >&2
      return 1
    fi
    echo "In a worktree, switching to primary worktree: $gcomp_main_root"
    cd "$gcomp_main_root" || return 1
  fi

  git -c core.hooksPath=/dev/null checkout main &&
    git -c core.hooksPath=/dev/null pull &&
    ~/.dotfiles/.githooks/post-checkout
}

flushdns () {
  dscacheutil -flushcache
  sudo killall -HUP mDNSResponder
}



update-dotfiles() {
  cd ~/.dotfiles
  git pull --rebase
  ~/.dotfiles/script/update
  source ~/.zshrc
  cd -
}



boost-timemachine() {
  sudo sysctl debug.lowpri_throttle_enabled=0
}


typeset -AHg envz
function +env() {
  local cmd="${1}env"
  case $1 in
    node) cmd="nodenv" ;;
    ruby) cmd="rbenv" ;;
    python) cmd="pyenv" ;;
  esac
  if [ "$envz[$cmd]" != "" ]; then
    if [[ -o interactive ]]; then
      echo "+env ${cmd} ${fg[black]}(cached)${reset_color}"
    fi
    return 1
  fi
  envz[$cmd]=$cmd

  if [[ -o interactive ]]; then
    echo "+env ${cmd}"
  fi

  # Lazy init: defer eval "$(cmd init -)" until the env manager is actually invoked.
  # Commands like node/ruby already work via shims on PATH.
  eval "function $cmd() {
    unfunction $cmd 2>/dev/null
    eval \"\$(command $cmd init -)\"
    normalize_path
    $cmd \"\$@\"
  }"
}
