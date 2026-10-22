# Photo crop + Connect lock off by default — code review

`/code-review high` over `main...feat/photo-crop-lock-default` (after f50e9c9, e23719f).
No critical findings.

| # | Severity | Finding | Outcome |
|---|---|---|---|
| 1 | Major | `settleGateDefault` had no account parameter: a profile lookup in flight across sign-out + sign-in as someone else would decide (and write) the next account's lock from the previous account's profile (`connect_crypto.dart`) | **Fixed**: takes `email`, decides nothing unless it is the bound account; test added |
| 2 | Major | The once-only unlock prompt fired whenever the lookup returned, even after the traveller had left the Connect tab, so it could appear over Home (`connect_page.dart _fetchMyProfile`) | **Fixed**: prompts only while `TickerMode.valuesOf(context).enabled` (a hidden IndexedStack child has tickers off); '1' is stored either way, so the door asks on the next open |
| 3 | Minor | `settleGateDefault` awaits the keystore write before Connect's first paint | Kept: memory is settled first and the write is one small value; tests rely on the write having landed |
| 4 | Minor | "server detail, else Upload failed (code)." parsing exists in both pages | Kept: two short copies in the two upload sites; a shared helper is a follow-up if a third appears |
| 5 | Nit | A 200 with a non-JSON body reports LoadOutcome's "couldn't load" line | Kept: needs a proxy fault; the message still says it failed |
| 6 | Minor | The camera button stays enabled during an upload (pre-existing) | Not in scope; noted in the PR |
| 7 | Minor | Process death while the cropper is in front loses the result (`recoverImage` / `retrieveLostData` unused) | Known limitation, stated in the PR |
