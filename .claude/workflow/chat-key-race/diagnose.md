# Finding conversations that already split — read-only

Nothing here writes. Nothing here has been run against production.

## Why SQL alone cannot prove it
Each participant's copy of a chat key is sealed under their own master key
with a random nonce, so two copies of the SAME key never look alike in the
table. SQL can find the race's fingerprint; only opening the copies (which
needs `GOYO_KEY_WRAP_SECRET`) proves a split.

## 1. Candidates (Postgres, read-only)
Both rows written within a few seconds of each other is what the race leaves
behind. A legitimate second row is normally written when the other person
first opens the chat, later. A near-simultaneous legitimate open also lands
here, so these are candidates, not verdicts.

```sql
-- Read-only: matches whose two chat-key rows were written within 5 seconds.
SELECT m.id                                   AS match_id,
       ka.created_at                          AS key_a_created,
       kb.created_at                          AS key_b_created,
       (SELECT count(*) FROM connect_messages x
         WHERE x.match_id = m.id AND x.encrypted
           AND lower(x.sender_email) = lower(m.user_a)) AS sealed_by_a,
       (SELECT count(*) FROM connect_messages x
         WHERE x.match_id = m.id AND x.encrypted
           AND lower(x.sender_email) = lower(m.user_b)) AS sealed_by_b
FROM connect_matches m
JOIN connect_chat_keys ka
  ON ka.match_id = m.id AND ka.user_email = lower(m.user_a)
JOIN connect_chat_keys kb
  ON kb.match_id = m.id AND kb.user_email = lower(m.user_b)
WHERE abs(extract(epoch FROM
          ka.created_at::timestamp - kb.created_at::timestamp)) <= 5
ORDER BY m.id;
```

## 2. Proof (read-only, inside the backend container)
Opens both copies of every two-sided conversation and prints only match ids:
no key material, no message text.

```python
# docker exec -i <backend container> python - < check_chat_keys.py
import os
from sqlalchemy import create_engine, text
import key_service as ks

eng = create_engine(os.environ["GOYO_DATABASE_URL"])
with eng.connect() as c:
    masters = {e: ks.unwrap_master(e, w) for e, w in c.execute(text(
        "SELECT user_email, wrapped_key FROM connect_master_keys"))}
    rows = c.execute(text(
        "SELECT match_id, user_email, wrapped_key FROM connect_chat_keys"
    )).all()
by_match = {}
for mid, e, w in rows:
    m = masters.get(e)
    by_match.setdefault(mid, []).append(
        ks.unwrap_chat_key(e, mid, m, w) if m else None)
for mid, keys in sorted(by_match.items()):
    if len(keys) < 2:
        continue
    if None in keys:
        print("UNOPENABLE", mid)
    elif len(set(keys)) > 1:
        print("SPLIT", mid)
```

## What a repair would need (not done here)
1. **Pick the canonical key** per split match, e.g. the one under which more
   (or the earliest) messages were sealed: `key_service.open_message` tells
   which key opens which message.
2. **Rewrap it for the other side**: replace that participant's
   `connect_chat_keys.wrapped_key` with `wrap_chat_key(email, match_id,
   their_master, canonical)`. Same derivation, same table; one UPDATE.
3. **Messages sealed under the losing key**: either re-seal them server-side
   under the canonical key (needs a writer for the app's
   `[nonceLen][nonce][macLen][mac][ciphertext]` framing, which key_service
   only reads today) or accept them as unreadable. The owner's call.
4. **Device caches**: the app keeps each chat key in secure storage
   (`connect_crypto.dart` `_chatKey`) and only clears it on sign-out, so a
   rewrapped key is not picked up until the affected devices sign out. Either
   end those sessions (token_version bump) or ship a key-version check first.
5. Back up both tables before any of it, and audit-log each repaired match.
