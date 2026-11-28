# Executed as root inside the fixed environment's SSM document.
set -euo pipefail
umask 077
[[ ${SSM_ImageTag:-} =~ ^[0-9a-f]{40}$ ]] || { echo 'Invalid image tag.' >&2; exit 2; }
case "$PULSE_ENVIRONMENT" in
  prod) project=mini-uptime-monitor; directory=/home/ec2-user/mini-uptime-monitor; port=8081 ;;
  dev) project=pulse-dev; directory=/home/ec2-user/pulse-dev; port=8082 ;;
  *) echo 'Invalid fixed environment.' >&2; exit 2 ;;
esac
export AWS_REGION=eu-north-1 AWS_DEFAULT_REGION=eu-north-1 AWS_PAGER=''
registry=944464821297.dkr.ecr.eu-north-1.amazonaws.com
export APP_IMAGE="$registry/mini-uptime-monitor:$SSM_ImageTag"

# Serialize both environments with the existing backup and deployment processes.
exec 9>/var/lock/mini-uptime-monitor-deploy.lock
flock -w 120 9 || { echo 'Another operation holds the deployment lock.' >&2; exit 1; }
work=$(mktemp -d /var/tmp/pulse-deploy.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
export DOCKER_CONFIG="$work/docker"
mkdir -p "$DOCKER_CONFIG"
aws ecr get-login-password --region "$AWS_REGION" |
  docker login --username AWS --password-stdin "$registry"
docker pull "$APP_IMAGE"

# Materialize only the requested environment's key. Never echo its value or place
# it in Docker environment variables, command arguments or Compose output.
aws secretsmanager get-secret-value --secret-id "pulse/$PULSE_ENVIRONMENT/session-key" \
  --region "$AWS_REGION" --query SecretString --output text > "$work/session-key"
python3 - "$work/session-key" <<'PY'
import pathlib, re, sys
if not re.fullmatch(r'[0-9a-f]{64}\n?', pathlib.Path(sys.argv[1]).read_text()):
    raise SystemExit('Session key must contain exactly 64 lowercase hexadecimal characters.')
PY
# Reject older images that ignore SECRET_KEY_FILE before changing live services.
docker run --rm --network none \
  --mount "type=bind,src=$work/session-key,dst=/run/session-key,readonly" \
  --user 0 -e SECRET_KEY_FILE=/run/session-key -e DATABASE_PATH=/tmp/preflight.db \
  "$APP_IMAGE" python -c 'from app import create_app; from pathlib import Path; import secrets; assert secrets.compare_digest(create_app().secret_key, Path("/run/session-key").read_text().strip()), "Image does not support managed session keys"'
install -d -m 700 "/var/lib/pulse/$PULSE_ENVIRONMENT"
install -m 400 -o 10001 -g 10001 "$work/session-key" "/var/lib/pulse/$PULSE_ENVIRONMENT/session-key"

# The document carries reviewed configuration; deployment does not download and
# execute a mutable script from the Internet.
export PULSE_PROJECT_DIR="$directory"
python3 - <<'PY'
import base64, json, os
from pathlib import Path
root = Path(os.environ['PULSE_PROJECT_DIR'])
root.mkdir(parents=True, exist_ok=True)
for name, content in json.loads(base64.b64decode(os.environ['PULSE_FILES_B64'])).items():
    if name not in ('compose.environment.yaml', 'Caddyfile'):
        raise SystemExit('Unexpected deployment file')
    (root / name).write_text(content)
PY
cd "$directory"
compose=(docker compose -p "$project" -f compose.environment.yaml --profile monitoring)
"${compose[@]}" config --quiet
previous=$(docker inspect --format '{{.Config.Image}}' "$project-web-1" 2>/dev/null || true)
if [[ -n "$previous" && "$previous" != "$APP_IMAGE" ]]; then
  printf '%s\n' "$previous" > "/var/lib/pulse/$PULSE_ENVIRONMENT/previous-image"
fi
started=$(date +%s)
"${compose[@]}" up -d --no-build --pull never
expected_id=$(docker image inspect --format '{{.Id}}' "$APP_IMAGE")
for service in web scheduler; do
  actual_id=$(docker inspect --format '{{.Image}}' "$project-$service-1")
  [[ "$actual_id" == "$expected_id" ]] || { echo "Wrong image for $service" >&2; exit 1; }
done

for attempt in {1..36}; do
  if curl --fail --silent --show-error --max-time 5 "http://127.0.0.1:$port/health" > /dev/null &&
     curl --fail --silent --show-error --max-time 5 "http://127.0.0.1:$port/health/monitoring" > /dev/null &&
     docker exec -i "$project-web-1" python - "$started" <<'PY'
import os, sqlite3, sys
with sqlite3.connect(os.environ['DATABASE_PATH'], timeout=2) as db:
    row = db.execute('SELECT completed_at FROM monitor_state WHERE id=1').fetchone()
sys.exit(0 if row and row[0] > float(sys.argv[1]) else 1)
PY
  then
    if [[ "$PULSE_ENVIRONMENT" == prod ]]; then
      curl --fail --silent --show-error --max-time 10 https://pulse-13-60-191-46.sslip.io/health > /dev/null
      curl --fail --silent --show-error --max-time 10 https://pulse-13-60-191-46.sslip.io/health/monitoring > /dev/null
    fi
    printf '%s\n' "$APP_IMAGE" > "/var/lib/pulse/$PULSE_ENVIRONMENT/current-image"
    echo "Deployment verified: environment=$PULSE_ENVIRONMENT; image=$SSM_ImageTag; fresh scheduler round; managed session key loaded."
    exit 0
  fi
  sleep 5
done
echo 'Deployment checks failed; inspect the environment. No automatic rollback.' >&2
exit 1
