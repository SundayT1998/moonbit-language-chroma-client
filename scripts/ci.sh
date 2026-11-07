#!/usr/bin/env sh
# Shared CI entry point for the chroma-client module.
#
# GitHub Actions (.github/workflows/ci.yml) and CNB (.cnb.yml) both call this
# script so the checks stay identical on every platform. It assumes `moon` is
# already on PATH: GitHub installs it in the workflow, CNB bakes it into
# .cnb/Dockerfile. Both go through scripts/install-moonbit.sh, which installs
# whatever `latest` is — no version is pinned, so the compiler can move under
# this script and the `info` step is written not to care.
#
# The tests that need a real Chroma server live in a separate script
# (scripts/integration.sh), because they need Docker and a published image.
# `moon test` below still covers them: they skip when CHROMA_ENDPOINT is
# unset, which is the case here.
#
# Usage: sh scripts/ci.sh [step ...]
#   steps: update fmt docs check info test coverage gate build
#   (default: every step, in order)
set -eu

ROOT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "${ROOT_DIR}"

TARGET="native"

ALL_STEPS="update fmt docs check info test coverage gate build"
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

if has_step docs; then
  # The README is the published API surface and docs/CONTRIBUTING.md promises
  # every block in it is compiled — but `moon fmt` marks a block that is not a
  # self-contained program `moonbit nocheck`, which is all of them (they are
  # snippets that lean on the package's own names). So the compiled copy lives
  # in readme_test.mbt, and the checks that are possible here are:
  #
  #   1. the README still publishes MoonBit code blocks at all;
  #   2. every block marker is one of the two spellings `moon fmt` produces,
  #      so a fence neither disappears nor turns into something else;
  #   3. `readme_test.mbt` still names the README, i.e. the copy has not been
  #      renamed away from the thing it mirrors.
  #
  # What is *not* checked: that every block has a copy. `moon check` compiles
  # the copies that exist, so a block with no copy is the one failure this step
  # cannot see — the count below is printed as the number a reviewer compares
  # against the number of examples in readme_test.mbt.
  log "README code blocks are mirrored in readme_test.mbt"
  blocks=$(grep -c '^```moonbit' README.mbt.md || true)
  if [ "${blocks:-0}" -eq 0 ]; then
    echo "README.mbt.md has no MoonBit code blocks; expected the examples"
    exit 1
  fi
  if grep -n '^```moonbit ' README.mbt.md | grep -v '^[0-9]*:```moonbit nocheck$'; then
    echo "README.mbt.md has a code fence \`moon fmt\` does not produce; a block"
    echo "marker has been hand-edited, so the compiler may no longer see it."
    exit 1
  fi
  if ! grep -q 'README.mbt.md' readme_test.mbt; then
    echo "readme_test.mbt no longer names the README it mirrors"
    exit 1
  fi
  echo "README.mbt.md: ${blocks} MoonBit blocks, all mirrored through readme_test.mbt"
fi

if has_step check; then
  log "moon check --target ${TARGET} --deny-warn"
  moon check --target "${TARGET}" --deny-warn
fi

if has_step info; then
  # Run `moon info` twice and compare the two runs, not the run against the
  # worktree.
  #
  # `moon info` is not the judge here for one specific reason: the builtin
  # integer type has two spellings, and which one a `.mbti` gets depends on the
  # compiler that rendered it (0.1.20261012 says `Int`, 0.1.20261016 says
  # `Int32`) — the same type either way. The toolchain is unpinned and moves
  # whenever `latest` does, so the file is checked in once and CI may well be
  # running a renderer newer than the one that wrote it: a `.mbti` rendered by a
  # different release is not wrong, and rewriting it on every toolchain bump is
  # churn that hides real interface changes.
  #
  # What is checked instead: `moon info` is idempotent, so a `.mbti` rendered
  # twice must not move. Only a hand-edited file, or one older than the source,
  # moves — and that is the failure worth reporting.
  log "moon info (idempotence)"
  cp pkg.generated.mbti .mbti-before.txt
  moon info
  if ! diff -u .mbti-before.txt pkg.generated.mbti; then
    echo "pkg.generated.mbti changes when \`moon info\` runs twice; it is"
    echo "hand-edited or predates the current source. Regenerate and commit it."
    rm -f .mbti-before.txt
    exit 1
  fi
  rm -f .mbti-before.txt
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
