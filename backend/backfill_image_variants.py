"""Give every image already in storage its _md/_th derivatives.

New uploads get their derivatives in save_upload_image. Everything uploaded
before that existed has only the original, and the client derives variant keys
by CONVENTION rather than reading them from a column — so a missing derivative
would mean a 404 round trip per image, which is exactly the cost the variants
were introduced to remove. This backfills the gap once.

Safe to re-run: an object whose _th already exists is skipped, and originals
are never modified or deleted. GIFs are skipped, since resizing a GIF would
flatten its animation (same rule as the upload path).

Usage (from backend/, or inside the container on the VM):

    python backfill_image_variants.py            # dry run: report only
    python backfill_image_variants.py --apply    # actually write derivatives
"""
import sys
from io import BytesIO

import main

_SKIP_EXT = (".gif",)


def _is_derivative(key: str) -> bool:
    return key.endswith("_md.webp") or key.endswith("_th.webp")


def main_backfill(apply: bool) -> int:
    if not main._USE_R2:
        print("R2 is not configured — nothing to back-fill "
              "(local uploads/ is a dev-only store).")
        return 0

    client = main._r2_client()
    keys, token = [], None
    while True:                      # paginate: list_objects_v2 caps at 1000
        kw = {"Bucket": main.R2_BUCKET}
        if token:
            kw["ContinuationToken"] = token
        resp = client.list_objects_v2(**kw)
        keys += [o["Key"] for o in resp.get("Contents", [])]
        if not resp.get("IsTruncated"):
            break
        token = resp.get("NextContinuationToken")

    existing = set(keys)
    originals = [k for k in keys
                 if not _is_derivative(k) and not k.lower().endswith(_SKIP_EXT)]

    todo = [k for k in originals
            if main.variant_key(k, "th") not in existing
            or main.variant_key(k, "md") not in existing]

    print(f"objects: {len(keys)}   originals: {len(originals)}   "
          f"needing derivatives: {len(todo)}")
    if not apply:
        for k in todo[:20]:
            print("   would process", k)
        if len(todo) > 20:
            print(f"   … and {len(todo) - 20} more")
        print("\nDry run. Re-run with --apply to write them.")
        return 0

    from PIL import Image

    done = failed = 0
    for key in todo:
        try:
            body = client.get_object(Bucket=main.R2_BUCKET, Key=key)["Body"].read()
            img = Image.open(BytesIO(body))
            img.load()
            main._store_variants(key, img)
            done += 1
            print(f"  ok   {key}")
        except Exception as exc:                      # noqa: BLE001
            failed += 1
            print(f"  FAIL {key}: {type(exc).__name__}: {exc}")

    print(f"\nback-filled {done}, failed {failed}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main_backfill(apply="--apply" in sys.argv))
