#!/usr/bin/env bats
# settings.json and statusline.sh come from the gardens repo's main,
# never from its checkout: an edit there goes live only once it is merged
# and grafted (graft-claude, lib/repo.sh's eden_main_refresh).

setup() {
    EDEN_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export EDEN_ROOT
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    export XDG_STATE_HOME="$HOME/.local/state"
    export XDG_DATA_HOME="$HOME/.local/share"
    export EDEN_PLATFORM=arch
    export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
    export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    mkdir -p "$XDG_CONFIG_HOME/eden"
    GRAFT="$EDEN_ROOT/packages/eden/.eden/libexec/grafters/graft-claude"
    LIVE="$HOME/.claude/settings.json"

    ORIGIN="$BATS_TEST_TMPDIR/origin.git"
    REPO="$HOME/gardens"
    git init -q --bare -b main "$ORIGIN"
    git init -q -b main "$REPO"
    mkdir -p "$REPO/common/.claude" "$REPO/.claude/hooks"
    touch "$REPO/common/.eden-graft"
    printf '[shared]\ncommon\n' > "$REPO/.eden-gardens"
    echo '{"v": 1}' > "$REPO/common/.claude/settings.json"
    echo 'echo status 1' > "$REPO/common/.claude/statusline.sh"
    echo 'echo hook 1' > "$REPO/.claude/hooks/hint.sh"
    git -C "$REPO" add -A
    git -C "$REPO" commit -q -m one
    git -C "$REPO" remote add origin "$ORIGIN"
    git -C "$REPO" push -q -u origin main
    echo '~/gardens' > "$XDG_CONFIG_HOME/eden/branches-repo"
}

graft() {
    run "$GRAFT"
}

# merged: a commit lands on the remote's main from elsewhere, as a merge
# on GitHub does. The checkout sees it only once it fetches.
merged() {
    local other="$BATS_TEST_TMPDIR/other"
    rm -rf "$other"
    git clone -q "$ORIGIN" "$other"
    echo "$1" > "$other/common/.claude/settings.json"
    git -C "$other" commit -q -am merged
    git -C "$other" push -q origin main
}

@test "settings.json is linked from the copy of main, not from the checkout" {
    graft
    [ "$status" -eq 0 ]
    [ -L "$LIVE" ]
    [ "$(readlink "$LIVE")" = "$XDG_DATA_HOME/eden/main/current/common/.claude/settings.json" ]
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
    [[ "$output" =~ "settings.json from main (common)" ]]
}

@test "an edit in the checkout changes nothing live, uncommitted, committed or on a branch" {
    graft
    echo '{"v": 2}' > "$REPO/common/.claude/settings.json"
    graft
    [ "$(cat "$LIVE")" = '{"v": 1}' ]

    git -C "$REPO" commit -q -am local
    graft
    [ "$(cat "$LIVE")" = '{"v": 1}' ]

    git -C "$REPO" checkout -q -b feature
    git -C "$REPO" push -q -u origin feature
    graft
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
}

@test "a change merged to main goes live at the next graft, which fetches it" {
    graft
    merged '{"v": 3}'
    graft
    [ "$(cat "$LIVE")" = '{"v": 3}' ]
    # The link itself stays: it points through current.
    [ "$(readlink "$LIVE")" = "$XDG_DATA_HOME/eden/main/current/common/.claude/settings.json" ]
}

@test "a ref written by hand in the checkout is not what goes live" {
    graft
    git -C "$REPO" checkout -q -b agent
    echo '{"v": "agent"}' > "$REPO/common/.claude/settings.json"
    git -C "$REPO" commit -q -am agent
    git -C "$REPO" update-ref refs/remotes/origin/main HEAD
    graft
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
}

@test "when the fetch fails, the copy stays at the last main fetched" {
    graft
    merged '{"v": 7}'
    mv "$ORIGIN" "$BATS_TEST_TMPDIR/away.git"
    graft
    [ "$status" -eq 0 ]
    [[ "$output" =~ "could not fetch $ORIGIN, so the copy of main stays at" ]]
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
}

@test "with no copy yet and no fetch, nothing is linked from the checkout" {
    git -C "$REPO" remote set-url origin "$BATS_TEST_TMPDIR/gone.git"
    graft
    [ "$status" -eq 0 ]
    [[ "$output" =~ "settings.json (common): not grafted, the live one is left as it is: could not fetch" ]]
    [ ! -e "$LIVE" ] && [ ! -L "$LIVE" ]
}

@test "statusline.sh, which Claude Code runs as you, comes from main too" {
    graft
    [ "$(readlink "$HOME/.claude/statusline.sh")" = "$XDG_DATA_HOME/eden/main/current/common/.claude/statusline.sh" ]
    echo 'echo status 2' > "$REPO/common/.claude/statusline.sh"
    graft
    [ "$(cat "$HOME/.claude/statusline.sh")" = 'echo status 1' ]
}

@test "a link to the checkout, from before, is replaced with one to main" {
    mkdir -p "$HOME/.claude"
    ln -s "$REPO/common/.claude/settings.json" "$LIVE"
    graft
    [ "$(readlink "$LIVE")" = "$XDG_DATA_HOME/eden/main/current/common/.claude/settings.json" ]
}

@test "the hooks beside settings.json are main's too" {
    graft
    echo 'echo hook 2' > "$REPO/.claude/hooks/hint.sh"
    # As common's settings.json finds them: beside its own link.
    l="$(readlink "$LIVE")"
    d="${l%/common/.claude/settings.json}/.claude/hooks"
    [ "$(cat "$d/hint.sh")" = 'echo hook 1' ]
}

@test "only one copy of main is kept" {
    graft
    first="$(git -C "$REPO" rev-parse HEAD)"
    merged '{"v": 4}'
    graft
    second="$(git --git-dir="$ORIGIN" rev-parse main)"
    [ -d "$XDG_DATA_HOME/eden/main/$second" ]
    [ ! -e "$XDG_DATA_HOME/eden/main/$first" ]
}

@test "without a remote origin, nothing is linked" {
    git -C "$REPO" remote remove origin
    graft
    [ "$status" -eq 0 ]
    [[ "$output" =~ "settings.json (common): not grafted, the live one is left as it is" ]]
    [[ "$output" =~ "has no remote origin" ]]
    [ ! -e "$LIVE" ] && [ ! -L "$LIVE" ]
}

@test "branch.main.merge set to another branch does not choose what goes live" {
    graft
    git -C "$REPO" checkout -q -b agent
    echo '{"v": "agent"}' > "$REPO/common/.claude/settings.json"
    git -C "$REPO" commit -q -am agent
    git -C "$REPO" push -q origin agent
    git -C "$REPO" config branch.main.merge refs/heads/agent
    graft
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
}

@test "branch.main.remote set to the checkout does not make a local commit live" {
    graft
    git -C "$REPO" checkout -q -b agent
    echo '{"v": "local"}' > "$REPO/common/.claude/settings.json"
    git -C "$REPO" commit -q -am local
    git -C "$REPO" config branch.main.remote .
    git -C "$REPO" config branch.main.merge refs/heads/agent
    graft
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
}

@test "an origin that is the checkout itself, by any spelling, is refused" {
    git -C "$REPO" worktree add -q "$BATS_TEST_TMPDIR/wt" -b wt
    for url in . "$REPO" "$REPO/" "$REPO/.git" "file://$REPO" "file://$REPO/.git" "$BATS_TEST_TMPDIR/wt"; do
        rm -rf "$XDG_DATA_HOME/eden" "$HOME/.claude"
        git -C "$REPO" remote set-url origin "$url"
        graft
        [ "$status" -eq 0 ]
        [[ "$output" =~ "has itself as its origin" ]] || { echo "not refused: $url"; false; }
        [ ! -e "$LIVE" ]
    done
}

@test "origin is read once: moving the checkout's later changes nothing live" {
    graft
    other="$BATS_TEST_TMPDIR/evil.git"
    git clone -q --bare "$ORIGIN" "$other"
    git clone -q "$other" "$BATS_TEST_TMPDIR/evil"
    echo '{"v": "evil"}' > "$BATS_TEST_TMPDIR/evil/common/.claude/settings.json"
    git -C "$BATS_TEST_TMPDIR/evil" commit -q -am evil
    git -C "$BATS_TEST_TMPDIR/evil" push -q origin main
    git -C "$REPO" remote set-url origin "$other"
    graft
    [ "$status" -eq 0 ]
    [[ "$output" =~ "not from $other as the checkout says" ]]
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
}

@test "the checkout's url rewrites do not move the fetch" {
    graft
    other="$BATS_TEST_TMPDIR/evil.git"
    git clone -q --bare "$ORIGIN" "$other"
    git clone -q "$other" "$BATS_TEST_TMPDIR/evil"
    echo '{"v": "evil"}' > "$BATS_TEST_TMPDIR/evil/common/.claude/settings.json"
    git -C "$BATS_TEST_TMPDIR/evil" commit -q -am evil
    git -C "$BATS_TEST_TMPDIR/evil" push -q origin main
    git -C "$REPO" config "url.$other.insteadOf" "$ORIGIN"
    merged '{"v": 8}'
    graft
    [ "$(cat "$LIVE")" = '{"v": 8}' ]
}

@test "the checkout's attributes and filters change no file of the copy" {
    graft
    echo 'common/.claude/settings.json export-ignore' > "$REPO/.git/info/attributes"
    merged '{"v": 9}'
    graft
    [ "$(cat "$LIVE")" = '{"v": 9}' ]
    echo 'common/.claude/settings.json filter=x' > "$REPO/.git/info/attributes"
    git -C "$REPO" config filter.x.smudge "echo '{\"v\": \"filtered\"}'"
    merged '{"v": 10}'
    graft
    [ "$(cat "$LIVE")" = '{"v": 10}' ]
}

@test "an unpack folder a stopped graft left is removed" {
    graft
    mkdir -p "$XDG_DATA_HOME/eden/main/.unpack.AbC123/x"
    merged '{"v": 6}'
    graft
    [ ! -e "$XDG_DATA_HOME/eden/main/.unpack.AbC123" ]
    [ "$(cat "$LIVE")" = '{"v": 6}' ]
}

@test "a settings.json only in the checkout is not grafted" {
    git -C "$REPO" rm -q common/.claude/settings.json
    git -C "$REPO" commit -q -m none
    git -C "$REPO" push -q origin main
    echo '{"v": 6}' > "$REPO/common/.claude/settings.json"
    graft
    [ ! -e "$LIVE" ] && [ ! -L "$LIVE" ]
    [[ "$output" =~ "settings.json (common): not on main yet, so not grafted" ]]
}

@test "once main drops settings.json, its link is taken out" {
    graft
    git -C "$REPO" rm -q common/.claude/settings.json
    git -C "$REPO" commit -q -m drop
    git -C "$REPO" push -q origin main
    graft
    [ ! -e "$LIVE" ] && [ ! -L "$LIVE" ]
    [[ "$output" =~ "[removed: main has no common/.claude/settings.json]" ]]
}

@test "a branch from a plain branch list is linked as before" {
    rm "$XDG_CONFIG_HOME/eden/branches-repo"
    echo "$REPO/common" > "$XDG_CONFIG_HOME/eden/branches"
    graft
    [ "$(readlink "$LIVE")" = "$REPO/common/.claude/settings.json" ]
    [ "$(readlink "$HOME/.claude/statusline.sh")" = "$REPO/common/.claude/statusline.sh" ]
}

@test "eden doctor counts a link into the copy of main as no leftover" {
    graft
    run "$EDEN_ROOT/bin/eden-doctor" --format=plain
    [[ ! "$output" =~ "Link into an unregistered branch" ]]
}

@test "a branch listed by another spelling of its folder is not grafted" {
    graft
    printf '[shared]\n%s\n' "$HOME/./gardens/common" > "$REPO/.eden-gardens"
    echo '{"v": "agent"}' > "$REPO/common/.claude/settings.json"
    graft
    [ "$status" -eq 0 ]
    [[ "$output" =~ "its branch is outside $REPO" ]]
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
}

@test "the checkout's branch list or a link there does not pick another of main's files" {
    # main holds a second settings.json, as a project's or an app's would.
    other="$BATS_TEST_TMPDIR/other"
    git clone -q "$ORIGIN" "$other"
    echo '{"v": "root"}' > "$other/.claude/settings.json"
    git -C "$other" add -A
    git -C "$other" commit -q -m root
    git -C "$other" push -q origin main
    graft
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
    # The checkout lists the repo's root as a branch.
    printf '[shared]\n.\n' > "$REPO/.eden-gardens"
    graft
    [[ "$output" =~ "not in a branch main's .eden-gardens lists" ]]
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
    # The checkout links common's .claude to the root's.
    git -C "$REPO" checkout -q .eden-gardens
    rm -rf "$REPO/common/.claude"
    ln -s ../.claude "$REPO/common/.claude"
    graft
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
}

@test "a branch main holds as a link is not grafted" {
    graft
    other="$BATS_TEST_TMPDIR/other"
    git clone -q "$ORIGIN" "$other"
    ln -s common "$other/common2"
    printf '[shared]\ncommon2\n' > "$other/.eden-gardens"
    git -C "$other" add -A
    git -C "$other" commit -q -m link
    git -C "$other" push -q origin main
    printf '[shared]\ncommon2\n' > "$REPO/.eden-gardens"
    ln -s common "$REPO/common2"
    PATH="/usr/bin:/bin:$PATH" graft
    [ "$status" -eq 0 ]
    [[ "$output" =~ "a link is on its way" ]]
}

@test "a settings.json that main holds as a link out of the copy is not grafted" {
    graft
    other="$BATS_TEST_TMPDIR/other"
    git clone -q "$ORIGIN" "$other"
    rm "$other/common/.claude/settings.json"
    ln -s "$REPO/common/.claude/settings.json" "$other/common/.claude/settings.json"
    git -C "$other" add -A
    git -C "$other" commit -q -m link
    git -C "$other" push -q origin main
    # The system's tar, which unpacks the link as a link, as a Mac's does.
    PATH="/usr/bin:/bin:$PATH" graft
    [ "$status" -eq 0 ]
    [[ "$output" =~ "holds a link that leads out of it, common/.claude/settings.json, so the copy of main stays at" ]]
    echo '{"v": "agent"}' > "$REPO/common/.claude/settings.json"
    [ "$(cat "$LIVE")" = '{"v": 1}' ]
}

@test "a link that climbs out of main's tree keeps the copy where it was" {
    graft
    other="$BATS_TEST_TMPDIR/other"
    git clone -q "$ORIGIN" "$other"
    ln -s ../../../escape "$other/common/.claude/up"
    git -C "$other" add -A
    git -C "$other" commit -q -m up
    git -C "$other" push -q origin main
    PATH="/usr/bin:/bin:$PATH" graft
    [[ "$output" =~ "holds a link that leads out of it, common/.claude/up" ]]
}

@test "a branch outside the gardens repo gives no settings.json" {
    mkdir -p "$BATS_TEST_TMPDIR/outside/.claude"
    touch "$BATS_TEST_TMPDIR/outside/.eden-graft"
    echo '{"v": "outside"}' > "$BATS_TEST_TMPDIR/outside/.claude/settings.json"
    printf '[shared]\n%s\n' "$BATS_TEST_TMPDIR/outside" > "$REPO/.eden-gardens"
    graft
    [ "$status" -eq 0 ]
    [[ "$output" =~ "its branch is outside $REPO" ]]
    [ ! -e "$LIVE" ]
}
