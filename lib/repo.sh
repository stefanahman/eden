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
#   eden_main_dir, eden_main_refresh   the copy of its main that live
#                     settings come from (below).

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

# The copy of main that live settings come from.
#
#   eden_main_dir      where the copies are kept
#   eden_main_refresh  fetches the gardens repo's main into eden's own
#                      repository, unpacks it, and prints the copy's path
#                      (<dir>/current); exit 1 with the reason on stderr
#                      when there is no copy to give
#
# Claude Code's settings.json says what an agent may do, and its status
# line command runs with your access. Linked from the checkout, an edit
# there would change them at once, before any review, so graft-claude
# links them from this copy instead: a change goes live once it is merged
# and grafted. The copy is the tree of origin's main, unpacked with git
# archive into <dir>/<commit>, with <dir>/current pointing at it: a hook
# that finds its scripts beside settings.json finds main's.
#
# Everything in the checkout, its .git included, is where agents work, so
# none of it is read for the copy. eden keeps a bare repository of its
# own, <dir>.git, whose origin is copied from the checkout once, when it
# is made; an origin that is the checkout itself, by any spelling, is
# refused then. Each refresh fetches main there and unpacks it with no
# config or attributes but that repository's, so no ref, branch.main.*,
# url rewrite, filter or export-ignore in the checkout changes what goes
# live. A checkout whose origin later differs is named on stderr; to
# follow it, delete <dir>.git. The fetch still reads your global git
# config, for its credentials. When the fetch fails (offline, a remote
# that cannot be reached), the copy stays at the last main fetched, and
# that is said on stderr. A write into the copy, by Claude Code or
# anyone, is gone once main moves on. A sandboxed command cannot write
# there at all.
eden_main_dir() {
    printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/eden/main"
}

# _eden_link_out <dir>: prints the first link under dir, as a path in it,
# whose target is absolute or climbs out of dir, and fails; succeeds when
# there is none. A link from main's tree into the checkout would make an
# edit there live.
_eden_link_out() {
    local root="$1" link rel target part out
    local -a parts stack
    while IFS= read -r link; do
        rel="${link#"$root"/}"
        target="$(readlink "$link")"
        if [[ "$target" == /* ]]; then
            printf '%s\n' "$rel"
            return 1
        fi
        stack=()
        IFS=/ read -r -a parts <<< "$(dirname "$rel")/$target"
        out=""
        for part in "${parts[@]}"; do
            case "$part" in
                ''|.) ;;
                ..)
                    if [[ ${#stack[@]} -eq 0 ]]; then out=1; break; fi
                    unset 'stack[${#stack[@]}-1]'
                    ;;
                *) stack+=("$part") ;;
            esac
        done
        if [[ -n "$out" ]]; then
            printf '%s\n' "$rel"
            return 1
        fi
    done < <(find "$root" -type l)
    return 0
}

eden_main_refresh() {
    local repo dir git url own gd sha tmp old bad
    dir="$(eden_main_dir)"
    git="$dir.git"
    if ! repo="$(eden_branches_repo)"; then
        echo "no gardens repo is set up (eden init <repo>)" >&2
        return 1
    fi
    url="$(git -C "$repo" config --get remote.origin.url 2>/dev/null)" || url=""
    if [[ ! -d "$git" ]]; then
        if [[ -z "$url" ]]; then
            printf '%s has no remote origin, so what main is there is unknown\n' "$repo" >&2
            return 1
        fi
        # The checkout itself, by any spelling (., its path, its .git,
        # file://, a worktree of it), would make its own commits main.
        # A worktree of it shares its refs: compare the common git dir.
        own="$(cd "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" 2>/dev/null && pwd -P)"
        gd="$(cd "$repo" 2>/dev/null && git -C "${url#file://}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || gd=""
        if [[ -n "$gd" && "$(cd "$gd" 2>/dev/null && pwd -P)" == "$own" ]]; then
            printf '%s has itself as its origin, so its main is not a remote one\n' "$repo" >&2
            return 1
        fi
        mkdir -p "$(dirname "$git")" || return 1
        tmp="$(mktemp -d "$git.XXXXXX")" || return 1
        if ! git init --quiet --bare "$tmp" \
            || ! git --git-dir="$tmp" config remote.origin.url "$url" \
            || ! mv "$tmp" "$git"; then
            rm -rf "$tmp"
            printf 'could not set up %s\n' "$git" >&2
            return 1
        fi
    fi
    own="$(git --git-dir="$git" config --get remote.origin.url)"
    if [[ -n "$url" && "$url" != "$own" ]]; then
        printf '%s fetches main from %s, not from %s as the checkout says; to follow the checkout, delete %s\n' \
            "$git" "$own" "$url" "$git" >&2
    fi
    if ! git --git-dir="$git" fetch --quiet --no-tags origin '+refs/heads/main:refs/heads/main' >/dev/null 2>&1; then
        if [[ -d "$dir/current/" ]]; then
            printf 'could not fetch %s, so the copy of main stays at %s\n' "$own" "$(readlink "$dir/current" | cut -c1-7)" >&2
            printf '%s\n' "$dir/current"
            return 0
        fi
        printf 'could not fetch %s, so what main is there is unknown\n' "$own" >&2
        return 1
    fi
    sha="$(git --git-dir="$git" rev-parse --verify --quiet 'refs/heads/main^{commit}')" || {
        printf 'could not read the main fetched from %s\n' "$own" >&2
        return 1
    }
    if [[ ! -d "$dir/$sha" ]]; then
        mkdir -p "$dir" || return 1
        tmp="$(mktemp -d "$dir/.unpack.XXXXXX")" || return 1
        # With no config or attributes but eden's own repository's, which
        # sets none: no filter or export-ignore can change a file.
        if ! GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ATTR_NOSYSTEM=1 \
            git --git-dir="$git" -c core.attributesFile=/dev/null \
                archive --format=tar -o "$tmp.tar" "$sha" \
            || ! tar -xf "$tmp.tar" -C "$tmp"; then
            rm -rf "$tmp" "$tmp.tar"
            printf 'could not unpack main (%s) from %s\n' "${sha:0:7}" "$git" >&2
            return 1
        fi
        rm -f "$tmp.tar"
        if ! bad="$(_eden_link_out "$tmp")"; then
            rm -rf "$tmp"
            if [[ -d "$dir/current/" ]]; then
                printf 'main (%s) holds a link that leads out of it, %s, so the copy of main stays at %s\n' \
                    "${sha:0:7}" "$bad" "$(readlink "$dir/current" | cut -c1-7)" >&2
                printf '%s\n' "$dir/current"
                return 0
            fi
            printf 'main (%s) holds a link that leads out of it, %s\n' "${sha:0:7}" "$bad" >&2
            return 1
        fi
        # Another graft may have unpacked the same commit meanwhile: mv
        # would then move this copy into that one.
        if [[ -d "$dir/$sha" ]]; then
            rm -rf "$tmp"
        elif ! mv "$tmp" "$dir/$sha"; then
            rm -rf "$tmp"
            printf 'could not unpack main (%s) from %s\n' "${sha:0:7}" "$git" >&2
            return 1
        fi
    fi
    ln -sfn "$sha" "$dir/current" || return 1
    # Older copies: nothing links into them but through current. An
    # unpack folder left by a graft that was stopped goes too.
    for old in "$dir"/* "$dir"/.unpack.*; do
        [[ "$old" != "$dir/current" && "$old" != "$dir/$sha" ]] || continue
        [[ -d "$old" && ! -L "$old" ]] || continue
        rm -rf "$old"
    done
    printf '%s\n' "$dir/current"
}
