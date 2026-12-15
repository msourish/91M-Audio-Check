#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/91M-test.XXXXXXXX")
trap '/bin/rm -rf -- "$work"' EXIT
/usr/bin/python3 -IB -m unittest discover -s tests -p 'test_*.py'
/usr/bin/swiftc -swift-version 5 -O -target "$(/usr/bin/uname -m)-apple-macosx13.0" \
    -module-cache-path "$work/Modules" Meter.swift tests/test_meter.swift -o "$work/test-meter"
"$work/test-meter"
if [[ ! -f build/91M-Audio-Check.zip ]]; then
    print -u2 'Run /bin/zsh build.zsh first to create the app archive.'
    exit 1
fi
/usr/bin/python3 -IB -u tests/test_package.py
