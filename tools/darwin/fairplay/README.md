# FairPlay Streaming on Apple platforms (work in progress)

Working notes for the `darwin-fairplay` branch. Nothing here has been compiled
or run yet: it was written on Linux without an Apple SDK.

## What is on the branch

`xbmc/platform/darwin/avplayer/` adds an `AVPlayer` player core:

- `FairPlayConfig` reads the license configuration from the item and talks to
  the license server.
- `KODIFairPlayKeySession` answers `AVContentKeySession` key requests
  (certificate, SPC, license request, CKC).
- `CAVPlayerDarwin` is an `IPlayer` around `AVPlayer`. Play, pause, seek,
  speed, volume, audio and subtitle selection, and play times are implemented.

`CPlayerCoreFactory` picks this player for any item that carries a FairPlay
configuration. Everything else still goes to VideoPlayer.

## How an add-on asks for FairPlay

The item uses the JSON `inputstream.adaptive.drm` property that add-ons already
set for Widevine, with a `com.apple.fps` entry, and points at the service's
FairPlay HLS manifest:

```json
{
  "com.apple.fps": {
    "license": {
      "server_url": "https://license.example/fps",
      "server_certificate": "<base64 DER>",
      "server_certificate_url": "https://license.example/fps.cer",
      "req_headers": "Authorization=Bearer%20abc&X-Custom=1",
      "wrapper": "base64",
      "unwrapper": "base64"
    }
  }
}
```

- One of `server_certificate` or `server_certificate_url` is required.
  `server_certificate_url` is an addition; the other keys are the ones
  inputstream.adaptive defines.
- `wrapper` / `unwrapper` only understand `base64`. Without them the SPC is
  posted raw and the response is used as the CKC as is.
- The content identifier is the `skd://` URI without its scheme.
- `inputstream.adaptive.manifest_headers`, `inputstream.adaptive.stream_headers`
  and `url|Name=value` options are sent with playlist and segment requests.

## Testing

### Test streams

Each `.strm` file carries a public FairPlay test stream with its license
configuration. Put them in a folder that is a Kodi video source and play them.
On 2026-11-29 every manifest and certificate URL answered, and the license
servers were reachable; none has been played through Kodi yet.

| File | Content | Packaging |
| --- | --- | --- |
| `pbs-axinom-avc.strm`, `pbs-axinom-hevc.strm` | PBS test pattern | fMP4 cbcs, multi-DRM |
| `pbs-axinom-4k.strm` | PBS test pattern up to 2160p | fMP4 cbcs |
| `axinom-tos-avc-ts.strm` | Tears of Steel, H.264 | MPEG-TS SAMPLE-AES |
| `axinom-tos-avc-ts-multikey.strm` | Tears of Steel, H.264 | MPEG-TS, several keys |
| `axinom-tos-hevc-fmp4.strm` | Tears of Steel, HEVC | fMP4 cbcs |
| `axinom-tos-hevc-fmp4-multikey.strm` | Tears of Steel, HEVC | fMP4 cbcs, several keys |
| `ezdrm-bbb-avc-fmp4.strm` | Big Buck Bunny, H.264 | fMP4 cbcs, EZDRM license server |
| `dolby-vision-p5.strm`, `-p8.1`, `-p8.4` | Dolby Vision HEVC test signals | fMP4 cbcs |
| `dolby-vision-p10-av1.strm`, `-p10.1`, `-p10.4` | Dolby Vision AV1 test signals | fMP4 cbcs |

The Axinom and EZDRM entries come from the Shaka Player demo asset list, which
posts the raw key request and uses the raw response, as this branch does by
default. The multi-key files need one license request per key with the same
token. The AV1 files need a device with AV1 hardware decoding.

`control-pbs-clearkey.strm` plays the PBS stream through VideoPlayer and
inputstream.adaptive with the published content key. It needs no FairPlay, so
it shows whether the build, network and stream are fine on their own.

### Ways to narrow a failure down

1. **Safari.** Open https://shaka-player-demo.appspot.com in Safari on the same
   Mac, filter by FairPlay and play the same asset. If it fails there, the
   stream or license server is the problem.
2. **AVPlayer outside Kodi.** `swift avplayer_probe.swift <file.strm>` plays
   the same file with the same key handling and prints status and position
   for 20 seconds. If this works and Kodi does not, the problem is in the Kodi
   integration.
3. **Kodi log.** Look for
   `CPlayerCoreFactory::GetPlayers: FairPlay item, using AVPlayer`, then
   `KODIFairPlayKeySession: key request for ...` and `key delivered`.
4. **ClearKey control**, described above.

### Things that may go wrong first

- The build: the new sources are uncompiled.
- FairPlay may refuse to produce a key request in an unsigned or ad-hoc signed
  build or command line tool, and it does not work in the simulator.
- A license server that wraps its response needs `"unwrapper":"base64"`.

## Known limits

- macOS: the video view sits above the Kodi GL view, so the OSD and other GUI
  are hidden during playback. Keyboard and remote input still reach Kodi.
  iOS/tvOS put the video below the GUI the way the tvOS HDR video layer does.
- HLS only. AVPlayer does not play DASH.
- No resume bookmarks, chapters, video stream info, or display mode switching.
- Request headers use the undocumented `AVURLAssetHTTPHeaderFieldsKey`.
- One license server per item, no key renewal policy, no offline keys.

## The sample buffer route

Kodi master already renders through `AVSampleBufferDisplayLayer` on tvOS, and
webOS has a whole pipeline bypass (`CVideoPlayerWebOS`, `CMediaPipelineWebOS`)
that keeps Kodi's demuxers, inputstream add-ons, subtitles and OSD. A Darwin
pipeline built the same way (display layer, `AVSampleBufferAudioRenderer`,
`AVSampleBufferRenderSynchronizer`) is the right home for Dolby Vision, Atmos
passthrough and frame rate matching.

Whether FairPlay can use it is open. `AVSampleBufferAttachContentKey` is public
API, but WebKit's source says it needs the private
`com.apple.private.coremedia.allow-fps-attachment` entitlement, and developers
report "not authorized" errors from it. If that holds, inputstream.adaptive
cannot hand FairPlay samples to Kodi, and DASH-only services would need their
segments re-published as HLS for AVPlayer instead.

`attach_probe.swift` tests this. It licenses the Axinom test key and tries the
attach call:

```bash
swift attach_probe.swift
```

The sample buffer it uses is a dummy, so a refusal that is not an authorization
error needs a closer look before drawing a conclusion.

## HBO Max add-on patch

`slyguy.max-0.3.0-fairplay.patch` is an untested change to Matt Huisman's HBO
Max add-on (`slyguy.max` 0.3.0). On Apple platforms it asks the service for
FairPlay HLS instead of Widevine DASH and hands the result to the AVPlayer
core. Apply it inside the installed add-on directory:

```bash
patch -p1 < slyguy.max-0.3.0-fairplay.patch
```

The `fairplay` and `hls` request values and the `licenseUrl` / `certificateUrl`
response keys are guesses based on the Widevine request. The patch logs the
playback response so the real names can be read from `kodi.log`. That log line
contains session specific URLs, so do not share the log unredacted.

## Disney+ add-on patch

`slyguy.disney.plus-0.20.33-fairplay.patch` does the same for Matt Huisman's
Disney+ add-on, which already plays HLS. The service's public SDK config lists
`fairPlayLicense`, `fairPlayLinearLicense` and `fairPlayCertificate` endpoints,
and the patch uses those. The playback scenario name `cbcs-high` is a guess by
analogy with `ctr-high`, and the license request and response formats are
unknown. Untested.

## Paramount+ add-on patch

`slyguy.paramount.plus-0.9.21-fairplay.patch` makes the Paramount+ add-on
prefer the `HLS_FPS*` assets it already knows about on Apple platforms. The
service only returns a Widevine license URL, so the FairPlay license and
certificate URLs are derived from it by guessing Irdeto's usual paths
(`/streaming/getckc`, `/streaming/getcertificate`). The patch logs the session
and the chosen asset so the guesses can be corrected; that log output contains
session tokens. Untested.
