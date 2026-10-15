# Release debug symbols

Release builds are obfuscated (`--obfuscate`), which renames every Dart class
and function. That shrinks the app and makes it harder to reverse-engineer, but
it also means a crash report arrives looking like this:

```
#0      ph.qA (package:flutter_app/lib/…)
#1      Wb.<anonymous closure> (package:flutter_app/…)
```

The `.symbols` file produced by the same build is the only thing that can turn
that back into real names. **Lose it and every crash report from that release is
permanently unreadable.** That is why they are written here rather than left in
`flutter_app/build/`, which `flutter clean` deletes. Builds +1 to +13 are
committed; from +14 this directory is gitignored (155 MB was too much for the
repo), so each new build's directory must be archived off-machine.

One directory per uploaded build, named `<versionName>+<versionCode>` — the
versionCode is what makes it unique, because several builds can share a version
name. Never overwrite a directory for a build that has been uploaded.

## Reading an obfuscated crash

Crash reports show up in the admin dashboard under **Analytics → App health on
devices**, or directly in the `telemetry_events` table. To decode one:

1. Save the stack trace to a file, e.g. `trace.txt`.
2. Pick the symbols file matching the device's architecture — almost always
   `arm64` for a modern phone:

```bash
flutter symbolize -i trace.txt -d "release-symbols/1.0.0+1/app.android-arm64.symbols"
```

If the output still looks obfuscated, try `app.android-arm.symbols` (32-bit
devices) or `app.android-x64.symbols` (emulators).

## What obfuscation does NOT hide

String literals are data, not identifiers, so they survive intact. That is why
a `debugPrint('PasskeyStore: …')` still shows the class name in the binary, and
it is also why the `message` on a crash report stays readable even when the
type name next to it does not — `error.runtimeType` returns the obfuscated name.
In practice the message is what makes a crash recognisable, so grouping in the
admin panel still works.

## Building a release

Use `scripts/build-release.sh`. It always passes `--obfuscate`,
`--split-debug-info` and the app version, so a build can never silently ship
without recoverable symbols.
