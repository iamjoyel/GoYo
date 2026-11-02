"""The R2 client sends a plain signed PUT, not botocore's newer aws-chunked upload.

botocore 1.36 and later put a CRC32 trailer on every upload (an `aws-chunked` body, no
Content-MD5) unless the client is told to checksum only when an operation requires it.
Cloudflare R2 documents only Content-MD5 for PutObject, so `_r2_config()` pins both
checksum settings to `when_required`. Every other test fakes the client, so nothing else
would notice the settings going missing, for instance in a dependency bump.

This test builds the real client with fake keys and intercepts the request just before
it would be sent: no network, no bucket.
"""
import os
import sys

os.environ.setdefault("GOYO_DATABASE_URL", "sqlite:///./_test_r2_client.db")
os.environ.setdefault("GOYO_SEED_SAMPLE", "0")
for _r2 in ("GOYO_R2_ENDPOINT", "GOYO_R2_ACCESS_KEY_ID",
            "GOYO_R2_SECRET_ACCESS_KEY", "GOYO_R2_BUCKET",
            "GOYO_R2_PUBLIC_BASE"):
    os.environ[_r2] = ""

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import main  # noqa: E402


def teardown_module(module):
    main.engine.dispose()
    for suffix in ("", "-wal", "-shm"):
        try:
            os.remove(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                   "_test_r2_client.db" + suffix))
        except (FileNotFoundError, PermissionError):
            pass


def test_config_checksums_only_when_required():
    cfg = main._r2_config()
    assert cfg.signature_version == "s3v4"
    assert cfg.request_checksum_calculation == "when_required"
    assert cfg.response_checksum_validation == "when_required"


def test_put_object_is_a_plain_put_with_no_crc_trailer():
    import boto3
    from botocore.awsrequest import AWSResponse

    client = boto3.client(
        "s3", endpoint_url="https://example.invalid",
        aws_access_key_id="k", aws_secret_access_key="s",
        region_name="auto", config=main._r2_config())
    seen = []

    def intercept(request, **kwargs):
        seen.append(request)
        resp = AWSResponse(request.url, 200, {"ETag": '"x"'}, None)
        resp._content = b""
        return resp

    client.meta.events.register("before-send.s3.PutObject", intercept)
    client.put_object(Bucket="b", Key="k.jpg", Body=b"payload",
                      ContentType="image/jpeg")

    assert len(seen) == 1
    headers = {k.lower(): v for k, v in seen[0].headers.items()}
    assert not any(h.startswith("x-amz-checksum") for h in headers), headers
    assert "x-amz-trailer" not in headers
    assert "aws-chunked" not in headers.get("content-encoding", "")
    assert headers.get("x-amz-content-sha256") != "STREAMING-UNSIGNED-PAYLOAD-TRAILER"
