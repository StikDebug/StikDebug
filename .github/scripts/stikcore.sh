#!/bin/bash
set -euo pipefail

path=${1:-Dependencies/StikJIT}
if [[ $# == 0 ]]; then
    repo=https://github.com/StikDebug/StikJIT.git
    if [[ "$GITHUB_REF_TYPE" == branch && -n "${CANDIDATE:-}" ]]; then
        [[ "$CANDIDATE" =~ ^[0-9a-f]{40}$ ]]
        tag=candidate
        revision=$CANDIDATE
    else
        tag=$(git ls-remote --tags --refs --sort=-v:refname "$repo" |
            awk -F/ '$3 ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ && !found { print $3; found=1 }')
        test -n "$tag" || { echo "No stable StikJIT tags found" >&2; exit 1; }
        revision="refs/tags/$tag"
    fi

    git init -q "$path"
    git -C "$path" fetch --depth=1 "$repo" "$revision"
    git -C "$path" checkout --detach FETCH_HEAD
    echo "$tag $(git -C "$path" rev-parse HEAD)" | tee StikCore-revision.txt >> "$GITHUB_STEP_SUMMARY"
fi

if [[ ! -f "$path/Package.swift" || ! -d "$path/StikCore" ]]; then
    echo "The selected StikJIT checkout does not contain the StikCore package." >&2
    exit 1
fi
python3 - "$path" <<'PYTHON'
import json
import os
import re
import sys
from pathlib import Path

project = Path("StikDebug.xcodeproj")
spec = project / "project.xcproj"
path = os.path.relpath(sys.argv[1])
source, count = re.subn(
    r'    \{\s*"kind": "remote",\s*"repository": "https://github.com/StikDebug/StikJIT\.git",.*?\n    \},',
    lambda _: '    { "kind": "local", "path": ' + json.dumps(path) + ' },',
    spec.read_text(), flags=re.S)
if count != 1:
    sys.exit("Expected one StikJIT dependency")
lock = project / "project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
if lock.exists():
    data = json.loads(lock.read_text())
    pins = [pin for pin in data["pins"] if pin["identity"].lower() != "stikjit"]
    if len(pins) != len(data["pins"]):
        data["pins"] = pins
        lock.write_text(json.dumps(data, indent=2) + "\n")
spec.write_text(source)
PYTHON
