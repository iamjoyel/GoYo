"""What the backend is allowed to load just by starting.

Every uvicorn worker is a full copy of this process, so anything imported at
module scope is paid for once per worker, for the life of the container,
whether or not a request ever needs it.

That stopped being an abstract concern. The production box is an Oracle
`VM.Standard.E2.1.Micro` -- 2 burstable vCPU and **956 MB of RAM**. It ran two
workers, each eagerly importing opencv and numpy and then building four Haar
cascades and the HOG people detector, for a check that only runs when somebody
uploads a Connect profile photo. That was enough to push the instance into
swap and get the container OOM-killed, repeatedly.

The app never saw a Python error, because the process was gone. Caddy could no
longer resolve `backend:8000`, so it returned 504 in about 69 milliseconds --
far too fast to be the 20-second upstream timeout it looks like. Client
telemetry recorded gateway failures on 15-60% of ALL API calls on a bad day,
across every endpoint, including ones that touch no image at all.

So: the vision stack loads on first use, and this test is what keeps it that
way. A `import cv2` added back at module scope would pass every other test in
the suite and quietly reintroduce the outage.
"""

import os
import subprocess
import sys
import tempfile


def _probe(code: str):
    """Run `code` in a FRESH interpreter, against a THROWAWAY database.

    Fresh, because a uvicorn worker is a fresh interpreter and that is exactly
    what this is measuring -- asserting on the already-imported test process
    would prove nothing.

    Throwaway, because importing main runs create_all and the guarded
    migrations against whatever GOYO_DATABASE_URL points at. Left on the
    default that is the developer's own goyo.db, and these probes then race
    the other suites for it -- which is precisely what happened: ten
    place-hours tests failed on a UNIQUE constraint the first time this file
    ran alongside them.
    """
    with tempfile.TemporaryDirectory() as tmp:
        env = dict(os.environ)
        env["GOYO_DATABASE_URL"] = "sqlite:///" + os.path.join(
            tmp, "startup_probe.db").replace("\\", "/")
        env["GOYO_SEED_SAMPLE"] = "0"
        return subprocess.run(
            [sys.executable, "-c", code],
            capture_output=True, text=True, timeout=300, env=env,
        )


def test_importing_main_does_not_load_the_vision_stack():
    # A subprocess, because another test in the same session may legitimately
    # have imported cv2 already -- what matters is a FRESH interpreter, which
    # is what a uvicorn worker actually is.
    probe = (
        "import sys; import main; "
        "print('cv2' if 'cv2' in sys.modules else 'no-cv2'); "
        "print('onnxruntime' if 'onnxruntime' in sys.modules else 'no-ort')"
    )
    result = _probe(probe)
    assert result.returncode == 0, (
        "importing main failed:\n" + result.stderr[-2000:]
    )
    assert "no-cv2" in result.stdout, (
        "opencv was imported just by starting the app. Each worker pays that "
        "in resident memory forever, and on a 956 MB box two workers doing so "
        "is what got the container OOM-killed. Load it inside the function "
        "that needs it -- see _load_vision in main.py."
    )
    assert "no-ort" in result.stdout, (
        "onnxruntime (the photo safety CLIP check) was imported just by "
        "starting the app; it must load on the first upload, in "
        "image_safety._load_clip."
    )


def test_the_vision_stack_still_works_when_it_is_needed():
    # Deferring the cost is only correct if the detector still assembles. This
    # is the other half of the bargain: nothing is loaded until asked, and
    # everything is there once it is.
    probe = (
        "import main; "
        "main._load_vision(); "
        "ok = ("
        "  main._cv2 is not None and main._np is not None"
        "  and main._FACE_CASCADES is not None and len(main._FACE_CASCADES) == 3"
        "  and main._UPPER_BODY_CASCADE is not None"
        "  and main._HOG_PEOPLE is not None"
        "); "
        "print('ready' if ok else 'incomplete')"
    )
    result = _probe(probe)
    assert result.returncode == 0, (
        "loading the vision stack failed:\n" + result.stderr[-2000:]
    )
    assert "ready" in result.stdout, (
        "_load_vision() did not assemble every detector. A half-built stack is "
        "worse than an eager one: image_has_person would start throwing on the "
        "first photo upload instead of at startup, where it would be noticed."
    )


def test_loading_twice_is_harmless():
    # It is called from request threads, so it has to be idempotent and safe
    # to race. Calling it repeatedly must not rebuild the detectors.
    probe = (
        "import main; "
        "main._load_vision(); first = main._HOG_PEOPLE; "
        "main._load_vision(); "
        "print('same' if main._HOG_PEOPLE is first else 'rebuilt')"
    )
    result = _probe(probe)
    assert result.returncode == 0, result.stderr[-2000:]
    assert "same" in result.stdout, (
        "A second call rebuilt the detectors, so a burst of concurrent uploads "
        "would each pay the full construction cost."
    )
