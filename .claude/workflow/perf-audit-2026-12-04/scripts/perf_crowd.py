"""Does one worker freeze? A real uvicorn on a throwaway SQLite file, with each
query slowed to 6 ms like the live database. BACKEND = the code to test."""
import os, sys, time, threading, tempfile, statistics
B = sys.argv[1]; d = tempfile.mkdtemp()
os.environ.update(GOYO_DATABASE_URL="sqlite:///" + d.replace("\\", "/") + "/t.db", GOYO_SEED_SAMPLE="0",
                  GOYO_JWT_SECRET="x" * 40, GOYO_NEARBY_DEV_CA="1", GOYO_RESEND_API_KEY="")
for k in ("ENDPOINT", "ACCESS_KEY_ID", "SECRET_ACCESS_KEY", "BUCKET", "PUBLIC_BASE"):
    os.environ["GOYO_R2_" + k] = ""
sys.path.insert(0, B); os.chdir(d)
import main, uvicorn, httpx
from sqlalchemy import event, text
from fastapi import Depends
main.engine.pool._max_overflow = int(sys.argv[2])
print("pool", main.engine.pool.status())
with main.SessionLocal() as db:
    for i in range(60):
        db.add(main.User(user_name=f"u{i}", email=f"u{i}@hold.test", role="Admin" if i == 0 else "User", status="Active"))
    db.add(main.Place(id=1, latitude=1, longitude=1, place_name="P", status="approved", rating=0, num_ratings=0))
    db.commit()
    ids = {u.email: u.id for u in db.query(main.User)}
event.listen(main.engine, "before_cursor_execute", lambda *a: time.sleep(0.006))

@main.app.get("/slow")
def slow(db=Depends(main.get_db)):
    db.execute(text("select 1")); time.sleep(0.5); return {}

class R(main.BaseModel):
    a: int = 1
@main.app.get("/model", response_model=R)
def model(db=Depends(main.get_db)):
    db.execute(text("select 1")); time.sleep(0.05); return {}

@main.app.get("/outside", response_model=R)
def outside(db=Depends(main.get_db)):
    db.execute(text("select 1")); db.commit(); time.sleep(4); return {}

srv = uvicorn.Server(uvicorn.Config(main.app, port=8765, log_level="error"))
threading.Thread(target=srv.run, daemon=True).start()
while not srv.started: time.sleep(.05)
U = "http://127.0.0.1:8765"
def tok(e, **k): return {"Authorization": "Bearer " + main.create_session_token(e, 0, uid=ids[e], **k)}
adm = tok("u0@hold.test", amr="otp", auth_time=int(time.time()))
users = [tok(f"u{i}@hold.test") for i in range(1, 60)]
print("admin check:", httpx.get(U + "/api/admin/stats", headers=adm).status_code,
      "user check:", httpx.get(U + "/api/app/users/u1@hold.test/ratings", headers=users[0]).status_code)

def run(name, jobs, seconds):
    """`jobs` threads run at once while a trivial request is timed every 20 ms."""
    stop = time.time() + seconds; seen = []; codes = {}
    def work(f):
        with httpx.Client(timeout=40, verify=False) as c:
            while time.time() < stop:
                try: s = f(c).status_code
                except Exception as e: s = type(e).__name__
                codes[s] = codes.get(s, 0) + 1
    ts = [threading.Thread(target=work, args=(f,)) for f in jobs]
    [t.start() for t in ts]
    with httpx.Client(timeout=40, verify=False) as c:
        while time.time() < stop:
            t = time.perf_counter(); 
            try: c.get(U + "/")
            except httpx.TimeoutException: pass
            seen.append((time.perf_counter() - t) * 1000); time.sleep(.02)
    [t.join() for t in ts]
    seen.sort()
    print(f"{name:34} probe median {statistics.median(seen):7.1f} ms  95% {seen[int(len(seen)*.95)]:7.1f}  worst {seen[-1]:8.1f}  answers {codes}")

admin = lambda c: c.get(U + "/api/admin/users", headers=adm)
review = lambda c: c.put(U + "/api/admin/places/1/status", headers=adm, json={"status": "approved"})
slow = [lambda c: c.get(U + "/slow")] * 25
for n in (30, 60, 100):
    run(f"{n} callers, response_model", [lambda c: c.get(U + "/model")] * n, 5)
mix = [lambda c, h=users[i], e=f"u{i+1}@hold.test": c.get(f"{U}/api/app/users/{e}/ratings", headers=h) for i in range(55)]
run("60 model + 55 travellers + admin", [lambda c: c.get(U + "/model")] * 60 + mix + [admin, review], 6)
run("20 waiting on a slow service + 20", [lambda c: c.get(U + "/outside")] * 20 + mix[:20], 6)
os._exit(0)
