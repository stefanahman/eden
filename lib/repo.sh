# shellcheck shell=bash
# repo.sh — keeping the repo with the gardens up to date.
#
# Source it after lib/branches.sh:
#
#   eden_branches_repo_not_remote_main  prints why the repo eden init
#                     pointed at is not main as its remote has it: another
#                     branch, uncommitted changes, a remote it cannot
#                     fetch, no upstream, or local commits. Fetches
#                     first. Exit 0 when it printed a reason, 1 when it
#                     is main (or there is no such repo, or it is not a
#                     git checkout).
#   eden_branches_repo_pull    fast-forwards that repo when it is main;
#                     prints what happened. Exit 0 when it is up to date
#                     (or there is none), 1 when it is not main or could
#                     not be pulled, 2 when it was updated.

# Its checkout is what eden grafts from and installs Brewfiles from, so
# only main as its remote has it is applied: a working branch,
# uncommitted changes (a file git does not track too: graft-bin would
# put it on PATH), a remote that cannot be fetched, a main with no
# upstream, or commits not yet on the remote stay as they are, and are
# not applied. App state written into a folder grafted whole belongs in
# the repo's .gitignore.
eden_branches_repo_not_remote_main() {
    local repo branch ahead
    repo="$(eden_branches_repo)" || return 1
    git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || return 1
    branch="$(git -C "$repo" symbolic-ref --quiet --short HEAD 2>/dev/null)" || branch="a detached HEAD"
    if [[ "$branch" != main ]]; then
        printf '%s is on %s, not main; eden update applies only main\n' "$repo" "$branch"
        return 0
    fi
    if [[ -n "$(git -C "$repo" status --porcelain 2>/dev/null)" ]]; then
        printf '%s has uncommitted changes; eden update applies only main: commit them, stash them (git stash -u), or gitignore app state\n' "$repo"
        return 0
    fi
    # Against the remote as it is now: a commit merged there since the
    # last fetch is no longer local.
    if ! git -C "$repo" fetch --quiet >/dev/null 2>&1; then
        printf 'Could not fetch %s: its remote cannot be reached, so what main is there is unknown\n' "$repo"
        return 0
    fi
    if ! ahead="$(git -C "$repo" rev-list --count '@{upstream}..HEAD' 2>/dev/null)"; then
        printf '%s has no upstream for main, so what main is there is unknown\n' "$repo"
        return 0
    fi
    if [[ "$ahead" -gt 0 ]]; then
        printf '%s has %s local commit(s) on main that are not on its remote; push or drop them\n' "$repo" "$ahead"
        return 0
    fi
    return 1
}

eden_branches_repo_pull() {
    local repo before after
    repo="$(eden_branches_repo)" || return 0
    git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || return 0
    if eden_branches_repo_not_remote_main; then
        return 1
    fi
    before="$(git -C "$repo" rev-parse HEAD 2>/dev/null)"
    # eden_branches_repo_not_remote_main has just fetched, or refused.
    local reason
    if ! reason="$(git -C "$repo" merge --ff-only --quiet '@{upstream}' 2>&1)"; then
        reason="$(printf '%s\n' "$reason" | awk 'NF && !seen { print; seen = 1 }')"
        printf 'Could not fast-forward %s (%s); pull it by hand\n' "$repo" "${reason:-no reason given}"
        return 1
    fi
    after="$(git -C "$repo" rev-parse HEAD 2>/dev/null)"
    if [[ "$before" == "$after" ]]; then
        printf '%s is up to date\n' "$repo"
        return 0
    fi
    printf '%s updated: %s\n' "$repo" "$(git -C "$repo" log --oneline "$before..$after" | wc -l | tr -d ' ') new commit(s)"
    return 2
}
