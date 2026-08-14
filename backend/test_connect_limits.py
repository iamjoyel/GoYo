"""Daily like budgets, opaque handles, and the spray-liking signal.

These three landed together because they are the same concern from different
angles: who can reach whom, how often, and whether the app can tell a read
profile from a reflex.
"""
import os
import sys
from datetime import datetime, timedelta

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_limits.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402


def _fresh_db():
    db = main.SessionLocal()
    for model in (main.SwipeAction, main.ConnectProfile, main.User):
        db.query(model).delete()
    db.commit()
    return db


def _user(db, email, name):
    db.add(main.User(user_name=name, email=email, password="x", role="User",
                     status="Active", joined="2026-01-01"))
    db.commit()
    u = db.query(main.User).filter(main.User.email == email).first()
    db.add(main.ConnectProfile(user_email=email, display_name=name, age=30,
                               gender="other", home_lat=1, home_lon=1,
                               discoverable=True, shadowbanned=False,
                               user_id=u.id, created_at=main._now_str()))
    db.commit()
    return db.query(main.ConnectProfile).filter(
        main.ConnectProfile.user_email == email).first()


def test_public_id_is_stable_and_not_the_email():
    db = _fresh_db()
    p = _user(db, "ada@x.com", "ada")
    first = main._public_id_for(db, p)
    assert first, "a handle must be minted on first use"
    assert "@" not in first, "the handle must not be derived from the address"
    assert main._public_id_for(db, p) == first, "handles must be stable"
    assert main._email_for_public_id(db, first) == "ada@x.com"
    assert main._email_for_public_id(db, "nonsense") is None
    db.close()


def test_discovery_payload_carries_no_email():
    db = _fresh_db()
    p = _user(db, "ada@x.com", "ada")
    entry = main._discovery_profile(db, p)
    assert "email" not in entry, "discovery must not hand out addresses"
    assert entry["id"], "…but must hand out something to act on"
    # The owner's own view still needs it — that is their own address.
    assert "email" in main._public_profile(db, p, is_owner=True)
    db.close()


def test_search_budget_is_smaller_than_the_deck_and_separate():
    db = _fresh_db()
    _user(db, "ada@x.com", "ada")
    assert main.DAILY_LIKE_LIMIT["search"] < main.DAILY_LIKE_LIMIT["deck"], \
        "a like aimed at a named person should be scarcer than a deck swipe"

    for i in range(main.DAILY_LIKE_LIMIT["search"]):
        db.add(main.SwipeAction(swiper_email="ada@x.com",
                                target_email=f"t{i}@x.com", action="like",
                                created_at=main._now_str(), source="search"))
    db.commit()

    assert main._like_budget(db, "ada@x.com", "search")["remaining"] == 0
    # Spending the search budget must not touch the deck budget.
    deck = main._like_budget(db, "ada@x.com", "deck")
    assert deck["remaining"] == main.DAILY_LIKE_LIMIT["deck"]
    db.close()


def test_passes_do_not_consume_the_budget():
    db = _fresh_db()
    _user(db, "ada@x.com", "ada")
    for i in range(20):
        db.add(main.SwipeAction(swiper_email="ada@x.com",
                                target_email=f"p{i}@x.com", action="pass",
                                created_at=main._now_str(), source="deck"))
    db.commit()
    budget = main._like_budget(db, "ada@x.com", "deck")
    assert budget["used"] == 0, "saying no costs nothing; only reaching someone does"
    db.close()


def test_yesterdays_likes_do_not_count_against_today():
    db = _fresh_db()
    _user(db, "ada@x.com", "ada")
    yesterday = (datetime.now() - timedelta(days=1)).strftime("%Y-%m-%d %H:%M:%S")
    for i in range(main.DAILY_LIKE_LIMIT["search"] + 5):
        db.add(main.SwipeAction(swiper_email="ada@x.com",
                                target_email=f"y{i}@x.com", action="like",
                                created_at=yesterday, source="search"))
    db.commit()
    budget = main._like_budget(db, "ada@x.com", "search")
    assert budget["remaining"] == main.DAILY_LIKE_LIMIT["search"], \
        "the budget is daily — yesterday must not bleed into today"
    db.close()


def test_star_counts_as_a_like():
    db = _fresh_db()
    _user(db, "ada@x.com", "ada")
    db.add(main.SwipeAction(swiper_email="ada@x.com", target_email="s@x.com",
                            action="star", created_at=main._now_str(),
                            source="deck"))
    db.commit()
    assert main._like_budget(db, "ada@x.com", "deck")["used"] == 1, \
        "a priority like reaches someone just as a like does"
    db.close()


def test_considered_dwell_threshold_is_a_readable_duration():
    # Guards against someone 'tuning' this to a value that would flag everyone.
    assert 500 <= main.CONSIDERED_DWELL_MS <= 5000
