#!/bin/sh
# Run the Lua integration suites without loading user configuration or maps.
set -eu
repo=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
base=$(mktemp -d)
trap 'rm -rf -- "$base"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
base=$(CDPATH='' cd -- "$base" && pwd -P)

export GLYPH_TEST_ROOT="$repo"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
# The fixtures run direct Git commands; -C does not override inherited scope.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_PREFIX GIT_NAMESPACE
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_QUARANTINE_PATH GIT_SHALLOW_FILE
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS
export XDG_STATE_HOME="$base/state" XDG_DATA_HOME="$base/data"
export XDG_CONFIG_HOME="$base/config" XDG_CACHE_HOME="$base/cache" XDG_RUNTIME_DIR="$base/runtime"
export GLYPH_FIXTURE="$base/smoke" GLYPH_PARTIAL_FIXTURE="$base/partial"
export GLYPH_LOG_FIXTURE="$base/log" GLYPH_SYNC_FIXTURE="$base/sync"
export GLYPH_STASH_FIXTURE="$base/stash" GLYPH_STATUS_FIXTURE="$base/status"
export GLYPH_SECTION_FIXTURE="$base/section"
export GLYPH_COMMIT_FIXTURE="$base/commit" GLYPH_GIT_FIXTURE="$base/git"
mkdir -p "$XDG_RUNTIME_DIR" "$GLYPH_FIXTURE" "$GLYPH_PARTIAL_FIXTURE" "$GLYPH_LOG_FIXTURE"   "$GLYPH_SYNC_FIXTURE" "$GLYPH_STASH_FIXTURE" "$GLYPH_STATUS_FIXTURE"   "$GLYPH_COMMIT_FIXTURE" "$GLYPH_GIT_FIXTURE"
mkdir -p "$GLYPH_SECTION_FIXTURE"
chmod 700 "$XDG_RUNTIME_DIR"
unset GLYPH_PACKAGED
cd "$base"
for suite in smoke partial log_navigation sync stash status_lifecycle git_regression commit_regression sections; do
  GLYPH_TEST_SUITE="$suite" "${NVIM:-nvim}" --headless -u NONE -i NONE -n \
    --cmd 'lua vim.opt.runtimepath:prepend(vim.env.GLYPH_TEST_ROOT); if vim.env.GLYPH_GODA_RTP then vim.opt.runtimepath:append(vim.env.GLYPH_GODA_RTP) end; vim.g.glyph_binary = vim.env.GLYPH_BINARY' \
    -c 'lua dofile(vim.env.GLYPH_TEST_ROOT .. "/tests/" .. vim.env.GLYPH_TEST_SUITE .. ".lua")'
done
