#!/usr/bin/env sh
# The MoonBit build this module is developed and tested against.
#
# "latest" is what the installer accepts: install/unix.sh resolves
# `latest` / `nightly` and 403s on anything else, so a release number cannot be
# passed to it. What is pinned here is the build CI is expected to get, which
# scripts/install-moonbit.sh verifies after installing — a different build would
# render pkg.generated.mbti differently (`moon info` prints the builtin integer
# type as `Int` on 0.1.20261012 and as `Int32` on 0.1.20261016).
#
# Bumped 0.1.20261016 -> 0.1.20261028 when `latest` moved: the installer only
# serves `latest`/`nightly`, so a stale pin stops CI instead of testing it, and
# the check below then fails the image build rather than quietly running a newer
# compiler. Nothing in pkg.generated.mbti moved across the bump.
#
# Listed in .cnb.yml's `by` so the CNB image build can COPY it.
#
# To bump it: change the build here, run `sh scripts/install-moonbit.sh`, then
# `moon info && moon fmt` and commit pkg.generated.mbti together with the bump.
echo 0.1.20261028
