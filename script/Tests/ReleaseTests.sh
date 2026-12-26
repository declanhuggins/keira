#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ "$(script/release.sh 0.0.2 --print-build)" == 12 ]]
[[ "$(script/release.sh 1.0.0 --print-build)" == 10010 ]]
[[ "$(script/release.sh 0.1.0 --print-build)" == 110 ]]
[[ "$(script/release.sh 12.34.56 --print-build)" == 123466 ]]
for invalid in 00.1.0 0.0.0 1.2.3-beta v1.2.3 1.100.0 "1.2.3/foo" 1.2; do
  if script/release.sh "$invalid" --print-build 2>/dev/null; then exit 1; fi
done
printf "[]\n" | python3 script/lib/release_notes.py 999.99.99 --updates 0 > /dev/null
echo "Distribution version checks passed."
python3 script/lib/source_archive.py
python3 -m unittest script/Tests/test_source_archive.py script/Tests/test_release_notes.py script/Tests/test_mac_install.py
