#!/usr/bin/env bash
# Process-level tests for `.githooks/pre-commit` and `.githooks/commit-msg`, run against throwaway
# git repositories in temporary directories with fake `mix`, `cargo`, `shellcheck`, and `date`
# binaries on `PATH` so no real toolchain or network is touched.
#
#   .githooks/hooks_test.sh            runs every test
#   .githooks/hooks_test.sh <name>…    runs the named tests
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failures=0

fail() {
    echo "    $*" >&2
    exit 1
}

# Creates a throwaway git repository at `$repo` with an initial commit and fake `mix`, `cargo`, and
# `shellcheck` executables on `$fakebin` that log every invocation to `$calls_log`.
setup_repo() {
    repo="$work/repo-$name"
    fakebin="$work/fakebin-$name"
    calls_log="$work/calls-$name.log"
    mkdir -p "$repo" "$fakebin"
    : >"$calls_log"

    git -C "$repo" init -q
    git -C "$repo" config user.name "Test User"
    git -C "$repo" config user.email "test@example.com"
    echo "init" >"$repo/init.txt"
    git -C "$repo" add init.txt
    git -C "$repo" commit -q -m "🎉 Initial commit"

    make_fake_tool mix 0
    make_fake_tool cargo 0
    make_fake_tool shellcheck 0
}

# Writes a fake `date` executable into `$fakebin` that returns the given nanosecond timestamps
# on successive calls, so tests can exercise elapsed-time formatting and the 4s budget warning
# without sleeping.
make_fake_date() {
    local start_ns=$1 end_ns=$2
    local counter="$work/date-count-$name"
    echo 0 >"$counter"
    cat >"$fakebin/date" <<EOF
#!/usr/bin/env bash
n=\$(cat "$counter")
echo \$((n + 1)) >"$counter"
if [[ \$n -eq 0 ]]; then
    echo "$start_ns"
else
    echo "$end_ns"
fi
EOF
    chmod 755 "$fakebin/date"
}

# Writes a fake executable into `$fakebin` that logs its name and arguments and exits with `rc`.
make_fake_tool() {
    local tool=$1 rc=${2:-0}
    cat >"$fakebin/$tool" <<EOF
#!/usr/bin/env bash
if [[ "$tool" == "shellcheck" && "\${1:-}" == "--version" ]]; then
    echo "ShellCheck - shell script analysis tool"
    exit $rc
fi
printf '%s %s\n' "$tool" "\$*" >>"$calls_log"
exit $rc
EOF
    chmod 755 "$fakebin/$tool"
}

capture() {
    set +e
    output=$("$@" 2>&1)
    status=$?
    set -e
}

in_repo() {
    local custom_path=$1
    shift
    (cd "$repo" && PATH="$custom_path" "$@")
}

run_pre_commit() {
    capture in_repo "$fakebin:$PATH" "$root/.githooks/pre-commit"
}

run_check_file_tokens() {
    capture in_repo "$fakebin:$PATH" "$root/.githooks/check_file_tokens.sh" "$@"
}

write_text_bytes() {
    local dest=$1 count=$2
    dd if=/dev/zero bs="$count" count=1 2>/dev/null | tr '\0' 'a' >"$dest"
}

run_commit_msg() {
    local message=$1
    local msg_file="$work/commit-msg-$name"
    printf '%s\n' "$message" >"$msg_file"
    capture "$root/.githooks/commit-msg" "$msg_file"
}

test_pre_commit_skips_all_checks_for_unrelated_files() {
    setup_repo
    echo "docs" >"$repo/README.md"
    git -C "$repo" add README.md

    run_pre_commit

    [[ $status -eq 0 ]] || fail "expected exit 0, got $status: $output"
    [[ ! -s $calls_log ]] || fail "expected no tool calls, got: $(cat "$calls_log")"
}

test_pre_commit_runs_mix_precommit_and_reports_elapsed_time_for_backend_changes() {
    setup_repo
    mkdir -p "$repo/backend/lib"
    echo "defmodule A, do: nil" >"$repo/backend/lib/a.ex"
    git -C "$repo" add backend/lib/a.ex
    make_fake_date 1000000000000 1001850000000

    run_pre_commit

    [[ $status -eq 0 ]] || fail "expected exit 0, got $status: $output"
    [[ $(cat "$calls_log") == "mix precommit" ]] || fail "unexpected calls: $(cat "$calls_log")"
    [[ $output == *"1.85s"* ]] || fail "expected elapsed time 1.85s in output, got: $output"
    [[ $output != *"warning:"* ]] || fail "unexpected budget warning under 4s: $output"
}

test_pre_commit_warns_without_failing_when_mix_precommit_exceeds_four_seconds() {
    setup_repo
    mkdir -p "$repo/backend/lib"
    echo "defmodule A, do: nil" >"$repo/backend/lib/a.ex"
    git -C "$repo" add backend/lib/a.ex
    make_fake_date 1000000000000 1004500000000

    run_pre_commit

    [[ $status -eq 0 ]] || fail "expected exit 0 despite budget warning, got $status: $output"
    [[ $output == *"4.50s"* ]] || fail "expected elapsed time 4.50s in output, got: $output"
    [[ $output == *"warning:"* && $output == *"4s"* ]] || fail "expected 4s budget warning, got: $output"
}

test_pre_commit_fails_when_mix_precommit_fails() {
    setup_repo
    mkdir -p "$repo/backend/lib"
    echo "defmodule A, do: nil" >"$repo/backend/lib/a.ex"
    git -C "$repo" add backend/lib/a.ex
    make_fake_tool mix 1

    run_pre_commit

    [[ $status -ne 0 ]] || fail "expected non-zero exit when mix precommit fails"
}

test_pre_commit_runs_cargo_fmt_only_for_rust_changes() {
    setup_repo
    mkdir -p "$repo/crates/akshually/src"
    echo "fn main() {}" >"$repo/crates/akshually/src/main.rs"
    git -C "$repo" add crates/akshually/src/main.rs

    run_pre_commit

    [[ $status -eq 0 ]] || fail "expected exit 0, got $status: $output"
    [[ $(cat "$calls_log") == "cargo fmt --all --check" ]] || fail "unexpected calls: $(cat "$calls_log")"
}

test_pre_commit_fails_when_cargo_fmt_fails() {
    setup_repo
    echo '[workspace]' >"$repo/Cargo.toml"
    git -C "$repo" add Cargo.toml
    make_fake_tool cargo 1

    run_pre_commit

    [[ $status -ne 0 ]] || fail "expected non-zero exit when cargo fmt fails"
}

test_pre_commit_runs_shellcheck_on_staged_shell_scripts_only() {
    setup_repo
    printf '#!/usr/bin/env bash\necho ok\n' >"$repo/install.sh"
    mkdir -p "$repo/.githooks"
    printf '#!/usr/bin/env bash\necho hook\n' >"$repo/.githooks/pre-commit"
    git -C "$repo" add install.sh .githooks/pre-commit

    run_pre_commit

    [[ $status -eq 0 ]] || fail "expected exit 0, got $status: $output"
    [[ $(cat "$calls_log") == "shellcheck .githooks/pre-commit install.sh" ]] || fail "unexpected calls: $(cat "$calls_log")"
}

test_pre_commit_fails_when_shellcheck_fails() {
    setup_repo
    printf '#!/usr/bin/env bash\necho bad\n' >"$repo/script.sh"
    git -C "$repo" add script.sh
    cat >"$fakebin/shellcheck" <<'EOF'
#!/usr/bin/env bash
if [[ ${1:-} == "--version" ]]; then
    echo "ShellCheck - shell script analysis tool"
    exit 0
fi
exit 1
EOF
    chmod 755 "$fakebin/shellcheck"

    run_pre_commit

    [[ $status -ne 0 ]] || fail "expected non-zero exit when shellcheck fails"
}

test_pre_commit_warns_and_skips_when_shellcheck_is_missing() {
    setup_repo
    printf '#!/usr/bin/env bash\necho ok\n' >"$repo/script.sh"
    git -C "$repo" add script.sh

    # Build a minimal PATH without `shellcheck`, even on CI runners that preinstall it in /usr/bin.
    local clean_bin="$work/clean-bin-$name"
    mkdir -p "$clean_bin"
    local cmd
    for cmd in bash git date env; do
        ln -sf "$(command -v "$cmd")" "$clean_bin/$cmd"
    done

    capture in_repo "$clean_bin" "$root/.githooks/pre-commit"

    [[ $status -eq 0 ]] || fail "expected exit 0 when shellcheck missing, got $status: $output"
    [[ $output == *"warning:"* && $output == *"shellcheck"* ]] || fail "expected shellcheck warning, got: $output"
}

test_pre_commit_warns_and_skips_when_shellcheck_shim_is_unconfigured() {
    setup_repo
    printf '#!/usr/bin/env bash\necho ok\n' >"$repo/script.sh"
    git -C "$repo" add script.sh
    cat >"$fakebin/shellcheck" <<'EOF'
#!/usr/bin/env bash
echo "mise ERROR No version is set for shim: shellcheck." >&2
exit 1
EOF
    chmod 755 "$fakebin/shellcheck"

    run_pre_commit

    [[ $status -eq 0 ]] || fail "expected exit 0 when shellcheck shim fails, got $status: $output"
    [[ $output == *"warning:"* && $output == *"shellcheck"* ]] || fail "expected shellcheck warning, got: $output"
}

test_pre_commit_skips_deleted_shell_scripts() {
    setup_repo
    printf '#!/usr/bin/env bash\necho old\n' >"$repo/old.sh"
    git -C "$repo" add old.sh
    git -C "$repo" commit -q -m "✨ Add old script"
    git -C "$repo" rm -q old.sh

    run_pre_commit

    [[ $status -eq 0 ]] || fail "expected exit 0 for deleted script, got $status: $output"
    [[ ! -s $calls_log ]] || fail "expected no shellcheck call for deleted script, got: $(cat "$calls_log")"
}

test_pre_commit_handles_non_ascii_staged_paths() {
    setup_repo
    git -C "$repo" config core.quotepath true
    mkdir -p "$repo/backend/lib" "$repo/scripts"
    echo "defmodule Cafe, do: nil" >"$repo/backend/lib/café.ex"
    printf '#!/usr/bin/env bash\necho ok\n' >"$repo/scripts/résumé.sh"
    git -C "$repo" add "backend/lib/café.ex" "scripts/résumé.sh"

    run_pre_commit

    [[ $status -eq 0 ]] || fail "expected exit 0 for non-ASCII paths, got $status: $output"
    grep -Fxq "mix precommit" "$calls_log" || fail "expected mix precommit call, got: $(cat "$calls_log")"
    grep -Fxq "shellcheck scripts/résumé.sh" "$calls_log" || fail "expected shellcheck call for scripts/résumé.sh, got: $(cat "$calls_log")"
}

test_pre_commit_ignores_non_script_files_in_githooks() {
    setup_repo
    mkdir -p "$repo/.githooks"
    echo "notes" >"$repo/.githooks/README.md"
    git -C "$repo" add .githooks/README.md

    run_pre_commit

    [[ $status -eq 0 ]] || fail "expected exit 0 for non-script file in .githooks, got $status: $output"
    [[ ! -s $calls_log ]] || fail "expected no tool calls for .githooks/README.md, got: $(cat "$calls_log")"
}

test_commit_msg_accepts_official_gitmoji_with_and_without_issue_suffix() {
    local msg
    for msg in \
        "🐛 Fix race condition (#229)" \
        "✨ Add tracked git hooks" \
        "♻️ Refactor helper with variation selector (#42)" \
        "♻ Refactor helper without variation selector" \
        "🧑‍💻 Improve developer experience (#223)"; do
        run_commit_msg "$msg"
        [[ $status -eq 0 ]] || fail "expected valid message '$msg' to pass, got $status: $output"
    done
}

test_commit_msg_rejects_invalid_subjects() {
    local msg
    for msg in \
        "Fix bug without gitmoji" \
        ":bug: Shortcode instead of emoji (#229)" \
        "🍕 Non-gitmoji emoji (#229)" \
        "🐛Missing space after gitmoji" \
        "🐛 " \
        "🐛" \
        "🐛  Double space after gitmoji" \
        ""; do
        run_commit_msg "$msg"
        [[ $status -ne 0 ]] || fail "expected invalid message '$msg' to fail"
    done
}

test_commit_msg_bypasses_merge_revert_and_autosquash_prefixes() {
    local msg
    for msg in \
        "Merge branch 'main' into feature" \
        "Revert \"✨ Add tracked git hooks\"" \
        "fixup! ✨ Add tracked git hooks" \
        "squash! ✨ Add tracked git hooks" \
        "amend! ✨ Add tracked git hooks"; do
        run_commit_msg "$msg"
        [[ $status -eq 0 ]] || fail "expected bypass message '$msg' to pass, got $status: $output"
    done
}

test_git_commit_invokes_both_hooks_via_core_hooks_path() {
    setup_repo
    git -C "$repo" config core.hooksPath "$root/.githooks"
    echo "docs" >"$repo/README.md"
    git -C "$repo" add README.md

    capture in_repo "$fakebin:$PATH" git commit -m "Missing gitmoji"
    [[ $status -ne 0 ]] || fail "expected git commit with invalid message to be rejected"

    capture in_repo "$fakebin:$PATH" git commit -m "📝 Update README (#229)"
    [[ $status -eq 0 ]] || fail "expected git commit with valid message to succeed, got $status: $output"
}

test_check_file_tokens_passes_at_limit() {
    setup_repo
    write_text_bytes "$repo/exact.txt" 20000
    git -C "$repo" add exact.txt

    run_check_file_tokens

    [[ $status -eq 0 ]] || fail "expected exit 0 for 20,000-byte file, got $status: $output"
}

test_check_file_tokens_fails_over_limit_with_guidance() {
    setup_repo
    write_text_bytes "$repo/big.txt" 20001
    git -C "$repo" add big.txt

    run_check_file_tokens

    [[ $status -ne 0 ]] || fail "expected non-zero exit for 20,001-byte file"
    [[ $output == *"big.txt"* ]] || fail "expected offending path in output, got: $output"
    [[ $output == *"5001"* ]] || fail "expected estimated token count 5001 in output, got: $output"
    [[ $output == *"20001"* ]] || fail "expected byte size 20001 in output, got: $output"
    [[ $output == *"5000"* ]] || fail "expected 5000 token limit in output, got: $output"
    [[ $output == *"responsibility"* || $output == *"concern"* ]] || fail "expected splitting guidance in output, got: $output"
}

test_pre_commit_fails_when_staged_file_exceeds_token_limit() {
    setup_repo
    write_text_bytes "$repo/README.md" 20001
    git -C "$repo" add README.md

    run_pre_commit

    [[ $status -ne 0 ]] || fail "expected pre-commit to fail for oversized README.md"
    [[ $output == *"README.md"* ]] || fail "expected README.md in output, got: $output"
    [[ $output == *"5001"* ]] || fail "expected estimated token count in output, got: $output"
    [[ ! -s $calls_log ]] || fail "expected no tool calls before token check failure, got: $(cat "$calls_log")"
}

test_check_file_tokens_reports_all_oversized_files() {
    setup_repo
    write_text_bytes "$repo/first.txt" 20004
    write_text_bytes "$repo/second.txt" 24000
    git -C "$repo" add first.txt second.txt

    run_check_file_tokens

    [[ $status -ne 0 ]] || fail "expected non-zero exit when multiple files exceed limit"
    [[ $output == *"first.txt"* && $output == *"5001"* ]] || fail "expected first.txt (~5001 tokens) in output, got: $output"
    [[ $output == *"second.txt"* && $output == *"6000"* ]] || fail "expected second.txt (~6000 tokens) in output, got: $output"
}

test_check_file_tokens_checks_staged_index_not_working_tree() {
    setup_repo
    write_text_bytes "$repo/small_staged.txt" 100
    git -C "$repo" add small_staged.txt
    write_text_bytes "$repo/small_staged.txt" 25000

    run_check_file_tokens

    [[ $status -eq 0 ]] || fail "expected exit 0 when only unstaged edits exceed limit, got $status: $output"

    write_text_bytes "$repo/big_staged.txt" 25000
    git -C "$repo" add big_staged.txt
    write_text_bytes "$repo/big_staged.txt" 100

    run_check_file_tokens

    [[ $status -ne 0 ]] || fail "expected failure when staged index exceeds limit even if working tree is small"
    [[ $output == *"big_staged.txt"* ]] || fail "expected big_staged.txt in output, got: $output"
}

test_check_file_tokens_skips_binary_files() {
    setup_repo
    dd if=/dev/zero bs=25000 count=1 2>/dev/null >"$repo/image.bin"
    git -C "$repo" add image.bin

    run_check_file_tokens

    [[ $status -eq 0 ]] || fail "expected exit 0 for oversized binary file, got $status: $output"
}

test_check_file_tokens_skips_excluded_files() {
    setup_repo
    mkdir -p "$repo/backend" "$repo/design"
    write_text_bytes "$repo/Cargo.lock" 25000
    write_text_bytes "$repo/backend/mix.lock" 25000
    write_text_bytes "$repo/design/design.figcraft" 25000
    write_text_bytes "$repo/design/figcraft.connect.json" 25000
    git -C "$repo" add Cargo.lock backend/mix.lock design/design.figcraft design/figcraft.connect.json

    run_check_file_tokens

    [[ $status -eq 0 ]] || fail "expected exit 0 for excluded files over limit, got $status: $output"
}

test_check_file_tokens_skips_deleted_files() {
    setup_repo
    write_text_bytes "$repo/oversized.txt" 25000
    git -C "$repo" add oversized.txt
    git -C "$repo" commit -q -m "✨ Add oversized file"
    git -C "$repo" rm -q oversized.txt

    run_check_file_tokens

    [[ $status -eq 0 ]] || fail "expected exit 0 for deleted oversized file, got $status: $output"
}

test_check_file_tokens_handles_non_ascii_paths_with_quotepath() {
    setup_repo
    git -C "$repo" config core.quotepath true
    mkdir -p "$repo/docs"
    write_text_bytes "$repo/docs/café.md" 20001
    git -C "$repo" add "docs/café.md"

    run_check_file_tokens

    [[ $status -ne 0 ]] || fail "expected failure for oversized non-ASCII path"
    [[ $output == *"docs/café.md"* ]] || fail "expected docs/café.md in output, got: $output"
}

test_check_file_tokens_rejects_unknown_flag() {
    setup_repo

    run_check_file_tokens --bogus

    [[ $status -ne 0 ]] || fail "expected non-zero exit for unknown flag"
    [[ $output == *"usage:"* && $output == *"--all"* ]] || fail "expected usage message mentioning --all, got: $output"
}

test_check_file_tokens_all_fails_on_oversized_tracked_file() {
    setup_repo
    write_text_bytes "$repo/big.txt" 20001
    git -C "$repo" add big.txt
    git -C "$repo" commit -q -m "✨ Add oversized file"

    run_check_file_tokens --all

    [[ $status -ne 0 ]] || fail "expected non-zero exit for committed 20,001-byte file in --all mode"
    [[ $output == *"big.txt"* ]] || fail "expected big.txt in output, got: $output"
    [[ $output == *"5001"* ]] || fail "expected estimated token count 5001 in output, got: $output"
    [[ $output == *"20001"* ]] || fail "expected byte size 20001 in output, got: $output"
    [[ $output == *"5000"* ]] || fail "expected 5000 token limit in output, got: $output"
    [[ $output == *"responsibility"* || $output == *"concern"* ]] || fail "expected splitting guidance in output, got: $output"
}

test_check_file_tokens_all_passes_when_tracked_files_within_limit() {
    setup_repo
    write_text_bytes "$repo/exact.txt" 20000
    git -C "$repo" add exact.txt
    git -C "$repo" commit -q -m "✨ Add exact-limit file"
    # Untracked oversized files are not part of the repository and must not fail `--all`.
    write_text_bytes "$repo/untracked_big.txt" 25000

    run_check_file_tokens --all

    [[ $status -eq 0 ]] || fail "expected exit 0 when all tracked files are within limit, got $status: $output"
}

test_check_file_tokens_all_skips_excluded_files() {
    setup_repo
    mkdir -p "$repo/backend" "$repo/design"
    write_text_bytes "$repo/Cargo.lock" 25000
    write_text_bytes "$repo/backend/mix.lock" 25000
    write_text_bytes "$repo/design/design.figcraft" 25000
    write_text_bytes "$repo/design/figcraft.connect.json" 25000
    git -C "$repo" add Cargo.lock backend/mix.lock design/design.figcraft design/figcraft.connect.json
    git -C "$repo" commit -q -m "✨ Add excluded oversized files"

    run_check_file_tokens --all

    [[ $status -eq 0 ]] || fail "expected exit 0 for committed excluded files over limit, got $status: $output"
}

test_check_file_tokens_all_skips_binary_files() {
    setup_repo
    dd if=/dev/zero bs=25000 count=1 2>/dev/null >"$repo/image.bin"
    git -C "$repo" add image.bin
    git -C "$repo" commit -q -m "✨ Add oversized binary file"

    run_check_file_tokens --all

    [[ $status -eq 0 ]] || fail "expected exit 0 for committed oversized binary file, got $status: $output"
}

# Plain arrays and `read` only: macOS ships bash 3.2, which has no `mapfile`.
if [[ $# -gt 0 ]]; then
    tests=("$@")
else
    tests=()
    while read -r name; do tests+=("$name"); done < <(declare -F | awk '$3 ~ /^test_/ { sub(/^test_/, "", $3); print $3 }')
fi
for name in "${tests[@]}"; do
    if ("test_$name"); then
        echo "ok   $name"
    else
        echo "FAIL $name"
        failures=$((failures + 1))
    fi
done
[[ $failures -eq 0 ]] || { echo "$failures failed" >&2; exit 1; }
