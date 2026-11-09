# Non-finite coordinates in check-in — plan

Baseline: CI backend list on dfeb003 (results in review.md).

### Task 1 — failing tests
- **Files:** `backend/test_coordinate_guards.py` (new)
- **Change:** check-in, place submission and Connect home tests for NaN / "NaN" / ±Infinity / out-of-range values;
  bad accuracy; a valid check-in still completes; fail-closed tests (a patched NaN distance, a NaN speed,
  and a NaN accuracy that skips the schema).
- **Verify:** `pytest test_coordinate_guards.py` → the bypass tests fail on dfeb003 (56 failed, 12 passed).

### Task 2 — shared types
- **Files:** `backend/main.py` (typing import; just above `class PlaceCreateSchema`)
- **Change:** `Latitude`, `Longitude`, `AccuracyM` = `Annotated[float, Field(allow_inf_nan=False, ge=…, le=…)]`.

### Task 3 — apply to the schemas
- **Files:** `backend/main.py` `PlaceCreateSchema`, `VisitClaimSchema`, `ConnectProfileSchema`
- **Change:** `lat: Latitude`, `lon: Longitude`, `accuracy_m: Optional[AccuracyM]`, `latitude: Latitude`, `longitude: Longitude`.

### Task 4 — fail closed
- **Files:** `backend/main.py` `claim_place_visit`
- **Change:** `if not (x <= limit)` for accuracy, distance and speed.
- **Verify:** `pytest test_coordinate_guards.py` → all green; py_compile.

### Task 5 — CI list
- **Files:** `.github/workflows/ci-backend.yml` — add `test_coordinate_guards.py` to the explicit list.
- **Verify:** run the whole list locally; only the 2 known R2 failures (boto3 1.35.99 locally).
