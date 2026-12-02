#!/usr/bin/env bash
# Image contract: what the delivered image carries and how it is configured.
#
# The image carries whisper-server, ffmpeg, the start program, their libraries
# and dash as /bin/sh, which whisper-server needs to run ffmpeg; no other
# shell, no busybox, no perl, no package manager, no download tool and no
# model. It runs as somebody (uid 100), declares /models as volume and checks
# its own health. A missing tool is detected from outside: docker reports
# status 127 when the entrypoint does not exist.
#
# Usage: tests/image-contract.sh

set -uo pipefail
source "$(dirname "$0")/private-image.sh"
trap private_exit EXIT

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

# _run <entrypoint> <args…>: runs the image without network, prints the output, returns the status
_run() {
    local entrypoint="$1"
    shift
    docker run --rm --pull=never --network none "${CONTAINER_LABELS[@]}" --entrypoint "${entrypoint}" "${TESTED}" "$@" 2>&1
}

_absent() {
    local path="$1" name="$2" status
    shift 2
    _run "${path}" "$@" > /dev/null
    status=$?
    case "${status}" in
    127) _pass "no_${name}" ;;
    0) _fail "no_${name}" "${path} exists" ;;
    *) _fail "no_${name}" "docker run ended with status ${status}, so the absence of ${path} was not shown" ;;
    esac
}

# _shell <name> <script>: the script, run by /bin/sh of the image, ends with status 0
_shell() {
    local name="$1" output
    if output=$(_run /bin/sh -c "$2"); then
        _pass "${name}"
    else
        _fail "${name}" "status $?: ${output}"
    fi
}

_inspect() {
    docker image inspect --format "$1" "${TESTED}"
}

echo "==> Image contract"

private_image mwaeckerlin/whisper || { echo "FAIL  the image mwaeckerlin/whisper cannot be built"; exit 1; }

_absent /bin/bash bash -c :
_absent /bin/busybox busybox ls /
_absent /usr/bin/perl perl -e 1
_absent /sbin/apk apk --version
_absent /usr/bin/curl curl --version
_absent /usr/bin/wget wget --version

# /bin/sh is a shell without tools: it runs, and ls is not found
_shell "sh_runs" "exit 0"
OUTPUT=$(_run /bin/sh -c "ls /")
STATUS=$?
if [[ ${STATUS} -eq 127 && "${OUTPUT}" == *"not found"* ]]; then
    _pass "sh_has_no_tools"
else
    _fail "sh_has_no_tools" "ls / ended with status ${STATUS}: ${OUTPUT}"
fi

if _run /usr/bin/ffmpeg -hide_banner -version > /dev/null; then
    _pass "ffmpeg_runs"
else
    _fail "ffmpeg_runs" "ffmpeg -version failed"
fi

_shell "no_model_in_image" 'for f in /models/* /models/.[!.]*; do [ -e "$f" ] && { echo "$f"; exit 1; }; done; exit 0'
_shell "cpu_backends_for_several_processors" 'n=0; for f in /usr/lib/ggml/libggml-cpu-*.so; do [ -f "$f" ] && n=$((n + 1)); done; echo "$n backends"; [ "$n" -ge 2 ]'
_shell "models_writable_by_user" ': > /models/.probe'
_shell "tmp_writable_by_user" ': > /tmp/.probe'

UID_OF_PROCESS=$(_run /bin/sh -c 'while read -r key value rest; do [ "$key" = Uid: ] && echo "$value"; done < /proc/self/status')
if [[ "${UID_OF_PROCESS}" == "100" ]]; then
    _pass "runs_as_uid_100"
else
    _fail "runs_as_uid_100" "uid '${UID_OF_PROCESS}'"
fi

USER_OF_IMAGE=$(_inspect '{{.Config.User}}')
if [[ "${USER_OF_IMAGE}" == "somebody" ]]; then
    _pass "user_somebody"
else
    _fail "user_somebody" "Config.User '${USER_OF_IMAGE}'"
fi

if [[ "$(_inspect '{{json .Config.Volumes}}')" == '{"/models":{}}' ]]; then
    _pass "volume_models"
else
    _fail "volume_models" "$(_inspect '{{json .Config.Volumes}}')"
fi

if [[ "$(_inspect '{{json .Config.ExposedPorts}}')" == '{"8080/tcp":{}}' ]]; then
    _pass "exposes_8080"
else
    _fail "exposes_8080" "$(_inspect '{{json .Config.ExposedPorts}}')"
fi

if [[ "$(_inspect '{{json .Config.Healthcheck.Test}}')" == '["CMD","/usr/bin/init","--healthcheck"]' ]]; then
    _pass "healthcheck_in_image"
else
    _fail "healthcheck_in_image" "$(_inspect '{{json .Config.Healthcheck}}')"
fi

ENV=$(_inspect '{{range .Config.Env}}{{println .}}{{end}}')
for expected in \
    "WHISPER_MODEL=ggml-small-q5_1.bin" \
    "WHISPER_MODEL_URL=https://huggingface.co/ggerganov/whisper.cpp/resolve/main" \
    "WHISPER_MODEL_DOWNLOAD=yes" \
    "WHISPER_MODEL_RETRY_DELAYS=10 60 300" \
    "WHISPER_LANGUAGE=auto" \
    "WHISPER_THREADS="; do
    if grep -qxF "${expected}" <<< "${ENV}"; then
        _pass "default_${expected%%=*}"
    else
        _fail "default_${expected%%=*}" "expected ${expected}"
    fi
done

container_errors

echo ""
echo "==> Image contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
