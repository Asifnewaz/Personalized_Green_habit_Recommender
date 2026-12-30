#!/usr/bin/env bash
# Deploy the R analytics service to the Oracle server and connect it to the middleware.
# Run on your Mac:  bash deploy.sh
# Safe to run again. Contains no passwords. The middleware keeps its current image;
# if it does not start with the new settings, the old container is restored.
# Run this again after Software/backend/deploy.sh, which recreates the middleware without R.
set -euo pipefail
SERVER="${SERVER:-ubuntu@92.6.218.84}"
KEY="${KEY:-$HOME/.ssh/oracle_hec}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SSH_OPTS="-i $KEY -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 -o ServerAliveInterval=30"

[ -f "$KEY" ] || { echo "SSH key not found: $KEY"; exit 1; }

echo "==> 1/5 Copying r_service to the server"
rsync -az --exclude outputs --exclude models --exclude .DS_Store -e "ssh $SSH_OPTS" "$HERE/" "$SERVER:~/r_service/"

ssh $SSH_OPTS "$SERVER" 'bash -s' <<'REMOTE'
set -euo pipefail
R=hec-r-analytics; API=hec-api
fail() { echo; echo "STOPPED: $*"; exit 1; }
exists() { sudo docker container inspect "$1" >/dev/null 2>&1; }

# Checks before anything changes
exists $API || fail "container $API not found on the server"
[ -f ~/backend/.env ] || fail "~/backend/.env not found"
grep -q '^HEC_JWT_SECRET=' ~/backend/.env || fail "~/backend/.env has no HEC_JWT_SECRET"
free_mb=$(df -Pm / | awk 'NR==2 {print $4}')
[ "$free_mb" -ge 4000 ] || fail "only ${free_mb} MB of disk free, about 4000 MB needed"
if [ "$(awk '/SwapTotal/ {print $2}' /proc/meminfo)" -lt 500000 ] && [ ! -e /swapfile ]; then
  echo "Adding 1 GB of swap"
  sudo fallocate -l 1G /swapfile; sudo chmod 600 /swapfile
  sudo mkswap /swapfile >/dev/null; sudo swapon /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi

echo "==> 2/5 Building R (this can take a while the first time)"
cd ~/r_service
# Use the image's default package source (ready-made packages) instead of compiling on this small server
sed -i "s#), repos = 'https://cloud.r-project.org/')#))#" Dockerfile
sudo docker build -t $R . </dev/null || fail "the R build failed (nothing else was changed)"
sudo docker run --rm $R Rscript -e \
  'for (p in c("plumber","jsonlite","dplyr","tidyr","readr","purrr","lubridate","httr2","forecast","here")) library(p, character.only = TRUE)' \
  </dev/null >/dev/null 2>/tmp/r_pkgs.log || { tail -5 /tmp/r_pkgs.log; fail "an R package is missing in the image"; }

echo "==> 3/5 Starting R (private, not reachable from the internet)"
sudo docker network inspect hec-net >/dev/null 2>&1 || sudo docker network create hec-net >/dev/null
if exists $R; then sudo docker rm -f $R >/dev/null; fi
sudo docker run -d --name $R --restart unless-stopped --network hec-net \
  -v r_outputs:/app/r_service/outputs -v r_models:/app/r_service/models $R >/dev/null
healthy=no
for i in $(seq 1 20); do
  if sudo docker exec $R Rscript -e 'cat(readLines("http://127.0.0.1:8001/health", warn=FALSE))' </dev/null 2>/dev/null | grep -q healthy; then healthy=yes; break; fi
  sleep 3
done
[ $healthy = yes ] || { sudo docker logs --tail 20 $R; fail "R did not start (the middleware was not changed)"; }
echo "R is healthy"

echo "==> 4/5 Connecting the middleware"
cd ~/backend
if sudo docker inspect -f '{{json .NetworkSettings.Networks}} {{json .Config.Env}}' $API | grep 'hec-net' | grep -q "HEC_R_SERVICE_URL=http://$R:8001"; then
  echo "Already connected"
else
  image=$(sudo docker inspect -f '{{.Image}}' $API)
  (umask 077; cp .env .env.before-r)
  sed -i '/^HEC_R_SERVICE_URL=/d' .env
  printf '\nHEC_R_SERVICE_URL=http://%s:8001\n' "$R" >> .env
  if exists $API-old; then sudo docker rm -f $API-old >/dev/null; fi
  sudo docker stop $API >/dev/null; sudo docker rename $API $API-old
  up=no
  if sudo docker run -d --name $API --restart unless-stopped --env-file .env \
       --network hec-net -p 127.0.0.1:8000:8080 "$image" >/dev/null; then
    for i in $(seq 1 30); do
      if curl -fsS http://127.0.0.1:8000/v1/health >/dev/null 2>&1; then up=yes; break; fi; sleep 2
    done
  fi
  if [ $up = no ]; then
    sudo docker logs --tail 20 $API 2>&1 || true
    sudo docker rm -f $API >/dev/null 2>&1 || true
    cp .env.before-r .env
    sudo docker rename $API-old $API; sudo docker start $API >/dev/null
    fail "the middleware did not start with R; the old one was restored"
  fi
fi
ready=$(curl -sS http://127.0.0.1:8000/v1/ready || true); echo "Ready: $ready"
echo "$ready" | grep -Eq '"r_service": ?true' || fail "the middleware is running but cannot reach R"

echo "==> 5/5 Creating the first forecast (several minutes)"
out=$(sudo docker exec $API python -m app.jobs nightly </dev/null) || fail "the nightly job crashed"
echo "$out"
echo "Ready: $(curl -sS http://127.0.0.1:8000/v1/ready || true)"
echo "$out" | grep -A1 '"r_batch"' | grep -q '"success"' || fail "R is connected, but its forecast job failed (see r_batch above)"
echo; echo "DONE: R is deployed and connected to the middleware."
REMOTE
