#!/usr/bin/env bash
# Fails if any staged text file exceeds the estimated token limit, using staged index blobs so
# partial staging is measured accurately without external tools beyond `git`.
set -euo pipefail

# Keep source, test, and documentation files small enough for humans and coding agents to read and
# edit without losing context.
MAX_TOKENS=5000
# Rough ~4 bytes per token approximation avoids slow or non-portable tokenisers in pre-commit.
BYTES_PER_TOKEN=4
MAX_BYTES=$((MAX_TOKENS * BYTES_PER_TOKEN))

repo_root=$(git rev-parse --show-toplevel)

is_excluded() {
    case "$1" in
        Cargo.lock | */Cargo.lock | mix.lock | */mix.lock | design/design.figcraft | design/figcraft.connect.json)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

offending=()

while IFS= read -r -d '' entry; do
    [[ -n $entry ]] || continue
    added=${entry%%$'\t'*}
    rest=${entry#*$'\t'}
    deleted=${rest%%$'\t'*}
    path=${rest#*$'\t'}

    # Git reports `-` for both counts when it treats a file as binary.
    if [[ $added == "-" && $deleted == "-" ]]; then
        continue
    fi

    if is_excluded "$path"; then
        continue
    fi

    bytes=$(git -C "$repo_root" cat-file -s ":$path" 2>/dev/null) || continue
    if [[ $bytes -gt $MAX_BYTES ]]; then
        estimated_tokens=$(((bytes + BYTES_PER_TOKEN - 1) / BYTES_PER_TOKEN))
        offending+=("  - $path (~$estimated_tokens tokens, $bytes bytes)")
    fi
done < <(git -C "$repo_root" diff --cached --numstat -z --no-renames --diff-filter=ACMR)

if [[ ${#offending[@]} -gt 0 ]]; then
    {
        echo "pre-commit: staged file(s) exceed the $MAX_TOKENS-token limit ($MAX_BYTES bytes at $BYTES_PER_TOKEN bytes/token):"
        printf '%s\n' "${offending[@]}"
        echo
        echo "How to split large files:"
        echo "  - Split by responsibility or concern rather than arbitrarily by line count."
        echo "  - Elixir modules (backend/): group functions by concern and extract focused modules (as Ash resources split changes and validations, or LiveViews extract helper modules and function components)."
        echo "  - Rust (crates/): extract cohesive submodules (\`mod ...;\`)."
        echo "  - Tests: split test files by behaviour or feature area."
        echo "  - Documentation/Markdown: split into focused topic documents and link between them."
        echo "  - Keep public interfaces clear and avoid circular dependencies."
    } >&2
    exit 1
fi
