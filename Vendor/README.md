# Video translation dependency

TAIGA bundles a modified MIT-licensed Voice-over-translation 1.12.6, upstream commit `23335c9a4e489ae2befcdc6dd2052a7d6b405ecb` from https://github.com/ilyhalight/voice-over-translation.

`vot-taiga.patch` is the complete source change against that commit, including regression tests. `Resources/VOT` is the generated Chrome MV3 extension, with the upstream license. Its separate public manifest key preserves TAIGA's own extension ID. Upstream automatic extension updates are disabled so an update cannot silently restore telemetry. Revision `1.12.6-taiga.5` leaves the Rutube source language automatic when the video metadata does not identify it.

TAIGA uses Russian output and live voices, with manual startup by default. Error reporting is disabled in the client and background bridge. Since revision `1.12.6-taiga.7`, a recorded audio response must carry Yandex's live-voice confirmation before playback. If Yandex refuses live voices, the extension displays the failure. Revision `1.12.6-taiga.10` applies TAIGA's player mute to dubbed audio while keeping the translation volume setting.

Reproduce with Bun 1.4.4. Clone the pinned commit into a disposable build directory, apply the patch with `git apply`, run `bun install --frozen-lockfile`, `bun test --isolate --preload ./tests/setup.ts`, and `bun run build:chrome`. Copy the generated files into `Resources/VOT` and retain the upstream LICENSE. Keep the existing `taiga-preferences.js` import and initialization ahead of the storage commands in `background.js`. They migrate old automatic-translation settings once per profile and respect subsequent changes.

## Chromium/CEF engine fork

The default build pin is `engine-8078-114.json`. It records CEF 8078, Chromium 156.0.8078.114 and the exact revisions of both checkouts and depot_tools. `cef-automate-git.py` is the original CEF BSD-licensed automation script used for this build. See Resources/CEF-LICENSE.txt.

From the source directory, compare the signed installed builds and source pin with the official Mac Extended Stable feed and Chromium release tag.

```sh
python3 Scripts/taiga_update.py check-engine --app ../TAIGA.app --app '../TAIGA Agent.app'
```

When the channel publishes a newer patch on the same branch, `--write-candidate-pin /path/to/new.json` creates a new file for `build_codec_engine.py --pin`. A branch change requires choosing a compatible CEF revision. Continue through the signed Development playback and native acceptance checks before promoting a candidate.

`cef-taiga.patch` adds opt-in custom native extension-window chrome and an internal browser DevTools channel for the embedder. `chromium-taiga.patch` makes missing extension actions return protocol errors and permits the trusted TAIGA embedder to manage persistent unpacked packages in the page target’s own profile. Ordinary CDP installs retain their temporary lifetime unless the explicit TAIGA switch is present. Only Browser/SystemInfo methods use the internal browser channel; Extensions stays profile-bound. Neither patch opens a remote debugging port. They apply after CEF's own Chromium patches. They are staged for the long engine build and still require native acceptance.

On an Apple Silicon Mac with Xcode and its Metal Toolchain installed, use `python3 Scripts/build_codec_engine.py --work-dir /absolute/path/to/disposable-engine-work`. The script pins source revisions, applies the patch series, builds at low priority with three jobs and packages the minimal SDK with its provenance. `--mode sync`, `--mode build`, and `--mode package` allow resuming stages. Run one Ninja per work directory. A packaged manifest starts with `verified: false`. Build a signed Development bundle and run [native acceptance](../docs/building.md) on the staged SDK before producing a release candidate.

`cef-taiga-surfaces.patch` keeps embedded frameless website surfaces rectangular when TAIGA explicitly supplies `--taiga-square-embedded-surfaces`. It leaves ordinary Chrome windows and extension popups on the upstream path. The `flatEmbeddedSurfaces` capability is bound to both the framework and `surfacePatchSHA256`; app startup supplies the switch only for a matching SDK.

Run the first-playback check against a stopped, signed Development build on a Mac with `ffmpeg` installed. Each case starts TAIGA with temporary data. The check covers H.264/AAC, standalone AAC, VP9/Opus, Web Audio before first play, and playback in a restored tab. It reports when the media clock begins advancing and checks 1.25 seconds of initial playback before changing the audio graph for signal measurement. A startup timeout records the playback clock, buffer, frame count and media protocol events before closing the browser. Add `--audio-trace --case h264-click` to record timing from the first output stream and audio callbacks in the same JSON report.

```sh
python3 Tests/check_media_playback.py "/absolute/path/TAIGA Development.app" --report /tmp/taiga-media.json
```
