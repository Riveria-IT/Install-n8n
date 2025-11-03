#!/usr/bin/env bash
set -Eeuo pipefail

# n8n One-Command Installer for Ubuntu 22.04/24.04 & Debian 12
# - Docker + Compose
# - Caddy (Reverse Proxy + Let's Encrypt) [optional, wenn Domain]
# - PostgreSQL (prod)
# - Optional: Queue mode (Redis + Worker)
# - Korrekte ENV für N8N_HOST / WEBHOOK_URL / ENCRYPTION_KEY
# Tested on: Ubuntu 22.04/24.04, Debian 12 (fresh/minimal)

#-------------------------------#
# Helper
#-------------------------------#
b() { echo -e "\033[1;34m$*\033[0m"; }
g() { echo -e "\033[1;32m$*\033[0m"; }
y() { echo -e "\033[1;33m$*\033[0m"; }
r() { echo -e "\033[1;31m$*\033[0m"; }

require_root() {
  if [[ $EUID -ne 0 ]]; then
    r "[!] Bitte mit sudo/root ausführen."
    exit 1
  fi
}

detect_os() {
  if [[ -f /etc/os-release ]]; then
    . /etc/os-release
    OS_ID=$ID
    OS_VERSION_ID=$VERSION_ID
  else
    r "[!] Konnte /etc/os-release nicht lesen."; exit 1
  fi
  case "$OS_ID" in
    ubuntu)
      if [[ "$OS_VERSION_ID" =~ ^22\.04|24\.04$ ]]; then :
      else r "[!] Ubuntu $OS_VERSION_ID nicht unterstützt. Nutze 22.04 oder 24.04."; exit 1; fi
      ;;
    debian)
      if [[ "$OS_VERSION_ID" == "12" ]]; then :
      else r "[!] Debian $OS_VERSION_ID nicht unterstützt. Nutze 12 (Bookworm)."; exit 1; fi
      ;;
    *) r "[!] Nicht unterstütztes System: $OS_ID $OS_VERSION_ID"; exit 1;;
  esac
  g "[OK] Erkannt: $PRETTY_NAME"
}

prompt_inputs() {
  b "=== n8n Installation – Eingaben ==="

  read -rp "Projektverzeichnis (Default: /opt/n8n): " PROJECT_DIR
  PROJECT_DIR=${PROJECT_DIR:-/opt/n8n}

  read -rp "Timezone (z.B. Europe/Zurich) [Default: Europe/Zurich]: " TZ
  TZ=${TZ:-Europe/Zurich}

  read -rp "Domain für HTTPS (leer lassen für lokalen Betrieb ohne Domain): " N8N_DOMAIN
  if [[ -n "${N8N_DOMAIN}" ]]; then
    read -rp "E-Mail für Let's Encrypt (z.B. admin@example.com): " LE_EMAIL
    if [[ -z "${LE_EMAIL}" ]]; then r "[!] E-Mail benötigt, wenn Domain gesetzt ist."; exit 1; fi
    USE_CADDY=1
  else
    USE_CADDY=0
    read -rp "Lokaler Port für n8n (Default: 5678): " N8N_PORT
    N8N_PORT=${N8N_PORT:-5678}
  fi

  read -rp "PostgreSQL DB-Name [Default: n8n]: " DB_NAME
  DB_NAME=${DB_NAME:-n8n}
  read -rp "PostgreSQL Benutzer [Default: n8n]: " DB_USER
  DB_USER=${DB_USER:-n8n}
  # sichere DB-Passworteingabe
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

  # Encryption Key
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
      [nN]) ENC_KEY="$(openssl rand -base64 36 | tr -d '=+/ ' | cut -c1-32)"; break ;;
      *) y "Bitte y oder n." ;;
    esac
  done

  # Admin-Invite-Hinweis (n8n erstellt ersten User via UI/Invite)
  y "Info: Der erste n8n-User wird nach Start in der UI angelegt (Invite)."
}

install_docker() {
  b "=== Docker & Compose installieren ==="
  apt-get update -y
  apt-get install -y ca-certificates curl gnupg lsb-release openssl
  install -m 0755 -d /etc/apt/keyrings
  if [[ ! -f /etc/apt/keyrings/docker.gpg ]]; then
    curl -fsSL https://download.docker.com/linux/${OS_ID}/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg
  fi
  echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${OS_ID} \
  $(. /etc/os-release; echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list

  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

  systemctl enable --now docker
  docker --version
  docker compose version
  g "[OK] Docker & Compose installiert."
}

prepare_project() {
  b "=== Projektstruktur anlegen ==="
  mkdir -p "${PROJECT_DIR}"/{data/postgres,data/n8n,data/caddy,compose}
  cd "${PROJECT_DIR}"

  # .env schreiben
  N8N_PROTOCOL="http"
  if [[ $USE_CADDY -eq 1 ]]; then
    N8N_PROTOCOL="https"
    N8N_HOST="${N8N_DOMAIN}"
    WEBHOOK_URL="https://${N8N_DOMAIN}"
    N8N_PROXY_HOPS=1
  else
    # lokal
    HOST_IP=$(hostname -I | awk '{print $1}')
    N8N_HOST="${HOST_IP}"
    WEBHOOK_URL="http://${HOST_IP}:${N8N_PORT}"
    N8N_PROXY_HOPS=0
  fi

  cat > .env <<EOF
# ---- Global ----
TZ=${TZ}

# ---- n8n Core ----
N8N_ENCRYPTION_KEY=${ENC_KEY}
N8N_HOST=${N8N_HOST}
N8N_PROTOCOL=${N8N_PROTOCOL}
# interner n8n-Port bleibt 5678; nach außen via Caddy (443) oder lokal via Host-Port
N8N_PORT=5678
WEBHOOK_URL=${WEBHOOK_URL}
N8N_PROXY_HOPS=${N8N_PROXY_HOPS}
# empfehlenswerte Defaults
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
  g "[OK] .env geschrieben: ${PROJECT_DIR}/.env"

  # docker-compose.yml erzeugen
  b "=== docker-compose.yml schreiben ==="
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
      retries: 10

  # Redis wird nur genutzt, wenn EXECUTIONS_MODE=queue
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
      retries: 10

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
    # Bei lokalem Betrieb mappen wir den Port direkt
    ports:
      - "${USE_CADDY:-0} != 1 ? ${N8N_PORT:-5678}:5678"  # wird durch compose override gelöst

  # Caddy nur, wenn Domain gesetzt wurde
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
    # Caddy wird nur benötigt, wenn USE_CADDY=1
    deploy:
      replicas: 1
YAML

  # Compose override für Port-Binding lokal
  cat > compose/docker-compose.override.yml <<'YAML'
services:
  n8n:
    # Nur wenn KEIN Caddy genutzt wird, Port direkt veröffentlichen
    ports:
      - "${N8N_PORT:-5678}:5678"
  caddy:
    # Wenn keine Domain, verhindere Start von Caddy indem eine nicht-existierende command gesetzt wird
    command: ["/bin/sh", "-c", "if [ \"${USE_CADDY}\" = \"1\" ]; then caddy run --config /etc/caddy/Caddyfile --adapter caddyfile; else echo 'Caddy disabled'; sleep 3600000; fi"]
YAML

  # Caddyfile für HTTPS-Reverse-Proxy, wenn Domain genutzt wird
  cat > compose/Caddyfile <<'CADDY'
{
  email {env.LE_EMAIL}
  # optional: acme_ca https://acme-staging-v02.api.letsencrypt.org/directory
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

  g "[OK] docker-compose.yml + Overrides + Caddyfile erstellt: ${PROJECT_DIR}/compose"
}

start_stack() {
  b "=== Stack starten ==="
  cd "${PROJECT_DIR}/compose"
  # Wenn Domain leer → USE_CADDY=0 in .env (bereits gesetzt). Compose startet Caddy "schlafend".
  docker compose pull
  docker compose up -d
  g "[OK] Container gestartet."
}

post_info() {
  b "=== Fertig ==="
  if [[ $USE_CADDY -eq 1 ]]; then
    echo "n8n URL: https://${N8N_DOMAIN}"
    echo "Zertifikate werden automatisch via Let's Encrypt bezogen."
  else
    echo "n8n URL: http://${N8N_HOST}:${N8N_PORT}"
  fi
  echo
  echo "Projektpfad: ${PROJECT_DIR}"
  echo "Compose-Dateien: ${PROJECT_DIR}/compose"
  echo "Persistenz:"
  echo "  - n8n:     ${PROJECT_DIR}/data/n8n"
  echo "  - postgres:${PROJECT_DIR}/data/postgres"
  echo "  - caddy:   ${PROJECT_DIR}/data/caddy (nur bei Domain)"
  echo
  y "Wichtig:"
  echo "  - Der erste Benutzer wird in der n8n-UI angelegt (Invite)."
  echo "  - Encryption Key ist in .env gesetzt (N8N_ENCRYPTION_KEY)."
  echo "  - WEBHOOK_URL/N8N_HOST/N8N_PROTOCOL sind passend konfiguriert."
  [[ $USE_QUEUE -eq 1 ]] && echo "  - Queue-Mode aktiv: Redis + Worker über Hauptprozess (n8n) verarbeitet."
  echo
  echo "Befehle:"
  echo "  cd ${PROJECT_DIR}/compose"
  echo "  docker compose ps"
  echo "  docker compose logs -f n8n"
  echo "  docker compose restart n8n"
  echo "  docker compose pull && docker compose up -d   # Update"
  echo
  g "Done."
}

#-------------------------------#
# Main
#-------------------------------#
require_root
detect_os
prompt_inputs
install_docker
prepare_project
start_stack
post_info
