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

# Upstream's CDN drops connections often enough that a single curl is a coin
# flip: `core-latest.tar.gz` died on `TLS connect error: unexpected eof` and
# took the whole CNB image build with it. Retry with a spreading pause, and
# bound each attempt by a timeout and by curl's own speed floor so a stalled
# socket cannot hang the layer until the pipeline's own limit.
RETRY_DELAY=3

# fetch URL [OUTPUT] — 4 attempts, 20s connect timeout, abort under 1KB/s for 30s.
fetch() {
  _url=$1
  _out=${2:-}
  _attempt=1
  while :; do
    if curl -fsSL --connect-timeout 20 --speed-limit 1024 --speed-time 30 \
      --retry 3 --retry-delay 2 --retry-all-errors \
      ${_out:+-o "${_out}"} "${_url}"; then
      return 0
    fi
    if [ "${_attempt}" -ge 4 ]; then
      echo "error: ${_url} did not download after ${_attempt} attempts" >&2
      return 1
    fi
    echo "retrying ${_url} in $((_attempt * RETRY_DELAY))s (attempt $((_attempt + 1))/4)" >&2
    sleep $((_attempt * RETRY_DELAY))
    _attempt=$((_attempt + 1))
  done
}

echo "installing MoonBit from ${CLI} (expected build: ${PINNED})"
INSTALLER="$(mktemp)"
trap 'rm -f "${INSTALLER}"' EXIT INT TERM
# Fetch once and run the file rather than `curl | bash`: with a pipe a retry
# cannot work (the stream is written straight into bash), and a truncated
# script would be executed as if it were the whole thing.
fetch "${CLI}/install/unix.sh" "${INSTALLER}"
# The installer is a bash script (`[[ ]]`, arrays) and its own downloads are the
# bare `curl --fail` calls we cannot retry — so retrying the installer itself is
# also what covers them.
bash "${INSTALLER}"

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
