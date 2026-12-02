#!/usr/bin/env bash
# Config validation: every malformed WHISPER_* value stops the container with
# "invalid <VARIABLE>" before anything is downloaded or started, and every
# valid value passes. The containers run without network; a valid
# configuration with WHISPER_MODEL_DOWNLOAD=no then stops at the missing model,
# which shows that the validation passed.
#
# Usage: tests/config-validation.sh

set -uo pipefail
source "$(dirname "$0")/private-image.sh"
trap private_exit EXIT

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

# _start <env arguments…>: starts the image without network, prints the output, returns the status
_start() {
    local args=() pair
    for pair in "$@"; do
        args+=(-e "${pair}")
    done
    docker run --rm --pull=never --network none "${CONTAINER_LABELS[@]}" "${args[@]}" "${TESTED}" 2>&1
}

# _reject <name> <variable> <value>
_reject() {
    local name="$1" variable="$2" value="$3" output status
    output=$(_start "${variable}=${value}")
    status=$?
    if [[ ${status} -eq 1 && "${output}" == *"invalid ${variable}"* && "${output}" != *"downloading"* ]]; then
        _pass "${name}"
    else
        _fail "${name}" "status ${status}: ${output}"
    fi
}

# _accept <name> <env arguments…>: the values pass, and the start stops at the missing model
_accept() {
    local name="$1" output status
    shift
    output=$(_start WHISPER_MODEL_DOWNLOAD=no "$@")
    status=$?
    if [[ ${status} -eq 1 && "${output}" == *"is not in /models"* && "${output}" != *"invalid"* ]]; then
        _pass "${name}"
    else
        _fail "${name}" "status ${status}: ${output}"
    fi
}

echo "==> Config validation"

private_image mwaeckerlin/whisper || { echo "FAIL  the image mwaeckerlin/whisper cannot be built"; exit 1; }

_reject reject_model_path WHISPER_MODEL "../etc/passwd.bin"
_reject reject_model_subdirectory WHISPER_MODEL "sub/ggml-base.bin"
_reject reject_model_hidden WHISPER_MODEL ".ggml-base.bin"
_reject reject_model_without_bin WHISPER_MODEL "ggml-base"
_reject reject_model_empty WHISPER_MODEL ""
_reject reject_model_line_break WHISPER_MODEL $'ggml-base.bin\n--public'
_reject reject_url_http WHISPER_MODEL_URL "http://huggingface.co/ggerganov/whisper.cpp/resolve/main"
_reject reject_url_file WHISPER_MODEL_URL "file:///etc"
_reject reject_url_space WHISPER_MODEL_URL "https://example.org/a b"
_reject reject_url_trailing_slash WHISPER_MODEL_URL "https://example.org/models/"
_reject reject_url_user_information WHISPER_MODEL_URL "https://user:secret@mirror.example.org/whisper"
_reject reject_url_without_host WHISPER_MODEL_URL "https:///whisper"
_reject reject_url_port_without_host WHISPER_MODEL_URL "https://:443/whisper"
_reject reject_url_query WHISPER_MODEL_URL "https://example.org/models?revision=main"
_reject reject_url_fragment WHISPER_MODEL_URL "https://example.org/models#main"
_reject reject_url_empty WHISPER_MODEL_URL ""
_reject reject_url_short WHISPER_MODEL_URL "ftp://"
_reject reject_download_unknown WHISPER_MODEL_DOWNLOAD "maybe"
_reject reject_retry_delays_comma WHISPER_MODEL_RETRY_DELAYS "10,60"
_reject reject_retry_delays_negative WHISPER_MODEL_RETRY_DELAYS "-1"
_reject reject_retry_delays_too_long WHISPER_MODEL_RETRY_DELAYS "86401"
_reject reject_language_long WHISPER_LANGUAGE "german"
_reject reject_language_unknown WHISPER_LANGUAGE "zz"
_reject reject_language_upper WHISPER_LANGUAGE "DE"
_reject reject_language_injection WHISPER_LANGUAGE "de --public"
_reject reject_threads_zero WHISPER_THREADS "0"
_reject reject_threads_text WHISPER_THREADS "four"
_reject reject_threads_too_many WHISPER_THREADS "1025"

_accept accept_defaults
_accept accept_explicit_values WHISPER_MODEL=ggml-base-q5_1.bin WHISPER_MODEL_URL=https://mirror.example.org/whisper WHISPER_LANGUAGE=de WHISPER_THREADS=8
_accept accept_threads_maximum WHISPER_THREADS=1024 WHISPER_LANGUAGE=yue
_accept accept_retry_delays WHISPER_MODEL_RETRY_DELAYS="0 5 86400"
_accept accept_retry_delays_empty WHISPER_MODEL_RETRY_DELAYS=

# a file in /models that is no ggml model stops the start and stays where it is
OUTPUT=$(docker run --rm --pull=never --network none "${CONTAINER_LABELS[@]}" -e WHISPER_MODEL=ggml-fake.bin \
    --entrypoint /bin/sh "${TESTED}" -c 'printf "<html>" > /models/ggml-fake.bin; /usr/bin/init; echo "status $?"; [ -f /models/ggml-fake.bin ] && echo kept' 2>&1)
if [[ "${OUTPUT}" == *"is no ggml model of whisper.cpp"* && "${OUTPUT}" == *"status 1"* && "${OUTPUT}" == *"kept"* ]]; then
    _pass "reject_file_that_is_no_model"
else
    _fail "reject_file_that_is_no_model" "${OUTPUT}"
fi

container_errors

echo ""
echo "==> Config validation results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
