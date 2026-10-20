#!/usr/bin/env sh
# Shared CI entry point for the chroma-client module.
#
# GitHub Actions (.github/workflows/ci.yml) and CNB (.cnb.yml) both call this
# script so the checks stay identical on every platform. It assumes `moon` is
# already on PATH: GitHub installs it in the workflow, CNB bakes it into
# .cnb/Dockerfile.
#
# The tests that need a real Chroma server live in a separate script
# (scripts/integration.sh), because they need Docker and a published image.
# `moon test` below still covers them: they skip when CHROMA_ENDPOINT is
# unset, which is the case here.
#
# Usage: sh scripts/ci.sh [step ...]
#   steps: update fmt check info test coverage gate build
#   (default: every step, in order)
set -eu

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "${ROOT_DIR}"

TARGET="native"

ALL_STEPS="update fmt check info test coverage gate build"
if [ "$#" -gt 0 ]; then
  STEPS="$*"
else
  STEPS="${ALL_STEPS}"
fi

log() {
  echo ""
  echo "==> $1"
}

has_step() {
  for step in ${STEPS}; do
    [ "${step}" = "$1" ] && return 0
  done
  return 1
}

if has_step update; then
  log "moon version"
  moon version --all
  log "moon update"
  moon update
fi

if has_step fmt; then
  log "moon fmt --check"
  moon fmt --check
fi

if has_step check; then
  log "moon check --target ${TARGET} --deny-warn"
  moon check --target "${TARGET}" --deny-warn
fi

if has_step info; then
  log "moon info"
  moon info
  # `moon info` rewrites the checked-in .mbti interfaces, so a .mbti that is not
  # under version control never shows up as a diff. The repo keeps only those;
  # anything else generated here is neither asserted nor left behind.
  log "build/release/build_interface_files"
  if [ -d build/release/build_interface_files ]; then
    find build/release/build_interface_files -name '*.mbti' -type f -delete
  fi
  # Never compare the whole worktree: what is checked is the interfaces, and a
  # `git status` here also reports whatever else the runner happens to have
  # touched. --untracked-files=no keeps build output (cobertura.xml, _build/)
  # out of it, and the path list keeps it to the files `moon info` owns.
  log "git status --porcelain"
  git status --porcelain --untracked-files=no -- '*.mbti' > .mbti-drift.txt
  if [ -s .mbti-drift.txt ]; then
    echo "the generated .mbti files are stale; run \`moon info\` and commit them:"
    cat .mbti-drift.txt
    echo "--- what this toolchain wrote ---"
    # Which lines differ, not just that they do: the two toolchains seen so far
    # (0.1.20261012 and 0.1.20261016) print the builtin integer type under
    # different names, so a diff here is either a stale file or a renderer
    # mismatch, and the diff is what tells them apart.
    git --no-pager diff -- '*.mbti'
    rm -f .mbti-drift.txt
    exit 1
  fi
  rm -f .mbti-drift.txt
fi

if has_step test; then
  log "moon test --target ${TARGET} --deny-warn --enable-coverage"
  moon test --target "${TARGET}" --deny-warn --enable-coverage
fi

if has_step coverage; then
  log "moon coverage report -f summary"
  moon coverage report -f summary
  # `-f caret` rather than plain `moon coverage analyze`: the default report
  # re-parses every source file with the bundled parser, which lags the
  # compiler and rejects files the toolchain itself accepts (long `///|`
  # blocks and annotations in this repo trip it, for one). The caret report
  # prints the same uncovered lines without parsing anything, so the step
  # reports coverage instead of failing on a parser version mismatch.
  log "moon coverage report -f caret"
  moon coverage report -f caret
  log "moon coverage report -f cobertura"
  # The cobertura report is what the gate below parses, and it doubles as the
  # artifact a reviewer can open when the summary is not enough.
  moon coverage report -f cobertura
fi

if has_step gate; then
  log "sh scripts/coverage_gate.sh"
  sh scripts/coverage_gate.sh
fi

if has_step build; then
  log "moon build --target ${TARGET}"
  moon build --target "${TARGET}"
  log "moon build --target ${TARGET} --release"
  moon build --target "${TARGET}" --release
fi

# Keep the worktree clean for whoever runs this script locally. The gate runs
# before this, so the report exists for exactly as long as it is needed.
rm -f cobertura.xml

log "CI passed"
