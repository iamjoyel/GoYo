"""A server pointed at a managed database refuses to start on settings that fail open.

Security audit 2026-10-31, finding 3. Four settings were safe only if somebody
remembered them, and each failed OPEN when missing:

  * GOYO_JWT_SECRET fell back to a string in the source. The source ships inside the
    backend image, so a server that lost the variable would sign sessions with a key
    anyone could read: a forged admin session.
  * GOYO_KEY_WRAP_SECRET fell back the same way, which makes every Connect chat key
    unwrappable.
  * GOOGLE_CLIENT_IDS empty meant the audience check was skipped, so a Google ID token
    issued to ANY app signed in.
  * GOYO_SEED_SAMPLE defaulted to ON, which creates sample users, an Admin with a known
    password among them.

A server whose database is not SQLite is a production server. For one, the process now
refuses to start, BEFORE touching the database, and says which setting and why (never
its value). Local development and the test suite use SQLite and keep their defaults.

Same DB hazard as test_app_security.py: import `main` only after
GOYO_DATABASE_URL points at a scratch file.
"""
import importlib
import os
import subprocess
import sys
import tempfile

import pytest

_BACKEND = os.path.dirname(os.path.abspath(__file__))
_SCRATCH_DB = os.path.join(_BACKEND, "_test_production_config.db")
for _suffix in ("", "-wal", "-shm"):
    try:
        os.remove(_SCRATCH_DB + _suffix)
    except (FileNotFoundError, PermissionError):
        pass

os.environ.setdefault("GOYO_DATABASE_URL", f"sqlite:///{_SCRATCH_DB}")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, _BACKEND)
import main  # noqa: E402

MANAGED_DB = "postgresql+psycopg2://user:pass@db.example.test:5432/goyo"
GOOD = {
    "GOYO_JWT_SECRET": "j" * 48,
    "GOYO_KEY_WRAP_SECRET": "w" * 48,
    "GOOGLE_CLIENT_IDS": "123-abc.apps.googleusercontent.com",
    "GOYO_SEED_SAMPLE": "0",
}


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(_SCRATCH_DB + suffix)
        except (FileNotFoundError, PermissionError):
            pass


def _problems(url=MANAGED_DB, **overrides):
    """production_config_problems for GOOD with some settings changed; a value of
    None removes the setting."""
    env = {**GOOD, **overrides}
    env = {k: v for k, v in env.items() if v is not None}
    return main.production_config_problems(env, url)


# -- the rule itself ---------------------------------------------------------

def test_sqlite_is_development_and_keeps_its_defaults():
    assert main.production_config_problems({}, "sqlite:///./dev.db") == []


def test_a_properly_configured_managed_database_is_accepted():
    assert _problems() == []


def test_seeding_left_unset_is_off():
    assert _problems(GOYO_SEED_SAMPLE=None) == []


@pytest.mark.parametrize("overrides, name", [
    ({"GOYO_JWT_SECRET": None}, "GOYO_JWT_SECRET"),
    ({"GOYO_JWT_SECRET": ""}, "GOYO_JWT_SECRET"),
    ({"GOYO_JWT_SECRET": main._JWT_DEV_DEFAULT}, "GOYO_JWT_SECRET"),
    ({"GOYO_JWT_SECRET": "x" * 31}, "GOYO_JWT_SECRET"),
    ({"GOYO_KEY_WRAP_SECRET": None}, "GOYO_KEY_WRAP_SECRET"),
    ({"GOYO_KEY_WRAP_SECRET": main.key_service._WRAP_DEV_DEFAULT},
     "GOYO_KEY_WRAP_SECRET"),
    ({"GOYO_KEY_WRAP_SECRET": "x" * 31}, "GOYO_KEY_WRAP_SECRET"),
    ({"GOOGLE_CLIENT_IDS": None}, "GOOGLE_CLIENT_IDS"),
    ({"GOOGLE_CLIENT_IDS": " , ,"}, "GOOGLE_CLIENT_IDS"),
    ({"GOYO_SEED_SAMPLE": "1"}, "GOYO_SEED_SAMPLE"),
    ({"GOYO_SEED_SAMPLE": ""}, "GOYO_SEED_SAMPLE"),   # main reads "" as ON
], ids=["jwt-missing", "jwt-empty", "jwt-default", "jwt-short",
        "wrap-missing", "wrap-default", "wrap-short",
        "google-missing", "google-only-commas",
        "seed-on", "seed-empty"])
def test_each_unsafe_setting_is_refused_and_named(overrides, name):
    found = _problems(**overrides)
    assert len(found) == 1 and name in found[0], found


def test_every_problem_is_reported_at_once():
    found = main.production_config_problems(
        {"GOYO_SEED_SAMPLE": "1"}, MANAGED_DB)
    assert len(found) == 4


def test_a_problem_never_contains_the_value_it_rejects():
    short = "distinct-but-too-short-secret"
    found = _problems(GOYO_JWT_SECRET=short, GOYO_KEY_WRAP_SECRET=short)
    assert found and not any(short in line for line in found)


# -- the rule at import time, in a fresh interpreter (what a worker is) -------

def _import_main(database_url, drop=()):
    """`import main` in a FRESH interpreter, with every live service blanked.

    The settings under test are blanked, not removed: load_dotenv() never overrides a
    variable that is already set, so a developer's real backend/.env cannot refill
    them. `drop` removes one that must be genuinely unset. cwd is a temp directory so
    uploads/ and coin_secret.key land there, not in the repo.
    """
    with tempfile.TemporaryDirectory() as tmp:
        env = dict(os.environ)
        env.update({
            "GOYO_DATABASE_URL": database_url
            or "sqlite:///" + os.path.join(tmp, "probe.db").replace("\\", "/"),
            "GOYO_JWT_SECRET": "", "GOYO_KEY_WRAP_SECRET": "",
            "GOOGLE_CLIENT_IDS": "", "GOYO_RESEND_API_KEY": "",
            "GOYO_FCM_SERVICE_ACCOUNT_B64": "", "PYTHONPATH": _BACKEND,
        })
        for r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
                   "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
                   "GOYO_R2_PUBLIC_BASE"):
            env[r2] = ""
        for name in drop:
            env.pop(name, None)
        code = "import main; print('SEED', main.SEED_SAMPLE_DATA)"
        return subprocess.run([sys.executable, "-c", code], cwd=tmp,
                              capture_output=True, text=True, timeout=300,
                              env=env)


def test_a_managed_database_with_missing_secrets_does_not_start():
    # An address nothing listens on: refusing must happen BEFORE any connection, so
    # a bad configuration cannot half-migrate a real database.
    result = _import_main("postgresql+psycopg2://nobody:nopass@127.0.0.1:1/none")
    output = result.stdout + result.stderr
    assert result.returncode != 0
    assert "refusing to start" in output
    for name in ("GOYO_JWT_SECRET", "GOYO_KEY_WRAP_SECRET", "GOOGLE_CLIENT_IDS"):
        assert name in output
    assert "OperationalError" not in output, "it reached the database"


def test_local_development_still_starts_with_nothing_set_and_seeding_is_off():
    result = _import_main(None, drop=("GOYO_SEED_SAMPLE",))
    assert result.returncode == 0, result.stderr[-2000:]
    assert "SEED False" in result.stdout


# -- the seeded admin has no known password ----------------------------------

def test_seed_admin_has_no_known_default_password(monkeypatch):
    monkeypatch.delenv("GOYO_ADMIN_PASSWORD", raising=False)
    import seed_admin
    importlib.reload(seed_admin)
    assert seed_admin.ADMIN_PW not in ("", "admin")
    assert len(seed_admin.ADMIN_PW) >= 16
