#!/usr/bin/env bash
# Rotate one or more secrets in backend/.env — locally AND on the production
# VM — without any value appearing in shell history, a log, an argument list,
# or a chat transcript.
#
#   ./scripts/rotate-env-secret.sh GOYO_RESEND_API_KEY
#   ./scripts/rotate-env-secret.sh GOYO_R2_ACCESS_KEY_ID GOYO_R2_SECRET_ACCESS_KEY
#
# Pass several names when a credential is really a PAIR: an R2 token is an
# access-key id plus a secret, and rotating them one at a time would leave the
# server briefly holding a new id with an old secret — every upload failing in
# between. All values are collected first, applied together, and the backend
# is restarted once at the end.
#
# Create the NEW credential at the provider first; revoke the OLD one only
# after this reports success.
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <ENV_VAR_NAME> [ENV_VAR_NAME ...]" >&2
  echo "  e.g. $0 GOYO_RESEND_API_KEY" >&2
  echo "       $0 GOYO_R2_ACCESS_KEY_ID GOYO_R2_SECRET_ACCESS_KEY" >&2
  exit 1
fi
KEYS=("$@")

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

# Collect every value up front, so a typo on the second prompt doesn't leave
# the config half-rotated.
declare -A VALUES
for k in "${KEYS[@]}"; do
  read -r -s -p "New value for $k (input hidden): " v
  echo
  if [[ -z "$v" ]]; then
    echo "Empty value — aborted, nothing changed." >&2
    exit 1
  fi
  VALUES["$k"]="$v"
done

# python does the edit so the value is never a shell argument (arguments are
# visible in `ps` to any other user on the box).
rewrite_local() {     # rewrite_local <KEY>
  KEY="$1" VALUE="${VALUES[$1]}" "$PY_BIN" - "$LOCAL_ENV" <<'PY'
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

rewrite_remote() {    # rewrite_remote <KEY>   (value over stdin, never argv)
  ssh -i "$VM_KEY" "$VM_HOST" "KEY='$1' python3 -c \"
import os,re,pathlib,sys
key=os.environ['KEY']; value=sys.stdin.read().strip()
p=pathlib.Path.home()/'GoYo/backend/.env'
t=p.read_text(); line=key+'='+value
if re.search(r'^'+re.escape(key)+r'=.*\$', t, flags=re.M):
    t=re.sub(r'^'+re.escape(key)+r'=.*\$', lambda _m: line, t, flags=re.M); print('  replaced '+key)
else:
    t=t.rstrip('\n')+'\n'+line+'\n'; print('  appended '+key)
p.write_text(t)
\"" <<<"${VALUES[$1]}"
}

echo "local:"
if [[ -f "$LOCAL_ENV" ]]; then
  for k in "${KEYS[@]}"; do rewrite_local "$k"; done
else
  echo "  (no local backend/.env — skipped)"
fi

echo "production VM:"
for k in "${KEYS[@]}"; do rewrite_remote "$k"; done

echo "restarting the backend:"
ssh -i "$VM_KEY" "$VM_HOST" \
  'cd ~/GoYo && docker compose up -d 2>&1 | tail -2' </dev/null

echo "health check:"
code=$(curl -s -o /dev/null -w '%{http_code}' https://api.goyonders.com/api/app/categories)
echo "  categories: HTTP $code   (a DB read — proves the database URL works)"
if [[ "$code" == "200" ]]; then
  echo
  echo "Done. Now revoke the OLD credential at the provider."
  case " ${KEYS[*]} " in
    *GOYO_R2_*)
      echo "NOTE: this health check does NOT exercise R2 — it only reads the"
      echo "      database. Confirm uploads separately (change a profile photo"
      echo "      in the app) before deleting the old R2 token." ;;
  esac
else
  echo "  API not healthy — investigate before revoking the old credential." >&2
  exit 1
fi
