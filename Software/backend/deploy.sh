#!/usr/bin/env bash
# Deploy the Home Energy Coach API to the Oracle server (run on your Mac):
#   bash deploy.sh
# Installs Docker on the server if missing, copies this folder, creates .env from
# config.ini (secrets never go into Git or the image), builds and (re)starts the container,
# and serves it over HTTPS with Caddy at https://<ip-with-dashes>.sslip.io (for the mobile app).
set -euo pipefail

SERVER="${SERVER:-ubuntu@92.6.218.84}"
KEY="${KEY:-$HOME/.ssh/oracle_hec}"
HERE="$(cd "$(dirname "$0")" && pwd)"
PROJECT_KEY="$HERE/../../../oracle_ssh_key/oracle_hec"   # where the key was created

step() { printf '\n\033[1;32m==> %s\033[0m\n' "$*"; }

# 1. SSH key in ~/.ssh with the right permissions
if [ ! -f "$KEY" ] && [ -f "$PROJECT_KEY" ]; then
  step "Moving the SSH key to $KEY"
  mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
  mv "$PROJECT_KEY" "$PROJECT_KEY.pub" "$HOME/.ssh/"
  rmdir "$(dirname "$PROJECT_KEY")" 2>/dev/null || true
fi
[ -f "$KEY" ] || { echo "SSH key $KEY not found"; exit 1; }
chmod 600 "$KEY"
SSH=(ssh -i "$KEY" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 "$SERVER")

# 2. .env from config.ini
[ -f "$HERE/config.ini" ] || { echo "config.ini not found in $HERE"; exit 1; }
ENV_FILE="$(mktemp)"; trap 'rm -f "$ENV_FILE"' EXIT
python3 - "$HERE/config.ini" > "$ENV_FILE" <<'PY'
import configparser, sys
c = configparser.ConfigParser(interpolation=None); c.read(sys.argv[1])
clean = lambda v: v.strip().strip('"\'')
url = clean(c["database"]["url"])
assert url.startswith("postgresql://app_api:"), "[database] url must be the app_api connection string"
print("HEC_DATABASE_URL=" + url)
print("HEC_JWT_SECRET=" + clean(c["security"]["jwt_secret"]))
print("HEC_INTERNAL_TOKEN=" + clean(c["security"]["internal_token"]))
PY

# 3. Docker (and rsync) on the server
step "Checking the server and Docker"
"${SSH[@]}" 'bash -s' <<'REMOTE'
set -e
echo "Connected to $(hostname) ($(lsb_release -ds 2>/dev/null || uname -a))"
if ! swapon --show | grep -q .; then            # 1 GB RAM: add swap so builds never run out of memory
  echo "Adding a 1 GB swap file"
  sudo fallocate -l 1G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile >/dev/null && sudo swapon /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi
if command -v docker >/dev/null && command -v rsync >/dev/null; then
  echo "Docker is installed: $(sudo docker --version)"
else
  echo "Installing Docker and rsync (takes about a minute)..."
  sudo apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker.io rsync >/dev/null
  sudo systemctl enable --now docker
  echo "Installed: $(sudo docker --version)"
fi
REMOTE

# 4. Code and settings
step "Copying the backend to the server"
rsync -az --delete \
  --exclude '.venv' --exclude 'config.ini' --exclude '.env' --exclude '__pycache__' \
  --exclude '.pytest_cache' --exclude 'node_modules' \
  -e "ssh -i $KEY -o StrictHostKeyChecking=accept-new" "$HERE/" "$SERVER:~/backend/"
"${SSH[@]}" 'umask 077; cat > ~/backend/.env' < "$ENV_FILE"

# 5. Build and run
step "Building and starting the container"
"${SSH[@]}" 'bash -s' <<'REMOTE'
set -e
cd ~/backend
sudo docker build -q -t hec-api . >/dev/null
sudo docker rm -f hec-api >/dev/null 2>&1 || true
sudo docker run -d --name hec-api --restart unless-stopped --env-file .env \
  -p 127.0.0.1:8000:8080 hec-api >/dev/null
sudo docker image prune -f >/dev/null
for i in $(seq 1 20); do
  if curl -fsS http://127.0.0.1:8000/v1/health >/dev/null 2>&1; then break; fi; sleep 1
done
echo "Health: $(curl -sS http://127.0.0.1:8000/v1/health || echo 'not responding')"
echo "Ready:  $(curl -sS http://127.0.0.1:8000/v1/ready || true)"
echo "--- last log lines ---"; sudo docker logs --tail 15 hec-api
REMOTE

# 6. HTTPS for the mobile app: server firewall + Caddy (free Let's Encrypt certificate via sslip.io)
IP="${SERVER#*@}"; DOMAIN="${DOMAIN:-${IP//./-}.sslip.io}"
step "Opening ports 80/443 on the server and starting Caddy for https://$DOMAIN"
"${SSH[@]}" "DOMAIN=$DOMAIN bash -s" <<'REMOTE'
set -e
# Oracle's Ubuntu images reject everything except SSH in iptables: allow 80 and 443 before the REJECT rule.
for port in 80 443; do
  if ! sudo iptables -C INPUT -p tcp --dport "$port" -m state --state NEW -j ACCEPT 2>/dev/null; then
    n=$(sudo iptables -L INPUT --line-numbers -n | awk '/REJECT/ {print $1; exit}')
    if [ -n "$n" ]; then sudo iptables -I INPUT "$n" -p tcp --dport "$port" -m state --state NEW -j ACCEPT
    else sudo iptables -A INPUT -p tcp --dport "$port" -m state --state NEW -j ACCEPT; fi
  fi
done
if command -v netfilter-persistent >/dev/null; then sudo netfilter-persistent save >/dev/null 2>&1
else sudo mkdir -p /etc/iptables && sudo sh -c 'iptables-save > /etc/iptables/rules.v4'; fi

mkdir -p ~/caddy
cat > ~/caddy/Caddyfile <<EOF
$DOMAIN {
    encode zstd gzip
    @internal path /internal/*
    respond @internal 404
    reverse_proxy 127.0.0.1:8000
}
EOF
sudo docker rm -f caddy >/dev/null 2>&1 || true
sudo docker run -d --name caddy --restart unless-stopped --network host \
  -v "$HOME/caddy/Caddyfile:/etc/caddy/Caddyfile:ro" -v caddy_data:/data -v caddy_config:/config \
  caddy:2-alpine >/dev/null
echo "Waiting for the HTTPS certificate..."
for i in $(seq 1 45); do
  if curl -fsS "https://$DOMAIN/v1/health" >/dev/null 2>&1; then break; fi; sleep 2
done
echo "HTTPS health: $(curl -sS "https://$DOMAIN/v1/health" 2>&1 || true)"
echo "Compression:  $(curl -sS -o /dev/null -D - -H 'Accept-Encoding: gzip' "https://$DOMAIN/v1/habits" 2>/dev/null | grep -i '^content-encoding' || echo 'none')"
echo "Internal endpoints from outside: HTTP $(curl -s -o /dev/null -w '%{http_code}' -X POST "https://$DOMAIN/internal/jobs/grid")"
REMOTE

step "Done. Base URL for the iOS app:  https://$DOMAIN/v1"
