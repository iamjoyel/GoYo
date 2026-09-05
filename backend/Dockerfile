# GoYo backend — production image.
# Build:  docker build -t goyo-backend backend/
# Run:    docker run -p 8000:8000 -v goyo-data:/app/data goyo-backend
FROM python:3.13-slim

# opencv-python-headless needs libglib even without a display.
RUN apt-get update \
    && apt-get install -y --no-install-recommends libglib2.0-0 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Every module, not just main.py. This copied a single file until key_service
# was split out and the image shipped without it — the container started, every
# worker died on the import, and the API served 502 until it was noticed. A
# glob costs nothing and cannot go stale the next time a module is added.
COPY *.py .

# ...except a glob does not match a DIRECTORY, so when the itinerary planner
# moved into a package the image shipped without it and produced exactly the
# same outage: container up, every worker dead on `import itinerary`, 502s.
# Package directories must be listed. Add the next one here too.
COPY itinerary/ ./itinerary/
# Every package needs its own COPY: `COPY *.py .` takes the top-level modules
# and nothing else, so adding knowledge/ without this line built an image whose
# main.py imported a module that was not in it, and every worker died on start.
COPY knowledge/ ./knowledge/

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
CMD ["sh", "-c", "exec uvicorn main:app --host 0.0.0.0 --port 8000 --workers ${WEB_CONCURRENCY:-1}"]
