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

The `.strm` files here play the PBS test patterns through Axinom's public
FairPlay license server. Put them in a folder that is a Kodi video source and
play them.

- `axinom-avc.strm`, `axinom-hevc.strm`: cbcs fMP4, multi-DRM packaging.
- `axinom-4k.strm`: HEVC + AVC ladder up to 2160p.

Things to check first:

1. The build: the new sources, and `CAVPlayerDarwin` linking on macOS.
2. The log line `CPlayerCoreFactory::GetPlayers: FairPlay item, using AVPlayer`.
3. `KODIFairPlayKeySession: key delivered`. If the license request fails,
   Axinom may return the CKC base64 encoded: add `"unwrapper":"base64"`.
4. FairPlay may refuse to produce an SPC in an unsigned or ad-hoc signed build,
   and it does not work in the simulator.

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
