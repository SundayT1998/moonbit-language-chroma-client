#!/usr/bin/env sh
# Install the MoonBit toolchain and check it is the build scripts/moon-version.sh
# names.
#
# Not `... install/unix.sh | bash -s -- <version>`: the script takes a release
# name (`latest`, `nightly`) and builds a URL from it, so a release number ends
# up as binaries/0.1.20261016/... which the CDN answers with 403. That 403 is
# what broke the .cnb image build, not the mirror.
#
# So install `latest`, then compare. When the CDN serves the pinned build this
# is the same thing; when it moves, this fails with the version that arrived
# instead of letting a different .mbti renderer reach the checks in
# scripts/ci.sh.
#
# Usage: sh scripts/install-moonbit.sh
set -eu

# The CNB image build copies this script and `moon-version.sh` into `/opt` (the
# `by` lists in `.cnb.yml`), and a local run starts from `scripts/` — so the
# pinned build is always the file *next to* this one. A missing file means a
# broken checkout, not a path to guess.
HERE="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
if [ ! -f "${HERE}/moon-version.sh" ]; then
  echo "error: ${HERE}/moon-version.sh is missing" >&2
  exit 1
fi
PINNED="$(sh "${HERE}/moon-version.sh")"
CLI="${MOONBIT_CLI:-https://cli.moonbitlang.cn}"

echo "installing MoonBit from ${CLI} (expected build: ${PINNED})"
curl -fsSL "${CLI}/install/unix.sh" | bash

# The installer only appends `~/.moon/bin` to the login shells' rc files, never
# to the running process, so `moon` is reached by absolute path instead of by
# name: a Dockerfile `RUN`, a `sh install-moonbit.sh` from a bare shell, and a
# developer's own terminal all then run the same command, whichever of them
# happens to have the directory on PATH. Same location as the installer's own
# `$moon_home`, so `MOON_HOME` moves both together.
MOON_BIN="${MOON_HOME:-$HOME/.moon}/bin"
if [ ! -x "${MOON_BIN}/moon" ]; then
  echo "error: the installer did not put moon in ${MOON_BIN}" >&2
  exit 1
fi

# `moon version --all` prints the release, the moonc build and the runtimes,
# e.g. `moon 0.1.20261016 (1af328f 2026-10-16) ~/.moon/bin/moon`. The release
# is what decides how .mbti is rendered.
echo "--- moon version --all ---"
"${MOON_BIN}/moon" version --all
if ! "${MOON_BIN}/moon" version --all 2>/dev/null | grep -q " ${PINNED} "; then
  echo "error: installed MoonBit is not the build ${PINNED}." >&2
  echo "If the new build is wanted, update scripts/moon-version.sh and commit the" >&2
  echo "regenerated pkg.generated.mbti with it; otherwise the interface diff" >&2
  echo "scripts/ci.sh prints comes from another renderer." >&2
  exit 1
fi
