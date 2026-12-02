#!/usr/bin/env bash
# Docs contract: the feature and test registers stay consistent.
#
# FEATURES.md numbers every end-user feature (`- **F<n> — ...`), TESTS.md
# maps every test to the feature number it covers (`- **F<n>** ...`). This
# guard fails when:
#   1. a feature number is defined more than once in FEATURES.md,
#   2. a feature has no test entry in TESTS.md (untested feature),
#   3. TESTS.md references a feature number that does not exist.
#
# Usage: tests/docs-contract.sh

set -uo pipefail
cd "$(dirname "$(dirname "$(realpath "$0")")")"

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

echo "==> Docs contract: feature/test registers"

for f in FEATURES.md TESTS.md; do
    if [[ -f "$f" ]]; then
        _pass "${f}_exists"
    else
        _fail "${f}_exists" "file missing"
    fi
done

if [[ -f FEATURES.md && -f TESTS.md ]]; then
    DEFINED=$(grep -oE '^- \*\*F[0-9]+' FEATURES.md | grep -oE 'F[0-9]+')
    REFERENCED=$(grep -oE '^- \*\*F[0-9]+' TESTS.md | grep -oE 'F[0-9]+' | sort -u)

    DUPES=$(echo "${DEFINED}" | sort | uniq -d | tr '\n' ' ')
    if [[ -n "${DUPES// /}" ]]; then
        _fail "unique_feature_numbers" "defined more than once: ${DUPES}"
    else
        _pass "unique_feature_numbers"
    fi

    UNTESTED=""
    for n in ${DEFINED}; do
        echo "${REFERENCED}" | grep -qx "${n}" || UNTESTED="${UNTESTED} ${n}"
    done
    if [[ -n "${UNTESTED}" ]]; then
        _fail "every_feature_tested" "no test entry for:${UNTESTED}"
    else
        _pass "every_feature_tested"
    fi

    UNDEFINED=""
    for n in ${REFERENCED}; do
        echo "${DEFINED}" | grep -qx "${n}" || UNDEFINED="${UNDEFINED} ${n}"
    done
    if [[ -n "${UNDEFINED}" ]]; then
        _fail "no_dangling_references" "TESTS.md references unknown:${UNDEFINED}"
    else
        _pass "no_dangling_references"
    fi
fi

# every SECURITY-WORKAROUND of the Dockerfile names a review date, which has not
# passed, and the README registers it
REVIEW=$(grep -A 12 'SECURITY-WORKAROUND' Dockerfile | grep -oE 'Review by [0-9]{4}-[0-9]{2}-[0-9]{2}' | grep -oE '[0-9-]{10}')
if [[ -z "${REVIEW}" ]]; then
    _fail "security_workaround_review_date" "a SECURITY-WORKAROUND of the Dockerfile names no review date"
elif [[ "$(date +%F)" > "${REVIEW}" ]]; then
    _fail "security_workaround_review_date" "the review date ${REVIEW} has passed: check whether whisper-server still needs the patch, then set a new date"
else
    _pass "security_workaround_review_date"
fi
if grep -q 'SECURITY-WORKAROUND' README.md; then
    _pass "security_workaround_registered"
else
    _fail "security_workaround_registered" "README.md does not register the SECURITY-WORKAROUND of the Dockerfile"
fi

echo ""
echo "==> Docs contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
