#!/usr/bin/env bash
# Measures candidate models on 4 processors of this machine: size of the model
# file, peak memory of the server, load time of a start without download, and
# per spoken sample of tests/client the transcription time per second of audio
# and the word error rate. The figures decide the default of WHISPER_MODEL;
# the README carries them.
#
# Usage: bash tests/measure-models.sh [model file …]

set -uo pipefail

cd "$(dirname "$(dirname "$(realpath "$0")")")"
COMPOSE="tests/docker-compose.yml"
MODELS=("$@")
if [[ ${#MODELS[@]} -eq 0 ]]; then
    MODELS=(ggml-base-q5_1.bin ggml-base-q8_0.bin ggml-small-q5_1.bin ggml-small-q8_0.bin
        ggml-medium-q5_0.bin ggml-large-v3-turbo-q5_0.bin)
fi
SAMPLES=(de.wav en.wav)

source tests/stack.sh
stack_use whisper-measure "${COMPOSE}"
stack_down || exit 1
trap stack_exit EXIT

_dc() { docker compose -f "${COMPOSE}" --profile measure "$@"; }

_now() { date +%s%N; }

# the state is read every 5 seconds, because Docker emits no event a script can
# wait on; the bound covers the download of the largest candidate
_wait_healthy() {
    local waited=0 state
    while (( waited < 1800 )); do
        state="$(docker inspect --format '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$(_dc ps -a -q whisper-measure)" 2> /dev/null || true)"
        case "${state}" in
        "running healthy") return 0 ;;
        exited* | dead* | *unhealthy) return 1 ;;
        esac
        sleep 5
        waited=$((waited + 5))
    done
    return 1
}

_dc build whisper client || exit 1
_dc up -d client || exit 1

declare -A SECONDS_OF
for sample in "${SAMPLES[@]}"; do
    SECONDS_OF[${sample}]="$(_dc exec -T client ffprobe -v error -show_entries format=duration -of csv=p=0 "/samples/${sample}")"
done

echo "Host: $(nproc) processors, $(grep -m 1 'model name' /proc/cpuinfo | cut -d: -f2- | sed 's/^ *//'); the server gets 4 of them"
echo "Samples: $(for s in "${SAMPLES[@]}"; do printf '%s %ss, ' "${s}" "${SECONDS_OF[${s}]}"; done)"
echo ""
echo "| Model | File | Peak memory | Load | Sample | Transcription per second of audio | Word error rate | Transcript |"
echo "| --- | --- | --- | --- | --- | --- | --- | --- |"
for model in "${MODELS[@]}"; do
    export MEASURE_MODEL="${model}"
    # the first start downloads the model, the second one only loads it
    _dc up -d --force-recreate whisper-measure > /dev/null 2>&1 || { echo "| ${model} | start failed | | | | | | |"; continue; }
    if ! _wait_healthy; then
        echo "| ${model} | not healthy: $(_dc logs --no-color --tail 3 whisper-measure 2>&1 | tr '\n' ' ') | | | | | | |"
        continue
    fi
    started=$(_now)
    _dc up -d --force-recreate whisper-measure > /dev/null 2>&1
    # asked every 0.2 seconds for at most 10 minutes, the resolution of the load time
    _dc exec -T client sh -c 'i=0; until curl -sf -o /dev/null http://whisper-measure:8080/health || [ $i -ge 3000 ]; do i=$((i + 1)); sleep 0.2; done'
    load_ms=$(( ($(_now) - started) / 1000000 ))
    size="$(_dc logs --no-color whisper-measure 2>&1 | sed -n 's/.*(\([0-9]*\) bytes), no download.*/\1/p' | tail -n 1)"
    for sample in "${SAMPLES[@]}"; do
        reference="${sample%%.*}.txt"
        started=$(_now)
        body="$(_dc exec -T client curl -sS --max-time 1800 -F "file=@/samples/${sample}" -F model=whisper-1 http://whisper-measure:8080/v1/audio/transcriptions)"
        milliseconds=$(( ($(_now) - started) / 1000000 ))
        text="$(_dc exec -T client jq -r '.text // empty' <<< "${body}" | tr '\n' ' ')"
        wer="$(_dc exec -T client awk -v ref="$(cat "tests/client/${reference}")" -v hyp="${text}" -f /samples/wer.awk)"
        per_second="$(awk -v ms="${milliseconds}" -v s="${SECONDS_OF[${sample}]}" 'BEGIN { printf "%.2f", ms / 1000 / s }')"
        peak_kb="$(_dc exec -T whisper-measure /bin/sh -c 'while read -r key value rest; do [ "$key" = VmHWM: ] && echo "$value"; done < /proc/1/status')"
        echo "| ${model} | $(( ${size:-0} / 1000000 ))MB | $(( ${peak_kb:-0} / 1000 ))MB | $(( load_ms / 1000 )).$(( load_ms % 1000 / 100 ))s | ${sample} | ${per_second}s | ${wer}% | ${text} |"
    done
done
