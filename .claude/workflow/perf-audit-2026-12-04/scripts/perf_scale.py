"""Places list at growing sizes, with a simulated 5 ms database round trip:
today's code, and the same request with categories loaded in one extra query
(patched in memory only; no source file is changed).

usage: perf_scale.py N [fixed]
"""
import os
import sys

S = os.path.dirname(os.path.abspath(__file__))
src = open(S + '/perf_sweep.py', encoding='utf-8').read()
head = src[:src.index("only = os.environ.get('ONLY')")]
N = int(sys.argv[1])
fixed = len(sys.argv) > 2 and sys.argv[2] == 'fixed'
sys.argv = ['perf_sweep.py', str(N), '5']
exec(compile(head, 'head', 'exec'))
from sqlalchemy.orm import selectinload  # noqa: E402

if fixed:
    from sqlalchemy.orm import Session as _S

    @event.listens_for(m.SessionLocal, 'do_orm_execute')
    def _eager(st):
        if st.is_select and not st.is_relationship_load and not st.is_column_load                 and st.bind_mapper is not None and st.bind_mapper.class_ is m.Place:
            st.statement = st.statement.options(selectinload(m.Place.categories))
trace = []


@event.listens_for(m.engine, 'before_cursor_execute')
def _t(conn, cur, stmt, params, ctx, many):
    trace.append(' '.join(stmt.split())[:110])


def one(label, path, tok, params=None, invalidate=False):
    main._RATE_STORES and [s.clear() for s in main._RATE_STORES.values()]
    if invalidate:
        m._invalidate_places_cache()
    trace.clear()
    count[:] = [0, 0.0]
    t = time.perf_counter()
    r = c.get(path, params=params, headers={'Authorization': f'Bearer {tok}'} if tok else {})
    ms = (time.perf_counter() - t) * 1000
    print(f'N={N:6} {"FIXED" if fixed else "today":5} {label:34} {r.status_code} queries={count[0]:6} ms={ms:9.0f} kb={len(r.content)/1024:8.0f}', flush=True)


c.get('/')
import sqlalchemy  # noqa: E402,F401

one('guest places, cold cache', '/api/app/places', None, None, True)
one('signed-in places (every time)', '/api/app/places', utok, {'email': email})
one('signed-in places (again)', '/api/app/places', utok, {'email': email})
one('admin places list', '/api/admin/places', atok)
trace.clear(); count[:] = [0, 0.0]
_db = m.SessionLocal(); t = time.perf_counter()
m._plan_place_rows(_db, (55, 58, -4, 0)); _db.close()
print(f'N={N:6} {"FIXED" if fixed else "today":5} trip planner: load spots in area     queries={count[0]:6} ms={(time.perf_counter()-t)*1000:9.0f}', flush=True)
if N <= 400:
    one('progress, coins pending', f'/api/app/users/{email}/progress', utok)
    _db = m.SessionLocal(); v = m._lock_vault(_db); v.coins = 10**7; m._seal_vault(v); _db.commit(); _db.close()
    one('progress, first settle', f'/api/app/users/{email}/progress', utok)
    one('progress, settled', f'/api/app/users/{email}/progress', utok)
    one('Connect discover', '/api/connect/discover', utok, {'email': email})
    one('Connect search', '/api/connect/search', utok, {'email': email, 'q': 'user'})
sys.stdout.flush(); os._exit(0)
