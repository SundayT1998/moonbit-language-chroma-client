#!/usr/bin/env sh
# The MoonBit build this module is developed and tested against.
#
# "latest" and not a release number, because that is the only thing the
# installer accepts: install/unix.sh resolves `latest` / `nightly` and 403s on
# anything else (0.1.20261016 and 0.1.20261012 were both refused), so a version
# argument cannot be passed on. What can be pinned is that the build CI installs
# is the build this file names, and `scripts/install-moonbit.sh` fails when the
# CDN serves something else.
#
# It still matters: `moon info` prints the builtin integer type as `Int` on
# 0.1.20261012 and as `Int32` on 0.1.20261016, so .mbti churn shows up whenever
# the served build moves. To bump it: change the build here, run
# `sh scripts/install-moonbit.sh`, then `moon info && moon fmt` and commit
# pkg.generated.mbti together with the change.
echo 0.1.20261016
