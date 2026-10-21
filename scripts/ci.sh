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
  # Snapshot the generated interface, run `moon info`, and keep only what the
  # run itself moved.
  #
  # Not `git status` over the whole worktree: uncommitted edits are normal in
  # a local run, an editor buffer does not make a `.mbti` stale, and reporting
  # them as stale sends the reader hunting in the wrong file. Comparing the
  # file before and after isolates the one thing this step cares about, and
  # `moon fmt` already owns formatting.
  cp pkg.generated.mbti .mbti-before.txt
  moon info
  if ! diff -u .mbti-before.txt pkg.generated.mbti > .mbti-drift.txt; then
    echo "the generated .mbti file is stale; run \`moon info\` and commit it:"
    cat .mbti-drift.txt
    rm -f .mbti-before.txt .mbti-drift.txt
    exit 1
  fi
  rm -f .mbti-before.txt .mbti-drift.txt
fi

if has_step test; then
  log "moon test --target ${TARGET} --deny-warn --enable-coverage"
  moon test --target "${TARGET}" --deny-warn --enable-coverage
fi

if has_step coverage; then
  log "moon coverage report -f summary"
  moon coverage report -f summary
  log "moon coverage analyze"
  moon coverage analyze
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
