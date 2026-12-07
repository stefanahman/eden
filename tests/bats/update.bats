#!/usr/bin/env bats
# `eden update` and its three parts: config, packages, claude. The trunk
# is a sandbox clone of a local remote; stow, brew, yay, pacman, sudo,
# claude and eden graft are stubs that log their calls to $CALLS.

setup() {
    EDEN_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_CONFIG_HOME="$HOME/.config"
    export XDG_STATE_HOME="$HOME/.local/state"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.test GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.test
    export EDEN_PLATFORM=arch
    mkdir -p "$XDG_CONFIG_HOME/eden"
    export CALLS="$BATS_TEST_TMPDIR/calls"
    : > "$CALLS"
    export STUB_FAIL=""

    # The trunk: the script under test and what it reads, on main.
    local src="$BATS_TEST_TMPDIR/trunk-src"
    git init -q -b main "$src"
    mkdir -p "$src/bin" "$src/lib" "$src/packages/common" "$src/packages/arch" "$src/packages/mac"
    touch "$src/packages/common/.keep" "$src/packages/arch/.keep" "$src/packages/mac/.keep"
    cp "$EDEN_ROOT/bin/eden-update" "$src/bin/"
    cp "$EDEN_ROOT"/lib/*.sh "$src/lib/"
    cat > "$src/bin/eden-graft" <<'EOF'
#!/bin/bash
# Knows --skip, as eden graft does.
echo "eden-graft $*" >> "$CALLS"
[[ " $STUB_FAIL " == *" eden-graft "* ]] && exit 1
exit 0
EOF
    chmod +x "$src/bin/eden-graft"
    echo 'brew "git"' > "$src/Brewfile"
    printf '%s\n' '# Arch packages' '' 'git' 'jq   # reads JSON' > "$src/pacman.txt"
    git -C "$src" add -A
    git -C "$src" commit -q -m "feat: the trunk"
    git clone -q --bare "$src" "$BATS_TEST_TMPDIR/trunk.git"
    TRUNK="$BATS_TEST_TMPDIR/trunk"
    git clone -q "$BATS_TEST_TMPDIR/trunk.git" "$TRUNK"
    echo main > "$XDG_CONFIG_HOME/eden/track"
    : > "$XDG_CONFIG_HOME/eden/branches"

    # The stubs.
    STUBS="$BATS_TEST_TMPDIR/stubs"
    mkdir -p "$STUBS"
    for tool in stow brew yay pacman claude; do
        cat > "$STUBS/$tool" <<'EOF'
#!/bin/bash
name="$(basename "$0")"
echo "$name $*" >> "$CALLS"
[[ " $STUB_FAIL " == *" $name "* ]] && exit 1
case "$name $1" in
    "brew --prefix") echo "$BATS_TEST_TMPDIR/brew" ;;
    "claude --version") cat "$BATS_TEST_TMPDIR/claude-version" ;;
    "claude update") echo "2.0.1 (Claude Code)" > "$BATS_TEST_TMPDIR/claude-version" ;;
    "claude plugin")
        if [[ "$2" == list ]]; then
            cat <<'JSON'
[
  {"id": "owl@owl", "scope": "user", "enabled": true},
  {"id": "team@acme", "scope": "project", "enabled": true},
  {"id": "cc-plugin-privacy@builtin", "scope": "user", "enabled": true}
]
JSON
        fi
        ;;
esac
exit 0
EOF
        chmod +x "$STUBS/$tool"
    done
    cat > "$STUBS/sudo" <<'EOF'
#!/bin/bash
echo "sudo $*" >> "$CALLS"
exec "$@"
EOF
    chmod +x "$STUBS/sudo"
    echo "2.0.0 (Claude Code)" > "$BATS_TEST_TMPDIR/claude-version"
    export PATH="$STUBS:$PATH"
}

update() {
    run "$TRUNK/bin/eden-update" "$@"
}

called() {
    grep -qxF -- "$1" "$CALLS"
}

# No call matches the pattern. A bare `! grep` never fails a bats test:
# set -e ignores a negated command, so the negation lives in a function.
none() {
    ! grep -qE -- "$1" "$CALLS"
}

# A new commit on the trunk's remote.
trunk_commit() {
    local src="$BATS_TEST_TMPDIR/trunk-src"
    git -C "$src" commit -q --allow-empty -m "$1"
    git -C "$src" push -q "$BATS_TEST_TMPDIR/trunk.git" main
}

# A branch on the branches list, with a Brewfile of its own.
branch_with_brewfile() {
    mkdir -p "$HOME/branches/work"
    echo 'cask "owl"' > "$HOME/branches/work/Brewfile"
    echo "$HOME/branches/work" > "$XDG_CONFIG_HOME/eden/branches"
}

# A repo with .eden-gardens, cloned where eden init would point.
gardens_repo() {
    local src="$BATS_TEST_TMPDIR/gardens-src"
    mkdir -p "$src/common"
    touch "$src/common/.eden-graft"
    echo 'brew "tree"' > "$src/common/Brewfile"
    printf '%s\n' '[shared]' common > "$src/.eden-gardens"
    git init -q -b main "$src"
    git -C "$src" add -A
    git -C "$src" commit -q -m gardens
    git clone -q --bare "$src" "$BATS_TEST_TMPDIR/gardens.git"
    git clone -q "$BATS_TEST_TMPDIR/gardens.git" "$HOME/gardens"
    echo "$HOME/gardens" > "$XDG_CONFIG_HOME/eden/branches-repo"
}

# eden update config ------------------------------------------------------------

@test "config pulls the trunk, re-plants, grafts without brew, and runs nothing else" {
    trunk_commit "feat: more"
    update config
    [ "$status" -eq 0 ]
    [[ "$output" =~ "1 new commit(s)" ]]
    called "stow -R -t $HOME -d packages common arch"
    called "eden-graft --skip brew"
    none '^(brew|yay|pacman|claude) '
    [ "$(git -C "$TRUNK" rev-parse HEAD)" = "$(git -C "$BATS_TEST_TMPDIR/trunk.git" rev-parse main)" ]
}

@test "config run twice: the second run finds the trunk current and grafts again" {
    trunk_commit "feat: more"
    update config
    [ "$status" -eq 0 ]
    : > "$CALLS"
    update config
    [ "$status" -eq 0 ]
    [[ "$output" =~ "Trunk already at main" ]]
    called "eden-graft --skip brew"
}

@test "config pulls the gardens repo on main and grafts it" {
    gardens_repo
    git -C "$BATS_TEST_TMPDIR/gardens-src" commit -q --allow-empty -m more
    git -C "$BATS_TEST_TMPDIR/gardens-src" push -q "$BATS_TEST_TMPDIR/gardens.git" main
    update config
    [ "$status" -eq 0 ]
    [[ "$output" =~ "$HOME/gardens updated: 1 new commit(s)" ]]
    called "eden-graft --skip brew"
}

@test "config leaves a gardens repo on a working branch alone and does not graft" {
    gardens_repo
    git -C "$HOME/gardens" checkout -q -b work
    update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "$HOME/gardens is on work, not main; eden update applies only main; not grafted" ]]
    none '^eden-graft'
}

@test "config refuses a trunk with uncommitted changes" {
    echo dirt > "$TRUNK/dirt"
    update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "uncommitted changes" ]]
    none '^stow'
}

@test "a failing graft fails config" {
    STUB_FAIL=eden-graft update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "eden graft failed" ]]
}

# eden update packages ----------------------------------------------------------

@test "packages on macOS: brew update, then brew bundle over the trunk's Brewfile and each branch's" {
    branch_with_brewfile
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 0 ]
    [ "$(head -n 1 "$CALLS")" = "brew update" ]
    called "brew bundle --upgrade --file=$TRUNK/Brewfile"
    called "brew bundle --upgrade --file=$HOME/branches/work/Brewfile"
    none '^(stow|eden-graft|claude|yay|pacman) '
    : > "$CALLS"
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 0 ]
    [ "$(grep -c '^brew bundle' "$CALLS")" -eq 2 ]
}

@test "packages on macOS names a copy in ~/.eden/bin that shadows Homebrew's command, not a link" {
    mkdir -p "$BATS_TEST_TMPDIR/brew/bin" "$HOME/.eden/bin"
    for tool in owl spaces; do
        printf '#!/bin/sh\n' > "$BATS_TEST_TMPDIR/brew/bin/$tool"
        chmod +x "$BATS_TEST_TMPDIR/brew/bin/$tool"
    done
    printf '#!/bin/sh\n' > "$HOME/.eden/bin/owl"
    ln -s "$BATS_TEST_TMPDIR/brew/bin/spaces" "$HOME/.eden/bin/spaces"
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 0 ]
    [[ "$output" =~ "~/.eden/bin/owl is a copy that shadows Homebrew's owl" ]]
    [[ ! "$output" =~ "~/.eden/bin/spaces" ]]
}

@test "packages on macOS: a failing Brewfile fails the part, and the next Brewfile still runs" {
    branch_with_brewfile
    cat > "$STUBS/brew" <<'EOF'
#!/bin/bash
echo "brew $*" >> "$CALLS"
[[ "$*" == *"--file=$TRUNK/Brewfile" ]] && exit 1
exit 0
EOF
    export TRUNK
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 1 ]
    [[ "$output" =~ "brew bundle failed for: $TRUNK/Brewfile" ]]
    called "brew bundle --upgrade --file=$HOME/branches/work/Brewfile"
}

@test "packages on Arch: yay installs what pacman.txt lists and is missing" {
    update packages
    [ "$status" -eq 0 ]
    called "yay -S --needed git jq"
    none '^pacman'
    update packages
    [ "$status" -eq 0 ]
    [ "$(grep -c '^yay' "$CALLS")" -eq 2 ]
}

@test "packages on Arch without yay: pacman through sudo" {
    rm "$STUBS/yay"
    update packages
    [ "$status" -eq 0 ]
    called "sudo pacman -S --needed git jq"
}

# eden update claude ------------------------------------------------------------

@test "claude: Claude Code, every marketplace, then each user plugin, never with -y" {
    update claude
    [ "$status" -eq 0 ]
    [[ "$output" =~ "Claude Code: 2.0.0 (Claude Code) → 2.0.1 (Claude Code)" ]]
    called "claude update"
    called "claude plugin marketplace update"
    called "claude plugin update owl@owl --scope user"
    none 'plugin update team@acme'
    none 'plugin update cc-plugin-privacy@builtin'
    none ' -y'
    none '^(stow|eden-graft|brew|yay|pacman) '
    update claude
    [ "$status" -eq 0 ]
    [[ "$output" =~ "Claude Code already at 2.0.1 (Claude Code)" ]]
}

@test "claude: a plugin that fails to update fails the part" {
    cat > "$STUBS/claude" <<'EOF'
#!/bin/bash
echo "claude $*" >> "$CALLS"
case "$1 $2" in
    "plugin list") echo '[{"id": "owl@owl", "scope": "user"}]' ;;
    "plugin update") exit 1 ;;
esac
exit 0
EOF
    update claude
    [ "$status" -eq 1 ]
    [[ "$output" =~ "Not updated: owl@owl" ]]
}

@test "claude without Claude Code installed fails and says how to install it" {
    rm "$STUBS/claude"
    PATH="$STUBS:/usr/bin:/bin" update claude
    [ "$status" -eq 1 ]
    [[ "$output" =~ "eden install claude-code" ]]
}

# eden update -------------------------------------------------------------------

@test "bare eden update runs config, packages and claude in that order" {
    update
    [ "$status" -eq 0 ]
    local graft brew claude
    graft=$(grep -n '^eden-graft' "$CALLS" | head -n 1 | cut -d: -f1)
    brew=$(grep -n '^yay' "$CALLS" | head -n 1 | cut -d: -f1)
    claude=$(grep -n '^claude update' "$CALLS" | head -n 1 | cut -d: -f1)
    [ "$graft" -lt "$brew" ] && [ "$brew" -lt "$claude" ]
    [[ "$output" =~ "eden update config packages claude: done" ]]
}

@test "a failed part is reported, the next part still runs, and eden update exits 1" {
    STUB_FAIL=yay update
    [ "$status" -eq 1 ]
    called "claude update"
    [[ "$output" =~ "eden update: failed: packages" ]]
    [[ ! "$output" =~ "failed: packages claude" ]]
}

@test "a subcommand takes no arguments, and an unknown one is refused" {
    update config --main
    [ "$status" -eq 1 ]
    [[ "$output" =~ "eden update config takes no arguments" ]]
    update brew
    [ "$status" -eq 1 ]
    [[ "$output" =~ "Unknown arg: brew" ]]
    [ ! -s "$CALLS" ]
}

@test "--check reports the trunk and applies nothing" {
    update --check
    [ "$status" -eq 0 ]
    [[ "$output" =~ "Track:    main" ]]
    [ ! -s "$CALLS" ]
}

@test "--latest switches the track and runs all three parts" {
    git -C "$BATS_TEST_TMPDIR/trunk-src" tag v0.1.0
    git -C "$BATS_TEST_TMPDIR/trunk-src" push -q "$BATS_TEST_TMPDIR/trunk.git" v0.1.0
    update --latest
    [ "$status" -eq 0 ]
    [ "$(cat "$XDG_CONFIG_HOME/eden/track")" = latest ]
    [ "$(git -C "$TRUNK" describe --tags --exact-match HEAD)" = v0.1.0 ]
    called "yay -S --needed git jq"
    called "claude update"
}

@test "eden update --help lists the three parts" {
    run "$EDEN_ROOT/bin/eden" update --help
    [ "$status" -eq 0 ]
    [[ "$output" =~ "Usage: eden update [config|packages|claude]" ]]
    [[ "$output" =~ "  config  " ]]
    [[ "$output" =~ "  packages  " ]]
    [[ "$output" =~ "  claude  " ]]
}

# Only main is applied ----------------------------------------------------------

@test "packages leaves out the Brewfiles of a gardens repo that is not on main" {
    gardens_repo
    git -C "$HOME/gardens" checkout -q -b work
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 1 ]
    [[ "$output" =~ "$HOME/gardens is on work, not main" ]]
    none 'gardens/common/Brewfile'
    called "brew bundle --upgrade --file=$TRUNK/Brewfile"
}

@test "packages bundles the Brewfiles of a gardens repo on main" {
    gardens_repo
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 0 ]
    called "brew bundle --upgrade --file=$HOME/gardens/common/Brewfile"
}

@test "config and packages leave a gardens repo with changes to tracked files alone" {
    gardens_repo
    echo 'brew "x"' >> "$HOME/gardens/common/Brewfile"
    update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "$HOME/gardens has uncommitted changes" ]]
    none '^eden-graft'
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 1 ]
    none 'gardens/common/Brewfile'
}

@test "packages refuses a trunk with uncommitted changes" {
    echo 'brew "x"' >> "$TRUNK/Brewfile"
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 1 ]
    [[ "$output" =~ "uncommitted changes" ]]
    none '^brew bundle'
}

@test "a branch written as \$EDEN_ROOT/... still has its Brewfile bundled" {
    local src="$BATS_TEST_TMPDIR/trunk-src"
    mkdir -p "$src/branches/work"
    echo 'brew "tree"' > "$src/branches/work/Brewfile"
    git -C "$src" add -A && git -C "$src" commit -q -m branch
    git -C "$src" push -q "$BATS_TEST_TMPDIR/trunk.git" main
    git -C "$TRUNK" pull -q --ff-only
    echo '$EDEN_ROOT/branches/work' > "$XDG_CONFIG_HOME/eden/branches"
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 0 ]
    called "brew bundle --upgrade --file=$TRUNK/branches/work/Brewfile"
}

@test "bare eden update runs packages and claude from the trunk config just pulled" {
    local src="$BATS_TEST_TMPDIR/trunk-src"
    sed -i.bak "s/pacman.txt's packages are installed/pacman.txt done, new code/" "$src/bin/eden-update"
    rm -f "$src/bin/eden-update.bak"
    git -C "$src" commit -q -am "feat: new words"
    git -C "$src" push -q "$BATS_TEST_TMPDIR/trunk.git" main
    update
    [ "$status" -eq 0 ]
    [[ "$output" =~ "pacman.txt done, new code" ]]
}

@test "a file git does not track in the gardens repo stops config and packages; an ignored one does not" {
    gardens_repo
    mkdir -p "$HOME/gardens/common/.local/bin"
    printf '#!/bin/sh\n' > "$HOME/gardens/common/.local/bin/agent-tool"
    update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "$HOME/gardens has uncommitted changes" ]]
    none '^eden-graft'
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 1 ]
    none 'gardens/common/Brewfile'
    echo 'common/.local/bin/agent-tool' > "$HOME/gardens/.git/info/exclude"
    : > "$CALLS"
    update config
    [ "$status" -eq 0 ]
    called "eden-graft --skip brew"
}

@test "config reads the trunk's libraries after pulling them" {
    gardens_repo
    local src="$BATS_TEST_TMPDIR/trunk-src"
    sed -i.bak 's/is up to date/is current, new lib/' "$src/lib/repo.sh"
    rm -f "$src/lib/repo.sh.bak"
    git -C "$src" commit -q -am "feat: new words"
    git -C "$src" push -q "$BATS_TEST_TMPDIR/trunk.git" main
    update config
    [ "$status" -eq 0 ]
    [[ "$output" =~ "$HOME/gardens is current, new lib" ]]
}

# A release v0.1.0 from before the parts, with main past it: its eden
# update knows flags only, its eden graft knows no --skip, and its
# gardens pull has no main-only check.
old_release() {
    local src="$BATS_TEST_TMPDIR/trunk-src"
    mkdir -p "$BATS_TEST_TMPDIR/new"
    cp "$src/bin/eden-update" "$src/bin/eden-graft" "$src/lib/repo.sh" "$BATS_TEST_TMPDIR/new/"
    cat > "$src/bin/eden-update" <<'OLD'
#!/bin/bash
for arg in "$@"; do
    case "$arg" in --*|v[0-9]*) ;; *) echo "Unknown arg: $arg" >&2; exit 1 ;; esac
done
OLD
    cat > "$src/bin/eden-graft" <<'OLD'
#!/bin/bash
echo "eden-graft $*" >> "$CALLS"
[[ "${1:-}" == -* ]] && { echo "Unknown flag: $1" >&2; exit 1; }
exit 0
OLD
    printf '%s\n' 'eden_branches_repo_pull() { echo "old pull"; return 0; }' > "$src/lib/repo.sh"
    git -C "$src" commit -q -am "an old release"
    git -C "$src" tag v0.1.0
    cp "$BATS_TEST_TMPDIR/new/eden-update" "$BATS_TEST_TMPDIR/new/eden-graft" "$src/bin/"
    cp "$BATS_TEST_TMPDIR/new/repo.sh" "$src/lib/"
    git -C "$src" commit -q -am "the parts"
    git -C "$src" push -q --tags "$BATS_TEST_TMPDIR/trunk.git" main
}

@test "pinning a release from before the parts still runs every part, its graft without --skip" {
    gardens_repo
    old_release
    update v0.1.0
    [ "$status" -eq 0 ]
    [ "$(git -C "$TRUNK" describe --tags --exact-match HEAD)" = v0.1.0 ]
    called "eden-graft "
    called "yay -S --needed git jq"
    called "claude update"
}

@test "pinning a release from before the parts still applies only main of the gardens" {
    gardens_repo
    git -C "$HOME/gardens" checkout -q -b work
    old_release
    update v0.1.0
    [ "$status" -eq 1 ]
    [[ "$output" =~ "$HOME/gardens is on work, not main" ]]
    [[ "$output" =~ "eden update: failed: config"$ ]]
    none '^eden-graft'
    called "claude update"
}

@test "a move to an older ref says so, without counting new commits" {
    local src="$BATS_TEST_TMPDIR/trunk-src"
    git -C "$src" tag v0.1.0
    git -C "$src" commit -q --allow-empty -m later
    git -C "$src" push -q --tags "$BATS_TEST_TMPDIR/trunk.git" main
    update config
    [ "$status" -eq 0 ]
    echo v0.1.0 > "$XDG_CONFIG_HOME/eden/track"
    update config
    [ "$status" -eq 0 ]
    [[ "$output" =~ "Trunk: "[0-9a-f]+" → "[0-9a-f]+" (now at v0.1.0)" ]]
    [[ ! "$output" =~ "0 new commit(s)" ]]
}

@test "a failing config inside eden update: the other parts still run" {
    echo dirt > "$TRUNK/dirt"
    update
    [ "$status" -eq 1 ]
    called "claude update"
    [[ "$output" =~ "eden update: failed: config packages" ]]
}

@test "a gardens repo whose remote cannot be reached is not reported up to date, nor grafted" {
    gardens_repo
    mv "$BATS_TEST_TMPDIR/gardens.git" "$BATS_TEST_TMPDIR/gone.git"
    update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "Could not fetch $HOME/gardens" ]]
    none '^eden-graft'
}

@test "config refuses a trunk main with commits its remote lacks, and does not graft" {
    git -C "$TRUNK" commit -q --allow-empty -m unpushed
    update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "The trunk has 1 local commit(s) on main that are not on its remote" ]]
    none '^eden-graft'
}

@test "packages refuses a trunk that is not at its track" {
    git -C "$TRUNK" checkout -q -b work
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 1 ]
    [[ "$output" =~ "The trunk is on work, not main" ]]
    none '^brew bundle'
    git -C "$TRUNK" checkout -q main
    git -C "$TRUNK" commit -q --allow-empty -m unpushed
    update packages
    [ "$status" -eq 1 ]
    none '^yay'
}

@test "track latest with no release tags follows main, as --check says" {
    echo latest > "$XDG_CONFIG_HOME/eden/track"
    trunk_commit "feat: more"
    update config
    [ "$status" -eq 0 ]
    [ "$(git -C "$TRUNK" rev-parse HEAD)" = "$(git -C "$BATS_TEST_TMPDIR/trunk.git" rev-parse main)" ]
    update packages
    [ "$status" -eq 0 ]
    git -C "$TRUNK" checkout -q -b work
    update config
    [ "$status" -eq 1 ]
    [ "$(git -C "$TRUNK" branch --show-current)" = work ]
}

@test "--main moves a trunk on a release tag to main" {
    local src="$BATS_TEST_TMPDIR/trunk-src"
    git -C "$src" tag v0.1.0
    git -C "$src" push -q --tags "$BATS_TEST_TMPDIR/trunk.git" main
    trunk_commit "feat: more"
    git -C "$TRUNK" fetch -q --tags
    git -C "$TRUNK" checkout -q v0.1.0
    echo latest > "$XDG_CONFIG_HOME/eden/track"
    update --main
    [ "$status" -eq 0 ]
    [ "$(git -C "$TRUNK" branch --show-current)" = main ]
    [ "$(git -C "$TRUNK" rev-parse HEAD)" = "$(git -C "$BATS_TEST_TMPDIR/trunk.git" rev-parse main)" ]
    [ "$(cat "$XDG_CONFIG_HOME/eden/track")" = main ]
}

@test "packages refuses a trunk at another tag than the one pinned" {
    local src="$BATS_TEST_TMPDIR/trunk-src"
    git -C "$src" tag v0.1.0
    git -C "$src" commit -q --allow-empty -m later
    git -C "$src" tag v0.2.0
    git -C "$src" push -q --tags "$BATS_TEST_TMPDIR/trunk.git" main
    git -C "$TRUNK" fetch -q --tags
    git -C "$TRUNK" checkout -q v0.2.0
    echo v0.1.0 > "$XDG_CONFIG_HOME/eden/track"
    update packages
    [ "$status" -eq 1 ]
    [[ "$output" =~ "The trunk is at v0.2.0, not v0.1.0, its track" ]]
    git -C "$src" commit -q --allow-empty -m untagged
    git -C "$src" push -q "$BATS_TEST_TMPDIR/trunk.git" main
    git -C "$TRUNK" checkout -q main
    git -C "$TRUNK" pull -q --ff-only
    update packages
    [ "$status" -eq 1 ]
    [[ "$output" =~ "The trunk is at no release tag" ]]
}

@test "config leaves a trunk on a working branch where it is" {
    git -C "$TRUNK" checkout -q -b work
    update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "The trunk is on work, not main, its track" ]]
    [ "$(git -C "$TRUNK" branch --show-current)" = work ]
    none '^stow'
}

@test "a trunk whose remote cannot be fetched is refused" {
    mv "$BATS_TEST_TMPDIR/trunk.git" "$BATS_TEST_TMPDIR/gone.git"
    update packages
    [ "$status" -eq 1 ]
    [[ "$output" =~ "Could not fetch the trunk" ]]
}

@test "a main with no upstream is not main as its remote has it" {
    gardens_repo
    git -C "$HOME/gardens" branch -q --unset-upstream
    git -C "$HOME/gardens" commit -q --allow-empty -m unpushed
    EDEN_PLATFORM=mac update packages
    [ "$status" -eq 1 ]
    [[ "$output" =~ "$HOME/gardens has no upstream for main" ]]
    none 'gardens/common/Brewfile'
    git -C "$TRUNK" branch -q --unset-upstream
    update packages
    [ "$status" -eq 1 ]
    [[ "$output" =~ "The trunk has no upstream for main" ]]
}

@test "config leaves a trunk on a detached commit that is no release where it is" {
    git -C "$TRUNK" checkout -q --detach
    git -C "$TRUNK" commit -q --allow-empty -m "local work"
    local work
    work="$(git -C "$TRUNK" rev-parse HEAD)"
    update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "The trunk is on a detached HEAD at no release tag, not main, its track" ]]
    [ "$(git -C "$TRUNK" rev-parse HEAD)" = "$work" ]
    none '^stow'
}

@test "config names a trunk main without upstream itself" {
    git -C "$TRUNK" branch -q --unset-upstream
    update config
    [ "$status" -eq 1 ]
    [[ "$output" =~ "The trunk has no upstream for main" ]]
    none '^stow'
}
