# Tubie Lite 0.1.0

Tubie Lite is a manual-memory Objective-C YouTube client for iPhone OS 3.1.3 through iOS 10.3.4. The iPad layout targets iPhone OS 3.2.2 and later. The package ID is `com.minhtridotnet.tubielite`.

## Build with GitHub Actions

Set these repository secrets before running the **Tubie Lite** workflow.

- `IOS51_SDK_URL` is an HTTPS download URL for your private tar archive. Its top-level directory must be `iPhoneOS5.1.sdk` with the device headers, frameworks and libraries.
- `IOS51_SDK_SHA256` is the 64-character hexadecimal SHA-256 digest of that archive.

The workflow runs on pushes to `main` and through manual dispatch. The macOS job runs the JSON and media fixtures. A separate Linux job generates silent AAC and H.264 test streams, checks the C muxer and inspects the output with FFprobe and FFmpeg. Both jobs run independently of the app build. The Linux job fetches Theos, the LLVM toolchain, Mbed TLS and the CA bundle, then builds and signs both ARM slices. It checks the resulting packages and uploads `TubieLite-0.1.0.deb` and `TubieLite-0.1.0.ipa`. Install on a device that accepts ad-hoc signatures. The deb uses the rootful `/Applications` layout.

With a configured Theos toolchain and the SDK in `$THEOS/sdks`, run `bash tools/dependencies.sh` followed by `make artifacts` and `python3 tools/verify.py` on Linux. The PNGs and plist are committed. To regenerate them, install `rsvg-convert` (Debian package `librsvg2-bin`) and run `python3 tools/assets.py`. Use `--icons-only` for the app and tab icons. Run `python3 tools/check.py` for the standalone source and resource checks.

## Diagnostic logs

Open **Library → Settings → Diagnostic Log** to read the latest entries on the device. Use **Older** to read the preceding 32 KiB, **Refresh** to return to the newest entries, and **Previous Log** to inspect the rotated file. Tap **Path** for the full location of the selected file. The current file is `Documents/TubieLite.log` inside the app's data directory. On iPhone OS 3.1.3 it normally appears at `/var/mobile/Applications/<app UUID>/Documents/TubieLite.log`. The UUID can change after reinstalling. The app keeps one previous file, `TubieLite.log.1`, and rotates at 256 KiB.

**Important** is the default and records device details, playback decisions, failures and memory warnings. **Full** adds request timing, thumbnails and segment traffic. **Off** stops new entries and preserves both files. **Clear Logs** deletes both files after confirmation.

After reproducing the issue, copy the current file and the backup if present using a device file manager or SSH. To find the current file over SSH on an older device, run `find /var/mobile/Applications -name TubieLite.log`. Include the time of the attempt and the video ID if known.

Entries use UTC and include the app build, hardware model, OS version, ARM architecture, RAM, display size, playback setting, request timings, proxy responses, and player events. The log excludes device names and unique identifiers, search terms, visitor data, proxy secrets and signed media URLs.

## Playback and device checks

Home, Subscriptions, Shorts, Search and Library appear as tabs on phones and in the sidebar on iPad. Tap Trending on Home. Search hides Shorts by default. Enable **Show Shorts in Search** in Settings to include them. An empty Search field shows up to 15 recent searches. Swipe to remove one or use **Clear recent searches**. Library contains History, Watch Later and Settings. Shorts open in the standard video player.

Open a result or a `tubie:watch/VIDEO_ID` or `tubie:short/VIDEO_ID` link. Now Playing shows the thumbnail and a spinner while it resolves the stream. **Start Automatically** is on by default. Turn it off to wait for Play. Now Playing keeps the top navigation bar with Back and Actions. The bottom tabs hide while the video page is open. Actions shows checkmarks for **Watch Later**, **Subscribe**, **Stats for Nerds** and **Loop** when active. Loop resets on the next video. With Loop off, completed videos show **Replay**.

On iPhone OS 3.1.3, playback opens the system player after resolution. If the player closes before preload without reporting a reason, Tubie Lite shows a playback error. Dismiss it and tap **Try lower quality** to try the next lower compatible rendition. If none is available or the second attempt fails, use **Retry**. From 3.2, **Start in Fullscreen** is optional and off by default. **Fullscreen Player** defaults to System on phones and iPod touch and Custom on iPad. System uses Apple?s controls. Custom uses the inline controls, with the scrubber visible during pauses. **Skip Interval** sets the custom controls to 5, 10, 15, 30 or 60 seconds. The default is 10 seconds.

**Background Playback** defaults to on for devices with multitasking support on iOS 4.0 and later. The miniplayer shows the thumbnail, title and channel above the phone tabs or at the bottom of the iPad content pane. Tap the thumbnail or text to return to the video. Play/Pause controls the current session and Close stops it. Opening another video stops the previous one. When the app goes into the background, Tubie Lite switches to the separate original HLS audio track when available. Switching back to video can briefly interrupt playback and resume at the nearest segment. A stream without a compatible separate audio track pauses. Turning off Background Playback stops playback when leaving Now Playing.

**About** displays the build commit, version, credits and device details. Subscriptions store channels locally. Anonymous Home uses public topic feeds. Trending tries a public live feed if its first request returns no results.

Playback requires a direct 360p H.264/AAC MP4 (itag 18) or a compatible 144p–360p MPEG-TS HLS rendition. On iPhone OS 3 and iOS 4, the proxy can combine separate H.264 TS and original AAC tracks when the segment timing and timestamps match. AAC can be in TS or packed with an ID3 transport timestamp. The proxy reads the two media playlists concurrently, checks the first pair before playback, streams one combined segment at a time and serves a single legacy playlist. Each media playlist is capped at 16 MiB. Segment URLs and offsets are kept in temporary unlinked files for seeking. For byte ranges it uses a temporary file limited to 8 MiB per segment. When playback fails, the app can try one more compatible rendition. When no compatible stream is available, the app shows **Cannot Play Video** and offers **Retry**. Encrypted, adaptive-only MP4 and fragmented MP4 streams are excluded. Tubie Lite checks the playback clients for direct itag 18 and verifies the MP4 header before playing. **Force HLS** skips the MP4 checks. The proxy reuses up to two fully consumed TLS connections for matching Google Video segment hosts. **Stats for Nerds** on Video Detail shows the active or last session, including after fullscreen playback on 3.1.3.

- iPod touch 2nd generation on 3.1.3. Check the navigation and tab bars, scroll Home, try search suggestions and results, then switch tabs repeatedly. Open a video and test fullscreen play, seeking, return to detail, replay and the stats alert. Test forced HLS, six rotations and the videos `Ep3QkaabO-c`, `i-CDA6ZL4yA` and `Umq6QpG1q8s`. Check that Fullscreen Player, Start in Fullscreen and Background Playback are hidden. Retest `2iaXR-ksiyo` and `uIExplz3QDE` with Full logging and compare with `KFaOSwL3CiQ`. Check that an early exit shows one error dialog and fullscreen stays closed until you tap Try lower quality.
- iPad 1 on 3.2.2 in the emulator. Test the sidebar, rotation, popover actions and detail layout. Check that Custom is the default and Background Playback is hidden.
- iPad 2 on 4.3.2 and iPhone 3GS on 4.3.5. Test inline play, pause, seeking, control hiding, fullscreen expansion and cleanup. Check both fullscreen modes, paused progress, panel switching and the miniplayer. Verify that the tabs return on Comments and that Close stops playback. Test Home and screen lock with paired HLS, then return to the video. Repeat with playback paused and with Background Playback disabled.
- Retest `daEV9r7o6kQ` and `hUOsDhkf8F8` on the iPod and 3GS. Check for sound and a visible Play button after completion. If no compatible stream is available, check for a single error dialog and a Retry button.
- On later systems, check native resolution and repeated playback. On a compatible live stream, check that new segments continue playing as the playlist advances.
