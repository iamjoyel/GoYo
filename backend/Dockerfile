# GoYo backend — production image.
# Build:  docker build -t goyo-backend backend/
# Run:    docker run -p 8000:8000 -v goyo-data:/app/data goyo-backend
# Pinned to a digest, not just a tag (audit 2026-10-31, finding 24): a tag moves, so the
# same Dockerfile built a different image next month with nobody having chosen it. The
# digest is the multi-platform index, so amd64 and arm64 both resolve from it. Dependabot
# (.github/dependabot.yml) proposes the next one as a pull request that builds first.
FROM python:3.13-slim@sha256:168d3a5d10f2152f8e8d77b6843ac82c22a846cfefeef7afdf9aa630404e82a7

# opencv-python-headless needs libglib even without a display.
RUN apt-get update \
    && apt-get install -y --no-install-recommends libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# The app runs as an unprivileged user, not root (audit 2026-10-31, finding 24), so code
# running inside the container does not run as root there. It owns /app and nothing else,
# and /app is where everything the server writes lands: uploads/ and coin_secret.key,
# each only when the bucket or GOYO_COIN_SECRET is not configured, and goyo.db, which
# only the SQLite development default creates. HOME is /app too, so a library that
# caches under ~ finds somewhere it may write. Created after pip, which needs root.
RUN useradd --system --uid 10001 --home-dir /app --shell /usr/sbin/nologin goyo \
    && chown goyo:goyo /app

# Every module, not just main.py. This copied a single file until key_service
# was split out and the image shipped without it — the container started, every
# worker died on the import, and the API served 502 until it was noticed. A
# glob costs nothing and cannot go stale the next time a module is added.
COPY --chown=goyo:goyo *.py .

# ...except a glob does not match a DIRECTORY, so when the itinerary planner
# moved into a package the image shipped without it and produced exactly the
# same outage: container up, every worker dead on `import itinerary`, 502s.
# Package directories must be listed. Add the next one here too.
COPY --chown=goyo:goyo itinerary/ ./itinerary/
# Every package needs its own COPY: `COPY *.py .` takes the top-level modules
# and nothing else, so adding knowledge/ without this line built an image whose
# main.py imported a module that was not in it, and every worker died on start.
COPY --chown=goyo:goyo knowledge/ ./knowledge/
# main.py imports trails/ at startup (the hiking-route summary and the OSM
# import), so it is the same outage again without this line.
COPY --chown=goyo:goyo trails/ ./trails/
# Same again for social/ (group rules, and what a shared trip may carry).
COPY --chown=goyo:goyo social/ ./social/
# The photo safety model image_safety.py loads (not a package, but the same
# lesson: left out, every upload would be held as "check unavailable").
COPY --chown=goyo:goyo models/ ./models/

USER goyo

# goyo.db / uploads / coin_secret.key land in the working directory —
# mount a volume over /app/data and run from there to persist state.
EXPOSE 8000

# Worker count comes from WEB_CONCURRENCY, defaulting to ONE.
#
# This used to hardcode --workers 2, which silently overrode the
# WEB_CONCURRENCY already set in .env -- so the knob existed and did nothing.
# One is the right default here: each worker is a full copy of the app, and on
# the 956 MB instance two of them was what drove the box into swap and got the
# container OOM-killed. Raise it on a machine with the memory to spare.
#
# exec form via sh so ${WEB_CONCURRENCY} expands; exec so uvicorn keeps PID 1
# and still receives Docker's stop signal.
#
# --proxy-headers / --forwarded-allow-ips is not optional here. Uvicorn trusts
# X-Forwarded-For only from 127.0.0.1 by default, and Caddy reaches us over a
# docker bridge from some other address -- so request.client.host was Caddy's
# container IP for every request on earth. That made the per-IP auth limiter
# (AccessGuardMiddleware, 15/min) a single global bucket: one client sending 15
# requests a minute locked every user out of login, signup and code
# verification. It also wrote that one constant into login_events.ip_address
# and every audit row, so "Login & security" device history showed a value that
# meant nothing. Allowing * is safe precisely because Caddy is the sole public
# entrypoint -- nothing else can reach this port to forge the header.
CMD ["sh", "-c", "exec uvicorn main:app --host 0.0.0.0 --port 8000 --proxy-headers --forwarded-allow-ips='*' --workers ${WEB_CONCURRENCY:-1}"]
