#!/usr/bin/env bash
# Compose contract: docker-compose.yml publishes the port on 127.0.0.1:8657
# unless BIND_ADDRESS and PORT name others, keeps the models in a named volume
# on /models, the path the image downloads them to, runs the service as
# somebody and restarts it after a failed start.
#
# Usage: tests/compose-contract.sh

set -uo pipefail
cd "$(dirname "$(dirname "$(realpath "$0")")")"

PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

COMPOSE=docker-compose.yml
# keeps a .env of the checkout out of the rendering
EMPTY_ENV=$(mktemp)
trap 'rm -f "${EMPTY_ENV}"' EXIT

# _render <env arguments…>: prints the published ports as "host_ip published target"
# and the volumes as "volume source target", one per line, or "render-failed"
_render() {
    local rendered
    if ! rendered=$(env -u BIND_ADDRESS -u PORT "$@" docker compose --env-file "${EMPTY_ENV}" -f "${COMPOSE}" config --format json 2> /dev/null); then
        echo "render-failed"
        return
    fi
    node -e '
        const config = JSON.parse(process.argv[1]);
        const service = config.services.whisper;
        for (const port of service.ports || []) console.log(`port ${port.host_ip || "-"} ${port.published} ${port.target}`);
        for (const volume of service.volumes || []) console.log(`volume ${volume.type} ${volume.source} ${volume.target}`);
        console.log(`user ${service.user || "-"}`);
        console.log(`restart ${service.restart || "-"}`);
    ' "${rendered}"
}

echo "==> Compose contract: published port and model volume"

DEFAULT=$(_render)
if [[ "${DEFAULT}" == *"port 127.0.0.1 8657 8080"* && "$(grep -c '^port' <<< "${DEFAULT}")" -eq 1 ]]; then
    _pass "port_default_local_8657"
else
    _fail "port_default_local_8657" "rendered: ${DEFAULT}"
fi

CHOSEN=$(_render BIND_ADDRESS=192.0.2.10 PORT=8999)
if [[ "${CHOSEN}" == *"port 192.0.2.10 8999 8080"* ]]; then
    _pass "port_from_bind_address_and_port"
else
    _fail "port_from_bind_address_and_port" "rendered: ${CHOSEN}"
fi

if [[ "${DEFAULT}" == *"volume volume models /models"* ]]; then
    _pass "models_volume_on_models"
else
    _fail "models_volume_on_models" "rendered: ${DEFAULT}"
fi

if [[ "${DEFAULT}" == *"user somebody"* ]]; then
    _pass "user_somebody"
else
    _fail "user_somebody" "rendered: ${DEFAULT}"
fi

if [[ "${DEFAULT}" == *"restart unless-stopped"* ]]; then
    _pass "restart_unless_stopped"
else
    _fail "restart_unless_stopped" "rendered: ${DEFAULT}"
fi

WARNINGS=$(env -u BIND_ADDRESS -u PORT docker compose --env-file "${EMPTY_ENV}" -f "${COMPOSE}" config --format json 2>&1 > /dev/null)
if [[ -z "${WARNINGS}" ]]; then
    _pass "renders_without_warning"
else
    _fail "renders_without_warning" "${WARNINGS}"
fi

echo ""
echo "==> Compose contract results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    exit 1
fi
