# Tubie Lite 0.1.0

Tubie Lite is a manual-memory Objective-C YouTube client for iPhone OS 3.1.3 through iOS 10.3.4. The iPad layout targets iPhone OS 3.2.2 and later. The package ID is `com.minhtridotnet.tubielite`.

## Build with GitHub Actions

Set these repository secrets before running the **Tubie Lite** workflow.

- `IOS51_SDK_URL` is an HTTPS download URL for your private tar archive. Its top-level directory must be `iPhoneOS5.1.sdk` with the device headers, frameworks and libraries.
- `IOS51_SDK_SHA256` is the 64-character hexadecimal SHA-256 digest of that archive.

The workflow runs on pushes to `main` and through manual dispatch. The macOS job runs the JSON and media fixtures independently of the Linux build. The Linux job fetches Theos, the LLVM toolchain, Mbed TLS and the CA bundle, then builds and signs both ARM slices. It checks the resulting packages and uploads `TubieLite-0.1.0.deb` and `TubieLite-0.1.0.ipa`. Install on a device that accepts ad-hoc signatures. The deb uses the rootful `/Applications` layout.

With a configured Theos toolchain and the SDK in `$THEOS/sdks`, run `bash tools/dependencies.sh` followed by `make artifacts` and `python3 tools/verify.py` on Linux. The PNGs and plist are committed. To regenerate them, install `rsvg-convert` (Debian package `librsvg2-bin`) and run `python3 tools/assets.py`. Use `--icons-only` for the app and tab icons. Run `python3 tools/check.py` for the standalone source and resource checks.

## Diagnostic logs

Open **Library → Settings → Diagnostic Log** to read the latest entries on the device. Use **Older Entries** to read the preceding 32 KiB, **Refresh** to return to the newest entries, and **Previous Log** to inspect the rotated file. Tap **Path** for the full location of the selected file. The current file is `Documents/TubieLite.log` inside the app's data directory. On iPhone OS 3.1.3 it normally appears at `/var/mobile/Applications/<app UUID>/Documents/TubieLite.log`. The UUID can change after reinstalling. The app keeps one previous file, `TubieLite.log.1`, and rotates at 256 KiB.

After reproducing the issue, copy the current file and the backup if present using a device file manager or SSH. To find the current file over SSH on an older device, run `find /var/mobile/Applications -name TubieLite.log`. Include the time of the attempt and the video ID if known.

Entries use UTC and include the app build, hardware model, OS version, ARM architecture, RAM, display size, playback setting, request timings, proxy responses, and player events. The log excludes device names and unique identifiers, search terms, visitor data, proxy secrets and signed media URLs.

## Playback and device checks

Home, Subscriptions, Shorts, Search and Library appear as tabs on phones and in the sidebar on iPad. Tap Trending on Home. Library contains History, Watch Later and Settings. Shorts open in the standard video player.

Open a result or a `tubie:watch/VIDEO_ID` or `tubie:short/VIDEO_ID` link. The spinner on the thumbnail indicates stream resolution. Tap Play when it appears. Actions provides local Watch Later, channel subscriptions, playback statistics and Stop. Subscriptions store channels locally and load a channel when selected. Anonymous Home uses public topic feeds. Trending tries a public live feed if its first request returns no results.

Playback requires a direct 360p H.264/AAC MP4 (itag 18) or a compatible 144p–360p MPEG-TS HLS rendition. On iPhone OS 3 and iOS 4, the audio and video must be in the same stream. When no compatible stream is available, the app shows **Cannot Play Video** and offers **Retry**. Encrypted, adaptive-only MP4 and fragmented MP4 streams are excluded. The experimental Force HLS switch skips progressive MP4. Stats for Nerds shows the last session after fullscreen playback ends on 3.1.3.

- iPod touch 2nd generation on 3.1.3. Check the navigation and tab bars, scroll Home, try search suggestions and results, then switch tabs repeatedly. Open a video and test fullscreen play, seeking, return to detail, replay and the stats alert. Test forced HLS with a compatible stream.
- iPad 1 on 3.2.2 in the emulator. Test the sidebar, rotation, popover actions and detail layout.
- iPad 2 on 4.3.2 and iPhone 3GS on 4.3.5. Test inline play, pause, seeking, control hiding, fullscreen expansion and cleanup. On the 3GS, check the native fullscreen controls and return to the inline player.
- Retest `hUOsDhkf8F8` on the iPod and 3GS. Check for sound and a visible Play button after completion. If no compatible stream is available, check for a single error dialog and a Retry button.
- On later systems, check native resolution and repeated playback. On a compatible live stream, check that new segments continue playing as the playlist advances.
