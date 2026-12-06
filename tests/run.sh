#!/usr/bin/env bash
# Run every test. Exit non-zero if anything fails.
set -u
ROOT=$(dirname "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")")
cd "$ROOT" || exit 1

pass=0
fail=0
skipped=0
failed=()

for t in tests/test_*.sh; do
    [ -e "$t" ] || continue
    echo "--- $t"
    if bash "$t"; then pass=$((pass + 1)); else fail=$((fail + 1)); failed+=("$t"); fi
done

if ls tests/test_*.py >/dev/null 2>&1; then
    echo "--- tests/test_*.py"
    if python3 -I -m unittest discover -v -s tests -p 'test_*.py'; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1)); failed+=("python tests")
    fi
fi

# Lint shell scripts with shellcheck
if command -v shellcheck >/dev/null 2>&1; then
    files=()
    for f in bin/*; do
        [ -f "$f" ] || continue
        if head -n 1 "$f" | grep -Eq '^#!.*(bash|/sh)'; then files+=("$f"); fi
    done
    for f in lib/*.sh install.sh uninstall.sh tests/*.sh; do
        [ -f "$f" ] && files+=("$f")
    done
    echo "--- shellcheck (${#files[@]} files)"
    if shellcheck -x --source-path=SCRIPTDIR "${files[@]}"; then pass=$((pass + 1)); else fail=$((fail + 1)); failed+=(shellcheck); fi
else
    echo "--- shellcheck not installed: skipped"
    skipped=$((skipped + 1))
fi

echo
echo "Summary: $pass passed, $fail failed, $skipped skipped"
if [ "$fail" -gt 0 ]; then
    printf 'Failed: %s\n' "${failed[*]}"
    exit 1
fi
