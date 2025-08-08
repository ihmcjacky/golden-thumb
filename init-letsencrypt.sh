
#!/bin/bash
set -euo pipefail

# Colors
RED="\033[0;31m"; GREEN="\033[0;32m"; YELLOW="\033[1;33m"; CYAN="\033[0;36m"; NC="\033[0m"
info(){ echo -e "${CYAN}[INFO]${NC} $*"; }
success(){ echo -e "${GREEN}[OK]${NC} $*"; }
warn(){ echo -e "${YELLOW}[WARN]${NC} $*"; }
error(){ echo -e "${RED}[ERR ]${NC} $*" 1>&2; }

# Check docker compose v2
if ! command -v docker >/dev/null 2>&1; then
  error "docker is not installed."; exit 1; fi
if ! docker compose version >/dev/null 2>&1; then
  error "docker compose v2 not found. Please install Docker Compose v2."; exit 1; fi

# Config (env overrides)
DEFAULT_DOMAINS="goldenthumb.com.hk,www.goldenthumb.com.hk,lck.goldenthumb.com.hk,api.lck.goldenthumb.com.hk"
DOMAINS_CSV="${DOMAINS:-$DEFAULT_DOMAINS}"
IFS=',' read -r -a domains <<< "$DOMAINS_CSV"
rsa_key_size=4096
data_path="./certbot"
email="${CERTBOT_EMAIL:-you@example.com}" # strongly recommended
staging="${STAGING:-0}" # 1 for testing, 0 for production

info "Domains: ${domains[*]}"
info "Email: ${email:-<none>}"
info "Staging: ${staging}"

# Optional DNS A-record pre-check (best effort)
resolve_ip(){
  local d="$1"; local ip="";
  if command -v getent >/dev/null 2>&1; then
    ip=$(getent hosts "$d" | awk '{print $1}' | head -n1 || true)
  elif command -v host >/dev/null 2>&1; then
    ip=$(host -t A "$d" 2>/dev/null | awk '/has address/{print $4; exit}')
  elif command -v nslookup >/dev/null 2>&1; then
    ip=$(nslookup "$d" 2>/dev/null | awk '/Address: /{print $2}' | tail -n1)
  elif command -v ping >/dev/null 2>&1; then
    ip=$(ping -c 1 "$d" 2>/dev/null | sed -n 's/.*(\(.*\)).*/\1/p' | head -n1)
  fi
  echo "$ip"
}

public_ip=""
if command -v curl >/dev/null 2>&1; then
  public_ip=$(curl -s https://api.ipify.org || true)
fi

for d in "${domains[@]}"; do
  dip=$(resolve_ip "$d")
  if [ -n "$dip" ] && [ -n "$public_ip" ] && [ "$dip" != "$public_ip" ]; then
    warn "DNS for $d resolves to $dip but server public IP is $public_ip."
  elif [ -z "$dip" ]; then
    warn "Could not resolve $d (skipping pre-check)."
  else
    success "DNS OK for $d → $dip"
  fi
done

# Confirm replace if data exists
if [ -d "$data_path" ]; then
  read -p "Existing data found under $data_path. Replace existing certificate lineage? (y/N) " decision || true
  if [ "${decision:-N}" != "Y" ] && [ "${decision:-N}" != "y" ]; then
    info "Aborted by user."; exit 0; fi
fi

# Ensure TLS params are present
if [ ! -e "$data_path/conf/options-ssl-nginx.conf" ] || [ ! -e "$data_path/conf/ssl-dhparams.pem" ]; then
  info "Downloading recommended TLS parameters ..."
  mkdir -p "$data_path/conf"
  curl -fsSL https://raw.githubusercontent.com/certbot/certbot/master/certbot-nginx/certbot_nginx/_internal/tls_configs/options-ssl-nginx.conf > "$data_path/conf/options-ssl-nginx.conf"
  curl -fsSL https://raw.githubusercontent.com/certbot/certbot/master/certbot/certbot/ssl-dhparams.pem > "$data_path/conf/ssl-dhparams.pem"
  success "TLS parameters ready."
fi

# Create dummy cert so Nginx can start with SSL paths present
info "Creating dummy certificate for ${domains[*]} ..."
lineage="${domains[0]}"
path="/etc/letsencrypt/live/$lineage"
mkdir -p "$data_path/conf/live/$lineage/.keep"
docker compose run --rm --entrypoint "\
  openssl req -x509 -nodes -newkey rsa:$rsa_key_size -days 1 \
    -keyout '$path/privkey.pem' \
    -out '$path/fullchain.pem' \
    -subj '/CN=localhost'" certbot >/dev/null
success "Dummy certificate created."

# Start Nginx
info "Starting Nginx (goldenthumbStatic) ..."
docker compose up --force-recreate -d goldenthumbStatic >/dev/null
sleep 2

# Basic Nginx readiness check (port and ACME path)
mkdir -p ./app/certbot/www/.well-known/acme-challenge
checkfile="./app/certbot/www/.well-known/acme-challenge/_nginx_check"
echo "ok" > "$checkfile"
if command -v curl >/dev/null 2>&1; then
  if curl -s -H "Host: ${domains[0]}" http://localhost/.well-known/acme-challenge/_nginx_check | grep -q "ok"; then
    success "Nginx is serving ACME webroot correctly."
  else
    warn "Could not verify ACME webroot via localhost; continuing anyway."
  fi
fi

# Remove dummy certificate
info "Deleting dummy certificate ..."
docker compose run --rm --entrypoint "\
  rm -Rf /etc/letsencrypt/live/$lineage && \
  rm -Rf /etc/letsencrypt/archive/$lineage && \
  rm -Rf /etc/letsencrypt/renewal/$lineage.conf" certbot >/dev/null || true
success "Dummy certificate removed."

# Build domain args
info "Requesting Let's Encrypt certificate for ${domains[*]} ..."
domain_args=""
for domain in "${domains[@]}"; do domain_args="$domain_args -d $domain"; done

# Email arg
if [ -z "${email}" ]; then email_arg="--register-unsafely-without-email"; else email_arg="--email ${email}"; fi

# Staging arg
staging_arg=""; if [ "${staging}" != "0" ]; then staging_arg="--staging"; fi

# Request certs
set +e
docker compose run --rm --entrypoint "\
  certbot certonly --webroot -w /var/www/certbot \
    $staging_arg \
    $email_arg \
    $domain_args \
    --preferred-challenges http-01 \
    --rsa-key-size $rsa_key_size \
    --agree-tos \
    --force-renewal" certbot
rc=$?
set -e
if [ $rc -ne 0 ]; then error "Certbot failed (exit $rc)."; exit $rc; fi
success "Certificates issued."

# Reload Nginx to pick up real certs
info "Reloading Nginx ..."
docker compose exec goldenthumbStatic nginx -s reload >/dev/null || true
success "Nginx reloaded."

info "All done."
