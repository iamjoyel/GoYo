"""Call every GET route of the backend against a scratch SQLite file holding N
places, and record queries, time and size. No production access: every
dangerous variable is overridden before `main` is imported.

usage: perf_sweep.py N [simulated_db_roundtrip_ms]
"""
import json
import os
import random
import re
import sys
import tempfile
import time

N = int(sys.argv[1])
RTT = float(sys.argv[2]) / 1000 if len(sys.argv) > 2 else 0
BACKEND = 'O:/GoYo App/backend'
tmp = tempfile.mkdtemp(prefix='goyo_perf_').replace('\\', '/')
os.environ.update({
    'GOYO_DATABASE_URL': f'sqlite:///{tmp}/perf.db', 'GOYO_RESEND_API_KEY': '', 'GOYO_SEED_SAMPLE': '0',
    'WEB_CONCURRENCY': '1', 'GOYO_JWT_SECRET': 'perf-local-only-secret', 'GOYO_COIN_SECRET': 'perf-local-only-coin',
    'GOYO_NEARBY_DEV_CA': '1', 'GOYO_FCM_SERVICE_ACCOUNT_B64': '', 'GOYO_CF_ZONE_ID': '', 'GOYO_CF_PURGE_TOKEN': '',
    'GOYO_PHOTO_CLIP': '0'})
for k in ('ENDPOINT', 'ACCESS_KEY_ID', 'SECRET_ACCESS_KEY', 'BUCKET', 'PUBLIC_BASE'):
    os.environ['GOYO_R2_' + k] = ''
for k in ('GOYO_NEARBY_CA_SEED', 'GOYO_NEARBY_POP_SEED'):
    os.environ[k] = ''
sys.path.insert(0, BACKEND)
os.chdir(tmp)

import urllib.request  # noqa: E402


def _no_net(*a, **k):
    raise OSError('network off in the benchmark')


urllib.request.urlopen = _no_net
import main  # noqa: E402

assert 'sqlite' in str(main.engine.url) and not main._USE_R2
from fastapi.testclient import TestClient  # noqa: E402
from sqlalchemy import event  # noqa: E402

m = main
random.seed(7)
now = '2026-12-01T10:00:00'
db = m.SessionLocal()
cats = [m.Category(name=f'Cat {i}', icon_name='x', default_spending_minutes=60, points=10) for i in range(20)] \
    if db.query(m.Category).count() < 10 else []
db.add_all(cats)
db.commit()
cats = db.query(m.Category).all()
U = max(20, N // 4)


def make(cls, **kw):
    cols = {c.key for c in cls.__table__.columns}
    return cls(**{k: v for k, v in kw.items() if k in cols})


users = [make(m.User, user_name=f'user{i}', email=f'user{i}@perf.test', password='x', role='User', status='Active',
              joined='2026-01-01', first_name='A', last_name='B', dob='1990-01-01') for i in range(U)]
admin = make(m.User, user_name='padmin', email='padmin@perf.test', password='x', role='Admin', status='Active',
             joined='2026-01-01')
db.add_all(users + [admin])
db.commit()
desc = 'A quiet viewpoint above the old town with a walk back through the gardens. ' * 5
places = []
for i in range(N):
    p = make(m.Place, latitude=55.8 + (i // 250) * 0.0013 + random.random() * 1e-4,
             longitude=-3.4 + (i % 250) * 0.0013 + random.random() * 1e-4, place_name=f'Spot number {i}',
             image_url=f'/uploads/{i:032x}.jpg', description=desc[:372], rating=4.2, num_ratings=3, seed_rating=0,
             seed_count=0, status='approved', is_paid=False, created_at=now, opening_time='09:00',
             closing_time='17:00')
    p.categories = random.sample(cats, 1 if random.random() < .8 else 2)
    places.append(p)
db.add_all(places)
db.commit()
me = users[0]
for i, p in enumerate(places[:N // 2]):
    db.add(make(m.PlaceVisit, user_id=me.id, owner_state='owned', user_email=me.email, place_id=p.id, visited_at=now,
                lat=p.latitude, lon=p.longitude, points_awarded=10))
    db.add(make(m.SavedPlace, user_id=me.id, owner_state='owned', user_email=me.email, place_id=p.id))
    db.add(make(m.PlaceRating, user_id=me.id, owner_state='owned', user_email=me.email, place_id=p.id, rating=4.0))
for i, u in enumerate(users):
    p = places[i % N]
    db.add(make(m.PlaceVisit, user_id=u.id, owner_state='owned', user_email=u.email, place_id=places[-1 - i % N].id,
                visited_at=now, points_awarded=10))
    db.add(make(m.VisitPhoto, user_id=u.id, owner_state='owned', user_email=u.email, place_id=places[0].id,
                image_url=f'/uploads/v{i:030x}.jpg', created_at=now))
    db.add(make(m.ConnectProfile, user_id=u.id, user_email=u.email, email=u.email, display_name=u.user_name,
                name=u.user_name, bio='hello', gender='other', dob='1990-01-01', age=30, home_lat=55.9, home_lon=-3.2, discoverable=True, shadowbanned=False, trust_score=100.0))
db.commit()
pid, uid, email = places[0].id, me.id, me.email
for u in (me, admin):
    db.refresh(u)
utok = m.create_session_token(me.email, me.token_version or 0, uid=me.id, es=getattr(me, 'email_since', None)) \
    if hasattr(me, 'token_version') else m.create_session_token(me.email, 0, uid=me.id)
atok = m.create_session_token(admin.email, getattr(admin, 'token_version', 0) or 0, amr='otp', uid=admin.id)
db.close()

count = [0, 0.0]


@event.listens_for(m.engine, 'before_cursor_execute')
def _b(conn, cur, stmt, params, ctx, many):
    ctx._t = time.perf_counter()
    count[0] += 1
    if RTT:
        time.sleep(RTT)


@event.listens_for(m.engine, 'after_cursor_execute')
def _a(conn, cur, stmt, params, ctx, many):
    count[1] += time.perf_counter() - ctx._t


c = TestClient(m.app, raise_server_exceptions=False)
subst = {'place_id': pid, 'user_id': uid, 'email': email, 'match_id': 1, 'photo_id': 1}
query = {'/api/app/places/fuzzy': {'q': 'spot', 'email': email},
         '/api/app/places/in-bounds': {'south': 55, 'north': 58, 'west': -4, 'east': 0}}
out = []


def call(label, path, tok, params=None):
    best = None
    main._RATE_STORES and [s.clear() for s in main._RATE_STORES.values()]
    for attempt in range(2):
        m._invalidate_places_cache() if attempt == 0 else None
        count[:] = [0, 0.0]
        t = time.perf_counter()
        r = c.get(path, params=params, headers={'Authorization': f'Bearer {tok}'} if tok else {})
        row = dict(label=label, status=r.status_code, q=count[0], db=round(count[1] * 1000, 1),
                   ms=round((time.perf_counter() - t) * 1000, 1), kb=round(len(r.content) / 1024, 1))
        if best is None:
            best = row
        else:
            best['q2'], best['ms2'] = row['q'], row['ms']
    out.append(best)


only = os.environ.get('ONLY')
c.get('/')
call('guest /api/app/places', '/api/app/places', None)
call('user  /api/app/places?email', '/api/app/places', utok, {'email': email})
call('user  places?email&limit=20', '/api/app/places', utok, {'email': email, 'limit': 20})
if not only:
    seen = set()
    for r in m.app.routes:
        path = getattr(r, 'path', '')
        if 'GET' not in (getattr(r, 'methods', None) or ()) or not path.startswith('/api') or path in seen:
            continue
        seen.add(path)
        if path == '/api/app/places':
            continue
        p = path
        for k in re.findall(r'{(\w+)(?::\w+)?}', path):
            p = re.sub(r'{' + k + r'(:\w+)?}', str(subst.get(k, 1)), p)
        params = dict(query.get(path, {}))
        names = {q.name for q in r.dependant.query_params}
        for nm in ('email', 'user_email'):
            if nm in names:
                params.setdefault(nm, email)
        tok = atok if '/admin/' in path else utok
        if '/admin/' in path:
            params.pop('email', None)
        call('GET ' + path, p, tok, params)
json.dump(out, open(f'{BACKEND}/../.claude/perf_sweep_{N}.json' if False else f'{os.path.dirname(os.path.abspath(sys.argv[0]))}/sweep_{N}_{int(RTT*1000)}.json', 'w'))
for o in out[:3]:
    print(o)
print(len(out), 'routes')
sys.stdout.flush(); os._exit(0)
