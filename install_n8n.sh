#!/usr/bin/env bash
set -Eeuo pipefail

# n8n Clean Re-Installer for Ubuntu 22.04/24.04 & Debian 12
# - Force-Clean (optional) oder gezieltes Wipe bei bestehender Installation
# - Docker + Compose
# - PostgreSQL; optional Redis + Worker (Queue-Mode)
# - Optional Caddy + Let's Encrypt (bei Domain)
# - .env wird korrekt auch im compose-Ordner bereitgestellt

# ---------- Helpers ----------
b(){ echo -e "\033[1;34m$*\033[0m"; }
g(){ echo -e "\033[1;32m$*\033[0m"; }
y(){ echo -e "\033[1;33m$*\033[0m"; }
r(){ echo -e "\033[1;31m$*\033[0m"; }

require_root(){ if [[ $EUID -ne 0 ]]; then r "[!] Bitte mit sudo/root ausführen."; exit 1; fi; }

detect_os(){
  . /etc/os-release || { r "[!] Konnte /etc/os-release nicht lesen."; exit 1; }
  case "$ID" in
    ubuntu) [[ "$VERSION_ID" =~ ^22\.04|24\.04$ ]] || { r "[!] Ubuntu $VERSION_ID nicht unterstützt (nur 22.04/24.04)."; exit 1; } ;;
    debian) [[ "$VERSION_ID" == "12" ]] || { r "[!] Debian $VERSION_ID nicht unterstützt (nur 12 Bookworm)."; exit 1; } ;;
    *) r "[!] Nicht unterstütztes System: $PRETTY_NAME"; exit 1;;
  esac
  g "[OK] Erkannt: $PRETTY_NAME"
}

install_docker(){
  b "=== Docker & Compose installieren ==="
  apt-get update -y
  apt-get install -y ca-certificates curl gnupg lsb-release openssl
  install -m 0755 -d /etc/apt/keyrings
  if [[ ! -f /etc/apt/keyrings/docker.gpg ]]; then
    curl -fsSL "https://download.docker.com/linux/${ID}/gpg" | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg
  fi
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${ID} $(. /etc/os-release; echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
  g "[OK] Docker:   $(docker --version | head -n1)"
  g "[OK] Compose:  $(docker compose version | head -n1)"
}

# --- Port-Check: bricht dank set +e NICHT mehr ab ---
port_in_use(){
  local p="$1" rc=1
  set +e
  if command -v ss >/dev/null 2>&1; then
    ss -ltnp 2>/dev/null | grep -qE ":${p}(\s|$)"; rc=$?
  else
    netstat -ltn 2>/dev/null | grep -qE ":${p}(\s|$)"; rc=$?
  fi
  set -e
  return $rc
}

check_ports_if_domain(){
  if [[ "${USE_CADDY:-0}" -eq 1 ]]; then
    local bad=0
    for p in 80 443; do
      if port_in_use "$p"; then y "Warnung: Port ${p} ist belegt. Caddy/Let's Encrypt kann scheitern."; bad=1; fi
    done
    [[ $bad -eq 1 ]] && y "Tipp: Webserver auf 80/443 stoppen oder Ports freimachen."
  fi
}

force_clean(){
  b "=== Force-Clean gestartet ==="
  set +e
  ( cd "${PROJECT_DIR}/compose" && docker compose --env-file ../.env down -v ) 2>/dev/null
  set -e
  rm -rf "${PROJECT_DIR}"
  docker network prune -f >/dev/null 2>&1 || true
  g "[OK] Force-Clean erledigt."
}

maybe_wipe_existing(){
  if [[ -d "${PROJECT_DIR:-/opt/n8n}" ]] && [[ -f "${PROJECT_DIR:-/opt/n8n}/compose/docker-compose.yml" ]]; then
    b "=== Vorhandene Installation erkannt: ${PROJECT_DIR} ==="
    read -rp "Alte Installation KOMPLETT entfernen (Container, Volumes, Dateien)? [y/N]: " WIPE
    WIPE=${WIPE:-N}
    if [[ "$WIPE" =~ ^[yY]$ ]]; then
      force_clean
    else
      y "Alte Installation bleibt bestehen. Es wird versucht, darüber zu installieren."
    fi
  fi
}

prompt_inputs(){
  b "=== n8n Installation – Eingaben ==="
  read -rp "Projektverzeichnis (Default: /opt/n8n): " PROJECT_DIR
  PROJECT_DIR=${PROJECT_DIR:-/opt/n8n}

  # Force-Clean optional IMMER anbieten (auch ohne alte Compose-Datei)
  read -rp "Hart aufräumen (auch wenn keine alte Compose-Datei gefunden wird)? [y/N]: " FORCE_CLEAN
  FORCE_CLEAN=${FORCE_CLEAN:-N}
  if [[ "$FORCE_CLEAN" =~ ^[yY]$ ]]; then
    force_clean
  fi

  read -rp "Timezone (z.B. Europe/Zurich) [Default: Europe/Zurich]: " TZ
  TZ=${TZ:-Europe/Zurich}

  read -rp "Domain für HTTPS (leer lassen für lokalen Betrieb ohne Domain): " N8N_DOMAIN
  # kleine Bereinigung: Leerzeichen raus
  N8N_DOMAIN="$(echo -n "${N8N_DOMAIN}" | tr -d ' ')"
  if [[ -n "${N8N_DOMAIN}" ]]; then
    read -rp "E-Mail für Let's Encrypt (z.B. admin@example.com): " LE_EMAIL
    [[ -n "${LE_EMAIL}" ]] || { r "[!] E-Mail benötigt, wenn Domain gesetzt ist."; exit 1; }
    USE_CADDY=1
    N8N_PROTOCOL="https"
    N8N_HOST="${N8N_DOMAIN}"
    WEBHOOK_URL="https://${N8N_DOMAIN}"
    N8N_PROXY_HOPS=1
  else
    USE_CADDY=0
    read -rp "Lokaler Port für n8n (Default: 5678): " N8N_PORT
    N8N_PORT=${N8N_PORT:-5678}
    HOST_IP=$(hostname -I | awk '{print $1}')
    N8N_PROTOCOL="http"
    N8N_HOST="${HOST_IP}"
    WEBHOOK_URL="http://${HOST_IP}:${N8N_PORT}"
    N8N_PROXY_HOPS=0
  fi

  read -rp "PostgreSQL DB-Name [Default: n8n]: " DB_NAME
  DB_NAME=${DB_NAME:-n8n}
  read -rp "PostgreSQL Benutzer [Default: n8n]: " DB_USER
  DB_USER=${DB_USER:-n8n}
  while true; do
    read -rsp "PostgreSQL Passwort: " DB_PASSWORD; echo
    [[ -n "$DB_PASSWORD" ]] && break || y "Passwort darf nicht leer sein."
  done

  while true; do
    read -rp "Queue-Mode aktivieren? (empfohlen für Produktion) [y/N]: " USE_QUEUE
    USE_QUEUE=${USE_QUEUE:-N}
    case "$USE_QUEUE" in
      [yY]) USE_QUEUE=1; break ;;
      [nN]) USE_QUEUE=0; break ;;
      *) y "Bitte y oder n." ;;
    esac
  done

  while true; do
    read -rp "Eigenen N8N_ENCRYPTION_KEY setzen? [y/N]: " SET_KEY
    SET_KEY=${SET_KEY:-N}
    case "$SET_KEY" in
      [yY])
        while true; do
          read -rsp "N8N_ENCRYPTION_KEY (mind. 16 Zeichen): " ENC_KEY; echo
          [[ ${#ENC_KEY} -ge 16 ]] && break || y "Zu kurz. Erneut eingeben."
        done
        break
      ;;
      [nN]) ENC_KEY="$(openssl rand -base64 48 | tr -d '=+/ ' | cut -c1-32)"; break ;;
      *) y "Bitte y oder n." ;;
    esac
  done

  y "Hinweis: Der erste Benutzer wird in der n8n-UI angelegt (Invite-Screen)."
}

prepare_project(){
  b "=== Projektstruktur anlegen ==="
  mkdir -p "${PROJECT_DIR}"/{data/postgres,data/n8n,data/caddy,data/redis,compose}
  cd "${PROJECT_DIR}"

  cat > .env <<EOF
# ---- Global ----
TZ=${TZ}

# ---- n8n Core ----
N8N_ENCRYPTION_KEY=${ENC_KEY}
N8N_HOST=${N8N_HOST}
N8N_PROTOCOL=${N8N_PROTOCOL}
N8N_PORT=5678
WEBHOOK_URL=${WEBHOOK_URL}
N8N_PROXY_HOPS=${N8N_PROXY_HOPS}
N8N_DIAGNOSTICS_ENABLED=false
N8N_HIRING_BANNER_ENABLED=false
N8N_PERSONALIZATION_ENABLED=false
N8N_METRICS=false
GENERIC_TIMEZONE=${TZ}

# ---- Database ----
DB_TYPE=postgresdb
DB_POSTGRESDB_HOST=postgres
DB_POSTGRESDB_PORT=5432
DB_POSTGRESDB_DATABASE=${DB_NAME}
DB_POSTGRESDB_USER=${DB_USER}
DB_POSTGRESDB_PASSWORD=${DB_PASSWORD}

# ---- Queue Mode ----
EXECUTIONS_MODE=$([[ $USE_QUEUE -eq 1 ]] && echo "queue" || echo "regular")
QUEUE_BULL_REDIS_HOST=redis
QUEUE_BULL_REDIS_PORT=6379

# ---- Domain / Caddy ----
USE_CADDY=${USE_CADDY}
N8N_DOMAIN=${N8N_DOMAIN:-}
LE_EMAIL=${LE_EMAIL:-}
EOF

  # .env auch ins compose-Verzeichnis kopieren
  cp .env compose/.env
  g "[OK] .env erstellt und für Compose bereit."
}

write_compose_files(){
  b "=== Compose-Dateien schreiben ==="
  cat > compose/docker-compose.yml <<'YAML'
services:
  postgres:
    image: postgres:16-alpine
    restart: unless-stopped
    environment:
      POSTGRES_DB: ${DB_POSTGRESDB_DATABASE}
      POSTGRES_USER: ${DB_POSTGRESDB_USER}
      POSTGRES_PASSWORD: ${DB_POSTGRESDB_PASSWORD}
      TZ: ${TZ}
    volumes:
      - ../data/postgres:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U ${DB_POSTGRESDB_USER} -d ${DB_POSTGRESDB_DATABASE}"]
      interval: 10s
      timeout: 5s
      retries: 20

  # Redis läuft immer mit; wird nur im Queue-Mode genutzt
  redis:
    image: redis:7-alpine
    restart: unless-stopped
    command: ["redis-server", "--appendonly", "yes"]
    volumes:
      - ../data/redis:/data
    healthcheck:
      test: ["CMD", "redis-cli", "ping"]
      interval: 10s
      timeout: 5s
      retries: 20

  n8n:
    image: docker.n8n.io/n8nio/n8n:latest
    restart: unless-stopped
    depends_on:
      postgres:
        condition: service_healthy
      redis:
        condition: service_started
    environment:
      - TZ=${TZ}
      - N8N_ENCRYPTION_KEY=${N8N_ENCRYPTION_KEY}
      - N8N_HOST=${N8N_HOST}
      - N8N_PROTOCOL=${N8N_PROTOCOL}
      - N8N_PORT=${N8N_PORT}
      - WEBHOOK_URL=${WEBHOOK_URL}
      - N8N_PROXY_HOPS=${N8N_PROXY_HOPS}
      - N8N_DIAGNOSTICS_ENABLED=${N8N_DIAGNOSTICS_ENABLED}
      - N8N_HIRING_BANNER_ENABLED=${N8N_HIRING_BANNER_ENABLED}
      - N8N_PERSONALIZATION_ENABLED=${N8N_PERSONALIZATION_ENABLED}
      - N8N_METRICS=${N8N_METRICS}
      - GENERIC_TIMEZONE=${GENERIC_TIMEZONE}
      - DB_TYPE=${DB_TYPE}
      - DB_POSTGRESDB_HOST=${DB_POSTGRESDB_HOST}
      - DB_POSTGRESDB_PORT=${DB_POSTGRESDB_PORT}
      - DB_POSTGRESDB_DATABASE=${DB_POSTGRESDB_DATABASE}
      - DB_POSTGRESDB_USER=${DB_POSTGRESDB_USER}
      - DB_POSTGRESDB_PASSWORD=${DB_POSTGRESDB_PASSWORD}
      - EXECUTIONS_MODE=${EXECUTIONS_MODE}
      - QUEUE_BULL_REDIS_HOST=${QUEUE_BULL_REDIS_HOST}
      - QUEUE_BULL_REDIS_PORT=${QUEUE_BULL_REDIS_PORT}
    volumes:
      - ../data/n8n:/home/node/.n8n
YAML

  cat > compose/docker-compose.local.yml <<'YAML'
services:
  n8n:
    ports:
      - "${N8N_PORT:-5678}:5678"
YAML

  cat > compose/docker-compose.caddy.yml <<'YAML'
services:
  caddy:
    image: caddy:2-alpine
    restart: unless-stopped
    depends_on:
      n8n:
        condition: service_started
    environment:
      - TZ=${TZ}
      - N8N_DOMAIN=${N8N_DOMAIN}
      - LE_EMAIL=${LE_EMAIL}
    volumes:
      - ../data/caddy:/data
      - ../data/caddy/config:/config
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
    ports:
      - "80:80"
      - "443:443"
YAML

  if [[ "${EXECUTIONS_MODE}" == "queue" ]]; then
    cat >> compose/docker-compose.yml <<'YAML'
  n8n-worker:
    image: docker.n8n.io/n8nio/n8n:latest
    restart: unless-stopped
    depends_on:
      redis:
        condition: service_started
      postgres:
        condition: service_healthy
    environment:
      - TZ=${TZ}
      - N8N_ENCRYPTION_KEY=${N8N_ENCRYPTION_KEY}
      - DB_TYPE=${DB_TYPE}
      - DB_POSTGRESDB_HOST=${DB_POSTGRESDB_HOST}
      - DB_POSTGRESDB_PORT=${DB_POSTGRESDB_PORT}
      - DB_POSTGRESDB_DATABASE=${DB_POSTGRESDB_DATABASE}
      - DB_POSTGRESDB_USER=${DB_POSTGRESDB_USER}
      - DB_POSTGRESDB_PASSWORD=${DB_POSTGRESDB_PASSWORD}
      - EXECUTIONS_MODE=queue
      - QUEUE_BULL_REDIS_HOST=${QUEUE_BULL_REDIS_HOST}
      - QUEUE_BULL_REDIS_PORT=${QUEUE_BULL_REDIS_PORT}
    command: ["n8n", "worker"]
    volumes:
      - ../data/n8n:/home/node/.n8n
YAML
  fi

  cat > compose/Caddyfile <<'CADDY'
{
  email {env.LE_EMAIL}
}

{env.N8N_DOMAIN} {
  encode gzip
  @websockets {
    header Connection *Upgrade*
    header Upgrade websocket
  }
  reverse_proxy /webhook* n8n:5678
  reverse_proxy / n8n:5678 {
    header_up X-Forwarded-For {remote_host}
    header_up X-Forwarded-Proto {scheme}
    header_up X-Forwarded-Host {host}
  }
}
CADDY

  g "[OK] Compose-Dateien geschrieben."
}

start_stack(){
  b "=== Stack starten ==="
  cd "${PROJECT_DIR}/compose"
  docker compose pull
  if [[ "${USE_CADDY}" -eq 1 ]]; then
    docker compose -f docker-compose.yml -f docker-compose.caddy.yml up -d
  else
    docker compose -f docker-compose.yml -f docker-compose.local.yml up -d
  fi
  g "[OK] Container gestartet."
}

post_info(){
  b "=== Fertig ==="
  if [[ "${USE_CADDY}" -eq 1 ]]; then
    echo "n8n URL: https://${N8N_DOMAIN}"
    echo "Zertifikate via Let's Encrypt (Ports 80/443 müssen frei sein; DNS korrekt)."
  else
    echo "n8n URL: http://${N8N_HOST}:${N8N_PORT}"
  fi
  echo
  echo "Projektpfad: ${PROJECT_DIR}"
  echo "Compose:     ${PROJECT_DIR}/compose"
  echo "Daten:"
  echo "  - n8n:     ${PROJECT_DIR}/data/n8n"
  echo "  - postgres:${PROJECT_DIR}/data/postgres"
  echo "  - redis:   ${PROJECT_DIR}/data/redis"
  echo "  - caddy:   ${PROJECT_DIR}/data/caddy (nur Domain)"
  echo
  echo "Nützliche Befehle:"
  echo "  cd ${PROJECT_DIR}/compose"
  echo "  docker compose ps"
  echo "  docker compose logs -f n8n"
  echo "  docker compose pull && docker compose up -d   # Update"
  echo "  docker compose down -v                        # Stop + Volumes"
  echo
  g "Done."
}

# ---------- Main ----------
require_root
detect_os

read -rp "Projektverzeichnis prüfen/verwenden (Default: /opt/n8n): " PROJECT_DIR
PROJECT_DIR=${PROJECT_DIR:-/opt/n8n}
maybe_wipe_existing
prompt_inputs
check_ports_if_domain
install_docker
prepare_project
# Shell-Var für Compose-Schreibphase setzen
EXECUTIONS_MODE=$([[ ${USE_QUEUE:-0} -eq 1 ]] && echo "queue" || echo "regular")
write_compose_files
start_stack
post_info
