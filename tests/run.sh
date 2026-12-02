#!/usr/bin/env bash
# End-to-end tests of mwaeckerlin/whisper against tests/docker-compose.yml:
# download of the default model into an empty volume, transcription of spoken
# English and German over the OpenAI route, a second start without download,
# a hardened start without internet on the downloaded model, one download for
# two containers, the errors of a missing, unknown or unwritable model, the
# stop during a download and its continuation, the server process and its stop.
#
# Usage: bash tests/run.sh

set -uo pipefail

cd "$(dirname "$(dirname "$(realpath "$0")")")"
COMPOSE="tests/docker-compose.yml"

source tests/stack.sh
stack_use whisper-e2e "${COMPOSE}"
stack_down || exit 1
trap stack_exit EXIT

PASS=0
FAIL=0
declare -a FAILED_NAMES
_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

_dc() { docker compose -f "${COMPOSE}" --profile '*' "$@"; }

_container() { _dc ps -a -q "$1" 2> /dev/null; }

_logs() { _dc logs --no-color "$@" 2>&1; }

# _wait_healthy <service> <seconds>: waits until the HEALTHCHECK of the image
# reports healthy; the state is read every 5 seconds, because Docker emits no
# event a script can wait on, and the bound covers the download of the model
# on a slow line; a stopped container ends the wait at once
_wait_healthy() {
    local service="$1" bound="$2" waited=0 state=""
    while (( waited < bound )); do
        state="$(docker inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$(_container "${service}")" 2> /dev/null || true)"
        case "${state}" in
        "running healthy") return 0 ;;
        exited* | dead* | *unhealthy) echo "${service}: ${state}"; return 1 ;;
        esac
        sleep 5
        waited=$((waited + 5))
    done
    echo "${service}: not healthy after ${bound}s, state '${state}'"
    return 1
}

# _wait_log <service> <text> <seconds>: waits until the log of the service
# holds the text, read every second for the same reason
_wait_log() {
    local service="$1" text="$2" bound="$3" waited=0
    while (( waited < bound )); do
        [[ "$(_logs "${service}")" == *"${text}"* ]] && return 0
        sleep 1
        waited=$((waited + 1))
    done
    return 1
}

# _post <service> <sample> <curl arguments…>: posts a sample of the client to
# the OpenAI route of the service and prints the body
_post() {
    local service="$1" sample="$2"
    shift 2
    _dc exec -T client curl -sS --max-time 600 -F "file=@/samples/${sample}" -F model=whisper-1 "$@" \
        "http://${service}:8080/v1/audio/transcriptions"
}

# _field <name>: the field of the JSON body on stdin, read by jq of the client
_field() {
    _dc exec -T client jq -r ".$1 // empty" 2> /dev/null
}

# _words <text> <word…>: every word occurs in the text, compared in lower
# case; prints the first missing word
_words() {
    local text word
    text="$(tr '[:upper:]' '[:lower:]' <<< "$1")"
    shift
    for word in "$@"; do
        if [[ "${text}" != *"${word}"* ]]; then
            echo "${word}"
            return 1
        fi
    done
}

# _wer <reference file> <text>: the word error rate in percent, computed by the client
_wer() {
    _dc exec -T client awk -v ref="$(cat "tests/client/$1")" -v hyp="$2" -f /samples/wer.awk
}

# _transcribes <name> <service> <sample> <reference file> <word…>: the text of
# the answer holds every word
_transcribes() {
    local name="$1" service="$2" sample="$3" reference="$4" body text missing started milliseconds
    shift 4
    started=$(date +%s%N)
    body="$(_post "${service}" "${sample}")"
    milliseconds=$(( ($(date +%s%N) - started) / 1000000 ))
    text="$(_field text <<< "${body}")"
    if missing="$(_words "${text}" "$@")"; then
        _pass "${name}"
    else
        _fail "${name}" "'${missing}' missing in '${text}', body ${body}"
    fi
    echo "        ${sample}: ${milliseconds}ms, word error rate $(_wer "${reference}" "${text}")%, '${text}'"
}

# _stops <name> <service> <expected text>: a run of the service stops with
# status 1 and the text
_stops() {
    local name="$1" service="$2" expected="$3" output status
    output="$(_dc run --rm --no-deps "${service}" 2>&1)"
    status=$?
    if [[ ${status} -eq 1 && "${output}" == *"${expected}"* ]]; then
        _pass "${name}"
    else
        _fail "${name}" "status ${status}: ${output}"
    fi
}

# _no_model_file <name> <service>: the volume of the service holds no model file
_no_model_file() {
    local found
    found="$(_dc run --rm --no-deps --entrypoint /bin/sh "$2" -c 'for f in /models/*.bin; do [ -e "$f" ] && echo "$f"; done; exit 0' 2>&1)"
    if [[ -z "${found}" ]]; then
        _pass "$1"
    else
        _fail "$1" "${found}"
    fi
}

EN_WORDS=(hello test speech weather today)
DE_WORDS=(morgen test heute sonne)

echo "==> Building the images under test"
_dc build whisper client || exit 1
DEFAULTS="$(docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "${E2E_IMAGE}")"
MODEL="$(sed -n 's/^WHISPER_MODEL=//p' <<< "${DEFAULTS}")"
MODEL_URL="$(sed -n 's/^WHISPER_MODEL_URL=//p' <<< "${DEFAULTS}")/${MODEL}"

echo "==> First start on an empty volume"
_dc up -d whisper client || exit 1
if WAITED="$(_wait_healthy whisper 1200)"; then
    _pass "first_start_healthy"
else
    _fail "first_start_healthy" "${WAITED}: $(_logs --tail 20 whisper)"
fi
LOGS="$(_logs whisper)"
if [[ "${LOGS}" == *"downloading ${MODEL_URL} into /models/${MODEL}"* && "${LOGS}" == *"downloaded /models/${MODEL}"* ]]; then
    _pass "downloads_default_model_into_empty_volume"
else
    _fail "downloads_default_model_into_empty_volume" "$(_logs --tail 20 whisper)"
fi
# the progress counts the model file, not the body of the redirect in front of
# it (regression: the log showed no progress of the model file)
# a fast line skips steps, so only the last one, 100%, is certain
SIZES="$(grep -oE 'whisper: download [0-9]+% of [0-9]+ bytes' <<< "${LOGS}" | grep -oE '[0-9]+ bytes' | sort -u)"
if [[ "$(wc -l <<< "${SIZES}")" -eq 1 && "${SIZES%% *}" -gt 1000000 && "${LOGS}" == *"whisper: download 100% of ${SIZES}"* ]]; then
    _pass "download_reports_progress"
else
    _fail "download_reports_progress" "sizes '${SIZES}': $(grep 'whisper: download [0-9]*% of' <<< "${LOGS}")"
fi

echo "==> Transcription over /v1/audio/transcriptions"
_transcribes "transcribes_english_wav" whisper en.wav en.txt "${EN_WORDS[@]}"
_transcribes "transcribes_german_wav" whisper de.wav de.txt "${DE_WORDS[@]}"
_transcribes "transcribes_german_webm_opus" whisper de.webm de.txt "${DE_WORDS[@]}"

LANGUAGE="$(_post whisper de.wav -F response_format=verbose_json | _field language)"
if [[ "${LANGUAGE}" == "german" ]]; then
    _pass "detects_german"
else
    _fail "detects_german" "language '${LANGUAGE}'"
fi
LANGUAGE="$(_post whisper en.wav -F response_format=verbose_json | _field language)"
if [[ "${LANGUAGE}" == "english" ]]; then
    _pass "detects_english"
else
    _fail "detects_english" "language '${LANGUAGE}'"
fi
LANGUAGE="$(_post whisper de.wav -F response_format=verbose_json -F language=en | _field language)"
if [[ "${LANGUAGE}" == "english" ]]; then
    _pass "language_of_the_request"
else
    _fail "language_of_the_request" "language '${LANGUAGE}'"
fi

BODY="$(_post whisper en.wav -F response_format=text)"
if [[ "${BODY}" != *"{"* ]] && MISSING="$(_words "${BODY}" "${EN_WORDS[@]}")"; then
    _pass "response_format_text"
else
    _fail "response_format_text" "'${MISSING:-}' body ${BODY}"
fi
BODY="$(_post whisper en.wav -F response_format=srt)"
if [[ "${BODY}" =~ ^1[[:space:]] && "${BODY}" == *" --> "* ]]; then
    _pass "response_format_srt"
else
    _fail "response_format_srt" "body ${BODY}"
fi
BODY="$(_post whisper en.wav -F response_format=vtt)"
if [[ "${BODY}" == WEBVTT* && "${BODY}" == *" --> "* ]]; then
    _pass "response_format_vtt"
else
    _fail "response_format_vtt" "body ${BODY}"
fi

STATUS="$(_dc exec -T client curl -sS -o /dev/null -w '%{http_code}' -F model=whisper-1 http://whisper:8080/v1/audio/transcriptions)"
if [[ "${STATUS}" == "400" ]]; then
    _pass "request_without_file_refused"
else
    _fail "request_without_file_refused" "HTTP ${STATUS}"
fi

# a text file in place of audio: ffmpeg cannot convert it, the request fails
# and the server goes on answering
STATUS="$(_dc exec -T client curl -sS -o /dev/null -w '%{http_code}' -F file=@/samples/en.txt -F model=whisper-1 http://whisper:8080/v1/audio/transcriptions)"
if [[ "${STATUS}" =~ ^[45][0-9][0-9]$ ]]; then
    _pass "audio_that_is_no_audio_refused"
else
    _fail "audio_that_is_no_audio_refused" "HTTP ${STATUS}"
fi
_transcribes "answers_after_refused_audio" whisper en.wav en.txt "${EN_WORDS[@]}"
LEFT="$(_dc exec -T whisper /bin/sh -c 'for f in /tmp/* /tmp/.[!.]*; do [ -e "$f" ] && echo "$f"; done; exit 0')"
if [[ -z "${LEFT}" ]]; then
    _pass "no_upload_left_in_tmp"
else
    _fail "no_upload_left_in_tmp" "${LEFT}"
fi

echo "==> Routes beside the transcription"
STATUS="$(_dc exec -T client curl -sS -o /dev/null -w '%{http_code}' -F model=/etc/passwd http://whisper:8080/load)"
if [[ "${STATUS}" == "404" ]] && WAITED="$(_wait_healthy whisper 60)"; then
    _pass "load_route_absent"
else
    _fail "load_route_absent" "HTTP ${STATUS} ${WAITED:-}"
fi
HEADERS="$(_dc exec -T client curl -sS -o /dev/null -D - -F file=@/samples/en.wav -F model=whisper-1 -H 'Origin: https://example.org' http://whisper:8080/v1/audio/transcriptions)"
if [[ -n "${HEADERS}" && "${HEADERS,,}" != *"access-control-allow-origin"* ]]; then
    _pass "no_cross_origin_header"
else
    _fail "no_cross_origin_header" "${HEADERS}"
fi

echo "==> The server process"
PROCESS="$(_dc exec -T whisper /bin/sh -c 'read -r name < /proc/1/comm; echo "$name"; while read -r key value rest; do [ "$key" = Uid: ] && echo "$value"; done < /proc/1/status')"
if [[ "${PROCESS}" == $'whisper-server\n100' ]]; then
    _pass "server_is_pid_1_as_uid_100"
else
    _fail "server_is_pid_1_as_uid_100" "'${PROCESS}'"
fi
echo "        memory after transcription: $(docker stats --no-stream --format '{{.MemUsage}}' "$(_container whisper)")"

echo "==> Second start on the same volume"
_dc up -d --force-recreate whisper || exit 1
if WAITED="$(_wait_healthy whisper 300)"; then
    _pass "second_start_healthy"
else
    _fail "second_start_healthy" "${WAITED}: $(_logs --tail 20 whisper)"
fi
LOGS="$(_logs whisper)"
if [[ "${LOGS}" == *"using the model /models/${MODEL} ("*" bytes), no download"* && "${LOGS}" != *"downloading"* ]]; then
    _pass "second_start_without_download"
else
    _fail "second_start_without_download" "$(_logs --tail 20 whisper)"
fi

echo "==> Read-only start without internet and without capabilities on the downloaded model"
_dc up -d whisper-offline || exit 1
if WAITED="$(_wait_healthy whisper-offline 300)"; then
    _pass "offline_start_healthy"
else
    _fail "offline_start_healthy" "${WAITED}: $(_logs --tail 20 whisper-offline)"
fi
_transcribes "offline_transcribes_german_wav" whisper-offline de.wav de.txt "${DE_WORDS[@]}"
LANGUAGE="$(_post whisper-offline en.wav -F response_format=verbose_json | _field language)"
if [[ "${LANGUAGE}" == "german" ]]; then
    _pass "language_from_setting"
else
    _fail "language_from_setting" "language '${LANGUAGE}' with WHISPER_LANGUAGE=de"
fi

echo "==> Two containers on one empty volume"
_dc up -d whisper-twin-a whisper-twin-b || exit 1
WAITED_A="$(_wait_healthy whisper-twin-a 600)"
STATUS_A=$?
WAITED_B="$(_wait_healthy whisper-twin-b 600)"
STATUS_B=$?
TWINS="$(_logs whisper-twin-a whisper-twin-b)"
DOWNLOADS="$(grep -c 'downloading https' <<< "${TWINS}")"
REUSES="$(grep -c 'ggml-tiny-q5_1.bin ([0-9]* bytes), no download' <<< "${TWINS}")"
if [[ ${STATUS_A} -eq 0 && ${STATUS_B} -eq 0 && "${DOWNLOADS}" == "1" && "${REUSES}" == "1" ]]; then
    _pass "shared_volume_downloads_once"
else
    _fail "shared_volume_downloads_once" "${WAITED_A} ${WAITED_B} ${DOWNLOADS} downloads, ${REUSES} reuses: ${TWINS}"
fi
_dc stop whisper-twin-a whisper-twin-b > /dev/null 2>&1

echo "==> Errors"
_stops "unknown_model_stops_with_http_status" whisper-notfound \
    "the server answered HTTP 404; check that WHISPER_MODEL names a file of WHISPER_MODEL_URL"
_no_model_file "unknown_model_leaves_no_model_file" whisper-notfound
_stops "unwritable_volume_stops_with_uid" whisper-unwritable "the volume /models must be writable by uid 65534"
OUTPUT="$(_dc run --rm --no-deps whisper-missing 2>&1)"
STATUS=$?
if [[ ${STATUS} -eq 1 && "${OUTPUT}" == *"repeating the download in 1 seconds, attempt 2 of 2"* ]]; then
    _pass "missing_model_without_internet_repeats_the_download"
else
    _fail "missing_model_without_internet_repeats_the_download" "status ${STATUS}: ${OUTPUT}"
fi
if [[ ${STATUS} -eq 1 && "${OUTPUT}" == *"download of ${MODEL_URL} failed after 2 attempts; without network access, put the file into the volume /models"* ]]; then
    _pass "missing_model_without_internet_names_the_way_out"
else
    _fail "missing_model_without_internet_names_the_way_out" "status ${STATUS}: ${OUTPUT}"
fi
_no_model_file "failed_download_leaves_no_model_file" whisper-missing
OUTPUT="$(_dc run --rm --no-deps whisper-nodownload 2>&1)"
STATUS=$?
if [[ ${STATUS} -eq 1 && "${OUTPUT}" == *"the model ${MODEL} is not in /models and WHISPER_MODEL_DOWNLOAD=no forbids its download"* && "${OUTPUT}" != *"downloading"* ]]; then
    _pass "missing_model_with_download_off_stops_with_error"
else
    _fail "missing_model_with_download_off_stops_with_error" "status ${STATUS}: ${OUTPUT}"
fi

echo "==> Stop while the start program waits to repeat the download"
_dc up -d whisper-stop || exit 1
if _wait_log whisper-stop "repeating the download in 600 seconds" 120; then
    ID="$(_container whisper-stop)"
    STARTED=$(date +%s)
    _dc stop -t 30 whisper-stop > /dev/null 2>&1
    SECONDS_TO_STOP=$(( $(date +%s) - STARTED ))
    EXIT_CODE="$(docker inspect --format '{{.State.ExitCode}}' "${ID}")"
    if [[ "${EXIT_CODE}" == "143" && ${SECONDS_TO_STOP} -lt 30 && "$(_logs whisper-stop)" == *"stopped by signal 15"* ]]; then
        _pass "stop_while_waiting_to_repeat_the_download"
    else
        _fail "stop_while_waiting_to_repeat_the_download" "exit code ${EXIT_CODE} after ${SECONDS_TO_STOP}s: $(_logs --tail 5 whisper-stop)"
    fi
    LEFT="$(_dc run --rm --no-deps --entrypoint /bin/sh whisper-stop -c 'for f in /models/*.bin /models/.*.part; do [ -e "$f" ] && echo "$f"; done; exit 0' 2>&1)"
    if [[ -z "${LEFT}" ]]; then
        _pass "stopped_download_leaves_no_file"
    else
        _fail "stopped_download_leaves_no_file" "${LEFT}"
    fi
else
    _fail "stop_while_waiting_to_repeat_the_download" "the first download attempt did not fail: $(_logs --tail 5 whisper-stop)"
fi

echo "==> Stop"
ID="$(_container whisper)"
_dc stop -t 30 whisper > /dev/null 2>&1
EXIT_CODE="$(docker inspect --format '{{.State.ExitCode}}' "${ID}")"
if [[ "${EXIT_CODE}" == "0" ]]; then
    _pass "stops_on_sigterm"
else
    _fail "stops_on_sigterm" "exit code ${EXIT_CODE}, 137 means Docker had to kill it"
fi

echo ""
echo "==> E2E results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed tests: ${FAILED_NAMES[*]}"
    exit 1
fi
