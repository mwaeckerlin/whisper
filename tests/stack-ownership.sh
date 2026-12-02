#!/usr/bin/env bash
# Runner contract of tests/stack.sh with a fake docker command first in PATH,
# which records every call and answers from FAKE_* variables: a stack of this
# checkout is removed with all its profiles, volumes and images; a stack with a
# foreign or missing owner, or one whose listing fails, stays; a failed cleanup
# turns a green run red and keeps the status of a red one; a held lock refuses
# a second runner. No real Docker resource is touched.
#
# Usage: tests/stack-ownership.sh

set -uo pipefail
cd "$(dirname "$(dirname "$(realpath "$0")")")"

PASS=0
FAIL=0
declare -a FAILED_NAMES
_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/bin" "${WORK}/lock"
cat > "${WORK}/bin/docker" << 'FAKE'
#!/usr/bin/env bash
echo "$*" >> "${FAKE_LOG}"
_print() { [[ -z "$1" ]] || printf '%s\n' "$1"; }
case "$1" in
ps) [[ "${FAKE_PS_STATUS:-0}" == 0 ]] || exit 1; _print "${FAKE_PS:-}" ;;
volume | network) _print "${FAKE_RESOURCES:-}" ;;
compose) exit "${FAKE_DOWN_STATUS:-0}" ;;
image)
    case "$2" in
    ls) _print "${FAKE_IMAGES:-}" ;;
    rm) exit "${FAKE_RM_STATUS:-0}" ;;
    esac
    ;;
esac
exit 0
FAKE
chmod +x "${WORK}/bin/docker"

OWNER="$(printf '%s' "$(pwd)" | sha256sum | cut -c1-8)"
PROJECT="whisper-e2e-${OWNER}"
export FAKE_LOG="${WORK}/docker.log"
export E2E_LOCK_DIR="${WORK}/lock"

# _helper <script>: runs the script after stack_use in a shell that sources
# tests/stack.sh, with the fake docker; prints its status
_helper() {
    : > "${FAKE_LOG}"
    PATH="${WORK}/bin:${PATH}" bash -c "source tests/stack.sh; stack_use whisper-e2e tests/docker-compose.yml; $1" > /dev/null 2>&1
    echo $?
}

_down_called() { grep -q -- "compose -f tests/docker-compose.yml --profile \* down --volumes --remove-orphans" "${FAKE_LOG}"; }
_image_removed() { grep -q "^image rm $1\$" "${FAKE_LOG}"; }

echo "==> Runner contract: ownership of the test stack"

STATUS="$(FAKE_PS="c1 ${OWNER}" FAKE_IMAGES="sha256:1" _helper stack_down)"
if [[ "${STATUS}" == 0 ]] && _down_called && _image_removed "mwaeckerlin/whisper:whisper-e2e-${OWNER}" \
    && _image_removed "mwaeckerlin/whisper-test-client:whisper-e2e-${OWNER}"; then
    _pass "own_stack_removed_with_every_profile_and_both_images"
else
    _fail "own_stack_removed_with_every_profile_and_both_images" "status ${STATUS}: $(cat "${FAKE_LOG}")"
fi

: > "${FAKE_LOG}"
STATUS="$(FAKE_PS="c1 ${OWNER}" FAKE_IMAGES="sha256:1" PATH="${WORK}/bin:${PATH}" \
    bash -c 'source tests/stack.sh; stack_use whisper-measure tests/docker-compose.yml; stack_down' > /dev/null 2>&1; echo $?)"
if [[ "${STATUS}" == 0 ]] && _image_removed "mwaeckerlin/whisper:whisper-measure-${OWNER}" \
    && ! grep -q "whisper-e2e" "${FAKE_LOG}"; then
    _pass "other_stack_removes_only_its_own_images"
else
    _fail "other_stack_removes_only_its_own_images" "status ${STATUS}: $(cat "${FAKE_LOG}")"
fi

for case in "foreign_container_stays:FAKE_PS=c1 0000beef" "container_without_owner_stays:FAKE_PS=c1 " \
    "failed_listing_keeps_the_stack:FAKE_PS_STATUS=1" "foreign_volume_stays:FAKE_RESOURCES=${PROJECT}_models 0000beef"; do
    name="${case%%:*}"
    setting="${case#*:}"
    STATUS="$(export "${setting%%=*}=${setting#*=}"; _helper stack_down)"
    if [[ "${STATUS}" != 0 ]] && ! _down_called && ! grep -q "^image rm" "${FAKE_LOG}"; then
        _pass "${name}"
    else
        _fail "${name}" "status ${STATUS}: $(cat "${FAKE_LOG}")"
    fi
done

STATUS="$(FAKE_PS="c1 ${OWNER}" FAKE_DOWN_STATUS=1 _helper 'trap stack_exit EXIT; exit 0')"
if [[ "${STATUS}" == 1 ]] && ! grep -q "^image rm" "${FAKE_LOG}"; then
    _pass "failed_cleanup_turns_green_run_red_and_keeps_images"
else
    _fail "failed_cleanup_turns_green_run_red_and_keeps_images" "status ${STATUS}: $(cat "${FAKE_LOG}")"
fi

STATUS="$(FAKE_PS="c1 ${OWNER}" FAKE_DOWN_STATUS=1 _helper 'trap stack_exit EXIT; exit 3')"
if [[ "${STATUS}" == 3 ]]; then
    _pass "failed_cleanup_keeps_status_of_red_run"
else
    _fail "failed_cleanup_keeps_status_of_red_run" "status ${STATUS}"
fi

STATUS="$(FAKE_PS="c1 ${OWNER}" _helper 'trap stack_exit EXIT; exit 0')"
if [[ "${STATUS}" == 0 ]] && _down_called; then
    _pass "successful_cleanup_keeps_green_run"
else
    _fail "successful_cleanup_keeps_green_run" "status ${STATUS}: $(cat "${FAKE_LOG}")"
fi

# a second runner of the same stack while the first holds the lock
exec 8> "${E2E_LOCK_DIR}/e2e-whisper-e2e.lock"
flock -n 8
STATUS="$(_helper 'exit 0')"
exec 8>&-
if [[ "${STATUS}" == 1 && ! -s "${FAKE_LOG}" ]]; then
    _pass "held_lock_refuses_second_runner"
else
    _fail "held_lock_refuses_second_runner" "status ${STATUS}: $(cat "${FAKE_LOG}")"
fi

echo ""
echo "==> Runner contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
