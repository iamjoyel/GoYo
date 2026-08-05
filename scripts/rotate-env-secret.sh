#!/usr/bin/env bash
# Rotate one secret in backend/.env — locally AND on the production VM —
# without the value ever appearing in a shell history, a log, an argument
# list, or a chat transcript.
#
#   ./scripts/rotate-env-secret.sh GOYO_RESEND_API_KEY
#
# It prompts for the value with echo off, writes it to both .env files,
# restarts the backend container and checks the API is still healthy.
# Create the NEW credential at the provider first; revoke the OLD one only
# after this reports success.
set -euo pipefail

KEY="${1:-}"
if [[ -z "$KEY" ]]; then
  echo "usage: $0 <ENV_VAR_NAME>   e.g. $0 GOYO_RESEND_API_KEY" >&2
  exit 1
fi

VM_HOST="${GOYO_VM_HOST:-ubuntu@79.72.82.113}"
VM_KEY="${GOYO_VM_SSH_KEY:-$HOME/Downloads/ssh-key-2026-07-26.key}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCAL_ENV="$REPO_ROOT/backend/.env"

# Find a Python that actually runs. On Windows `python3` is usually the
# Microsoft Store stub, which exists on PATH but exits with "Python was not
# found" — so probe each candidate rather than trusting `command -v`.
PY_BIN=""
for cand in python3 python py; do
  if command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'import sys' >/dev/null 2>&1; then
    PY_BIN="$cand"; break
  fi
done
if [[ -z "$PY_BIN" ]]; then
  echo "No working Python found (tried python3, python, py)." >&2
  exit 1
fi

read -r -s -p "New value for $KEY (input hidden): " VALUE
echo
if [[ -z "$VALUE" ]]; then
  echo "Empty value — aborted, nothing changed." >&2
  exit 1
fi

# python does the edit so the value is never a shell argument (arguments are
# visible in `ps` to any other user on the box).
rewrite() {           # rewrite <path>
  KEY="$KEY" VALUE="$VALUE" "$PY_BIN" - "$1" <<'PY'
import os, re, sys, pathlib
p = pathlib.Path(sys.argv[1])
key, value = os.environ["KEY"], os.environ["VALUE"]
text = p.read_text()
line = f"{key}={value}"
if re.search(rf"^{re.escape(key)}=.*$", text, flags=re.M):
    text = re.sub(rf"^{re.escape(key)}=.*$", lambda _m: line, text, flags=re.M)
    print(f"  replaced {key}")
else:
    text = text.rstrip("\n") + "\n" + line + "\n"
    print(f"  appended {key}")
p.write_text(text)
PY
}

echo "local:"
[[ -f "$LOCAL_ENV" ]] && rewrite "$LOCAL_ENV" || echo "  (no local backend/.env — skipped)"

echo "production VM:"
# The value travels over the existing SSH channel on stdin, not the command
# line, and is applied by the same python snippet on the far side.
KEY="$KEY" VALUE="$VALUE" ssh -i "$VM_KEY" "$VM_HOST" \
  "KEY='$KEY' python3 -c \"
import os,re,pathlib,sys
key=os.environ['KEY']; value=sys.stdin.read().strip()
p=pathlib.Path.home()/'GoYo/backend/.env'
t=p.read_text(); line=key+'='+value
if re.search(r'^'+re.escape(key)+r'=.*\$', t, flags=re.M):
    t=re.sub(r'^'+re.escape(key)+r'=.*\$', lambda _m: line, t, flags=re.M); print('  replaced '+key)
else:
    t=t.rstrip('\n')+'\n'+line+'\n'; print('  appended '+key)
p.write_text(t)
\"" <<<"$VALUE"

echo "restarting the backend:"
ssh -i "$VM_KEY" "$VM_HOST" \
  'cd ~/GoYo && docker compose up -d 2>&1 | tail -2' </dev/null

echo "health check:"
code=$(curl -s -o /dev/null -w '%{http_code}' https://api.goyonders.com/api/app/categories)
echo "  categories: HTTP $code"
[[ "$code" == "200" ]] && echo "Done — now revoke the OLD credential at the provider." \
                       || echo "API not healthy — investigate before revoking the old one." >&2
