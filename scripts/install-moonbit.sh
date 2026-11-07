#!/usr/bin/env sh
# Install the MoonBit toolchain, newest published build.
#
# There is no pinned version and no version check: this module tracks whatever
# `latest` is, so a toolchain release never stops CI. What that costs is a
# `.mbti` that is rendered by a newer compiler than the one that wrote the
# checked-in `pkg.generated.mbti` — an interface spelling that moves with the
# renderer (`Int` vs `Int32`, `#derive` placement) shows up as a diff nobody
# wrote by hand. `scripts/ci.sh`'s `info` step is therefore an idempotence
# check (render twice, compare the two runs), not a comparison against the
# committed file: the CI toolchain is a moving target, the source is not.
#
# Not `... install/unix.sh | bash -s -- <version>` either: the script builds a
# URL from the release name and a release number ends up as binaries/<n>/...,
# which the CDN answers with 403.
#
# Usage: sh scripts/install-moonbit.sh
set -eu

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

echo "installing MoonBit from ${CLI} (latest)"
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
# e.g. `moon 0.1.20261104 (940aa18 2026-11-04) ~/.moon/bin/moon`. Printed so a
# failing build can be tied to the toolchain that produced it; nothing is
# compared against it.
echo "--- moon version --all ---"
"${MOON_BIN}/moon" version --all
