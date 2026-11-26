# Code review: spot-visibility

Reviewed inline at high effort on the branch diff. No findings to fix.

| Checked | Result |
|---|---|
| Client auth on the photo list | `visit_photos.dart` uses the app-wide `pinnedClient`, which attaches the session to every own-API request (`attachSession`). The submitter of a pending spot is therefore recognised, and still sees its photos. |
| New 404 for an unknown or hidden spot (was 200 `[]`) | `fetchVisitPhotos` reads a non-200 as null ("keep what the card shows"). A card can only be open on a spot that has just been hidden, so nothing breaks. |
| Hours and trailheads | Refactored onto `_place_visible` with the same semantics as the copied inline rule (`caller and created_by == caller`). |
| Upload race | Visibility is asked again under the check-in lock after the upload. A refusal there drops the stored file through `_drop_unsaved_upload`; there's a test for it. |
| Contributor removal | The PUT and DELETE photo routes are unchanged: ownership only, so they work on any status. Someone else's photo is still a 404. |

Not in scope, and noted in the PR: other place-id routes (saving a spot, the place detail and search) have their own status filters and weren't audited here.

Plan note: one file plus tests, done inline.
