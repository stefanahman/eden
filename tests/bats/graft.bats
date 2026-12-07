#!/usr/bin/env bats
# `eden graft` reports failure and passes --force to grafters.

setup() {
    EDEN_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    export EDEN_ROOT
    export HOME="$BATS_TEST_TMPDIR/home"
    export XDG_STATE_HOME="$HOME/.local/state"
    export XDG_CONFIG_HOME="$HOME/.config"
    mkdir -p "$XDG_CONFIG_HOME/eden"
    : > "$XDG_CONFIG_HOME/eden/branches"

    # The runner looks in ~/.eden/libexec/grafters first.
    GRAFTERS="$HOME/.eden/libexec/grafters"
    mkdir -p "$GRAFTERS"
    MARKS="$BATS_TEST_TMPDIR/marks"
    mkdir -p "$MARKS"
    export MARKS
}

# fake_grafter <name> <exit status>
fake_grafter() {
    cat > "$GRAFTERS/graft-$1" <<EOF
#!/bin/bash
[[ "\${1:-}" == "--api-version" ]] && { echo 1; exit 0; }
echo "force=\${EDEN_GRAFT_FORCE:-}" > "\$MARKS/$1"
exit $2
EOF
    chmod +x "$GRAFTERS/graft-$1"
}

@test "a failing grafter fails the run, names it, and the rest still run" {
    fake_grafter a 0
    fake_grafter b 3
    fake_grafter c 0
    run "$EDEN_ROOT/bin/eden-graft"
    [ "$status" -eq 1 ]
    [[ "$output" =~ "Failed: graft-b" ]]
    [ -f "$MARKS/a" ] && [ -f "$MARKS/c" ]
}

@test "a run where every grafter succeeds exits 0" {
    fake_grafter a 0
    fake_grafter c 0
    run "$EDEN_ROOT/bin/eden-graft"
    [ "$status" -eq 0 ]
    [[ "$output" =~ "Graft complete" ]]
}

@test "--force reaches every grafter" {
    fake_grafter a 0
    fake_grafter c 0
    run "$EDEN_ROOT/bin/eden-graft" --force
    [ "$status" -eq 0 ]
    [ "$(cat "$MARKS/a")" = "force=true" ]
    [ "$(cat "$MARKS/c")" = "force=true" ]
}

@test "--force works with a single grafter, before or after its name" {
    fake_grafter a 0
    run "$EDEN_ROOT/bin/eden-graft" a --force
    [ "$status" -eq 0 ]
    [ "$(cat "$MARKS/a")" = "force=true" ]
    rm "$MARKS/a"
    run "$EDEN_ROOT/bin/eden-graft" --force a
    [ "$status" -eq 0 ]
    [ "$(cat "$MARKS/a")" = "force=true" ]
}

@test "without --force grafters see no force" {
    fake_grafter a 0
    run "$EDEN_ROOT/bin/eden-graft"
    [ "$status" -eq 0 ]
    [ "$(cat "$MARKS/a")" = "force=" ]
}

@test "unknown flags are still rejected" {
    fake_grafter a 0
    run "$EDEN_ROOT/bin/eden-graft" --bogus
    [ "$status" -eq 1 ]
    [[ "$output" =~ "Unknown flag" ]]
}

@test "a grafter without an --api-version handler runs once, as API 1" {
    # The contract makes the handler optional. Probing such a grafter by
    # running it with --api-version runs its whole body — and its output
    # then read as the version it declares.
    cat > "$GRAFTERS/graft-plain" <<EOF2
#!/bin/bash
echo run >> "$MARKS/plain"
echo "planting things"
EOF2
    chmod +x "$GRAFTERS/graft-plain"
    run "$EDEN_ROOT/bin/eden-graft"
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$MARKS/plain" | tr -d ' ')" = "1" ]
    [[ ! "$output" =~ "declares API" ]]
}

@test "a silent grafter without the handler is not run a second time to ask" {
    cat > "$GRAFTERS/graft-quiet" <<EOF2
#!/bin/bash
echo run >> "$MARKS/quiet"
EOF2
    chmod +x "$GRAFTERS/graft-quiet"
    run "$EDEN_ROOT/bin/eden-graft"
    [ "$status" -eq 0 ]
    [ "$(wc -l < "$MARKS/quiet" | tr -d ' ')" = "1" ]
}

@test "--skip leaves the named grafter out of a full run, and says so" {
    fake_grafter a 0
    fake_grafter brew 0
    fake_grafter c 0
    run "$EDEN_ROOT/bin/eden-graft" --skip brew
    [ "$status" -eq 0 ]
    [[ "$output" =~ "Skipping: graft-brew" ]]
    [ -f "$MARKS/a" ] && [ -f "$MARKS/c" ]
    [ ! -f "$MARKS/brew" ]
}

@test "--skip needs a name and goes only with a full run" {
    fake_grafter a 0
    run "$EDEN_ROOT/bin/eden-graft" --skip
    [ "$status" -eq 1 ]
    [[ "$output" =~ "--skip needs a grafter name" ]]
    run "$EDEN_ROOT/bin/eden-graft" a --skip a
    [ "$status" -eq 1 ]
    [ ! -f "$MARKS/a" ]
}

@test "--skip refuses a grafter it does not know, and runs none" {
    fake_grafter a 0
    fake_grafter brew 0
    for name in bew graft-brew; do
        run "$EDEN_ROOT/bin/eden-graft" --skip "$name"
        [ "$status" -eq 1 ]
        [[ "$output" =~ "Unknown grafter for --skip: $name" ]]
        [ ! -f "$MARKS/a" ] && [ ! -f "$MARKS/brew" ]
    done
}

@test "--skip goes with --list" {
    fake_grafter a 0
    run "$EDEN_ROOT/bin/eden-graft" --skip a --list
    [ "$status" -eq 0 ]
    [[ "$output" =~ "Available grafters" ]]
}
