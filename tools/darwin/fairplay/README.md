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
      "req_data": "<base64 of: spc={CHA-B64U}&assetId=123>",
      "unwrapper": "json,base64",
      "unwrapper_params": {"path_data": "ckc"}
    }
  }
}
```

- One of `server_certificate` or `server_certificate_url` is required.
  `server_certificate_url` is an addition; the other keys are the ones
  inputstream.adaptive defines.
- Without further keys the raw SPC is posted and the response is used as the
  CKC as is.
- `req_data` is a base64 encoded body template. `{CHA-RAW}`, `{CHA-B64}` and
  `{CHA-B64U}` insert the SPC raw, base64 encoded, or base64 and URL encoded.
  `{SKD}` and `{SKD-U}` insert the key URI of the playlist; these two are
  additions. The same placeholders work in `server_url`.
- `content_id` is an addition: a template for the content identifier of the
  key request. It defaults to `{SKD-ID}`, the key URI without its scheme.
  Also available, here and in `server_url` and `req_data`: `{SKD-HOST}`,
  `{SKD-PARAM:name}` for a query parameter of the key URI, and `{CONTENT-ID}`
  in `server_url` and `req_data`.
- `wrapper` is a comma separated list of `base64` and `urlenc`, applied to the
  body in order.
- `unwrapper` is a comma separated list of `json` and `base64`, applied to the
  response in order. `json` takes the string at `unwrapper_params.path_data`,
  for example `"result/keys/0/ckc"`. `base64` also strips a `<ckc>` element.
- `inputstream.adaptive.manifest_headers`, `inputstream.adaptive.stream_headers`
  and `url|Name=value` options are sent with playlist and segment requests.

## Testing

### Test streams

Each `.strm` file carries a public FairPlay test stream with its license
configuration. Put them in a folder that is a Kodi video source and play them.
On 2026-11-29 every manifest and certificate URL answered, and the license
servers were reachable. `avplayer_probe.swift` plays `pbs-axinom-avc.strm` on
macOS 26 (Apple Silicon); the files have not all been played through Kodi.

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
- FairPlay does not work in the simulator. An ad-hoc signed command line tool
  on macOS gets a key and plays (`avplayer_probe.swift`).
- A license server that wraps its response needs an `unwrapper`.

## Known limits

- The video is a layer below Kodi's GUI on every platform: on macOS a view
  under the GL view in the same window, with the GL surface made transparent.
  The player process info dialog shows what AVPlayer reports (resolution,
  audio format, bitrate), not decoder details, and no frame rate for HLS.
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

FairPlay cannot use it with public means. `samplebuffer_probe.swift` demuxes
the PBS Axinom stream itself and feeds the still encrypted samples to an
`AVSampleBufferDisplayLayer`:

```bash
swiftc -O samplebuffer_probe.swift -o samplebuffer_probe
./samplebuffer_probe pbs-axinom-avc.strm
```

On macOS 26 with an ad-hoc signed command line tool:

- `CMVideoFormatDescriptionCreateFromBigEndianImageDescriptionData` turns the
  `encv` sample entry into a protected format description (`qavc`, with the
  `tenc` box carried over).
- The license exchange works, and the `AVContentKey` arrives through
  `AVContentKeyRecipient`'s `contentKeySession:didProvideContentKey:`.
  `AVContentKeyRequest.contentKey` stays nil.
- Without an attached key the layer fails with "no content key present"
  (`--no-attach`), also when the layer itself is added to the key session.
- `AVSampleBufferAttachContentKey` is refused with
  `AVErrorApplicationIsNotAuthorized` (-11836, underlying -12161).

Safari's `com.apple.WebKit.GPU.xpc` holds the private
`com.apple.private.coremedia.allow-fps-attachment` entitlement, which other
apps cannot get. So inputstream.adaptive cannot hand FairPlay samples to Kodi,
and protected playback has to go through AVPlayer with an `AVURLAsset`.
DASH-only services would need their segments re-published as HLS for it.

## Add-on patches

`SERVICES.md` has the survey of streaming services these come from. The Plex,
Paramount+, Disney+, Apple TV+, HBO Max, Hulu and Amazon Prime Video patches
have all been played through Kodi (below). All
switch to FairPlay only on Apple platforms, and log the
service's playback response so wrong guesses can be corrected. Those log lines
contain session tokens: do not share `kodi.log` unredacted. Apply each inside
the installed add-on directory with `patch -p1 < file.patch`.

| Patch | What is known | What is guessed |
| --- | --- | --- |
| `plugin.video.plexondemand-2026.11.20.12-fairplay.patch` | Free service. License and certificate URLs come from the stream's metadata, raw request and response, read from Plex Web's Safari code. Confirmed, see below | Nothing left |
| `slyguy.disney.plus-0.20.33-fairplay.patch` | Scenario `cbcs-high`, request attributes, license and certificate endpoints, raw framing and headers, read from the web client's Safari code and config. Confirmed, see below | Nothing left |
| `slyguy.paramount.plus-0.9.21-fairplay.patch` | Session token for the `iphone` platform gives a FairPlay HLS stream (`fp_*_hls`) and the Irdeto `getckc` license; certificate URL, request body and content id from the web player. Irdeto answers 403 to Kodi's user agent, so the add-on fetches the certificate and sends Safari's user agent with the license request. Confirmed, see below | Nothing left |
| `plugin.video.appletv-2026.11.19-fairplay.patch` | Certificate from `fpsCertificateUrl`, the `streaming-request` envelope to `fpsKeyServerUrl` with `key-system` `com.apple.fps` and the title's `fpsKeyServerQueryParameters`, licence at `streaming-response/streaming-keys/0/license`, read from tv.apple.com's web player. Confirmed for on-demand and live, see below | Nothing left |
| `slyguy.max-0.3.0-fairplay.patch` | FairPlay HLS is only returned to an Apple client (`x-disco-client: IOS:...`); licence request `{"assetId": <key id>, "spc": <base64>}` as JSON, answer `{"ckc": <base64>}`, read from the hbomax.com web player. Confirmed, see below | Nothing left |
| `slyguy.hulu-0.5.1-fairplay.patch` | `v6/playlist` with `FAIRPLAY` DRM, an `HLS` manifest and `CBCS` segments returns `fp_server` and `fp_cert`; the licence server takes the SPC base64 encoded and answers base64. Confirmed, see below | Nothing left |
| `plugin.video.amazon-test-1.2.5beta1-fairplay.patch` | The web player's Safari flow: the title page's `playbackEnvelope`, `/playback/prs/GetVodPlaybackResources` for HLS, certificate and session handoff token, `/playback/drm-vod/GetFairPlayLicense` with a JSON body. Confirmed, see below | Live and trailers untested |

### iOS and tvOS

On 2026-11-30 all seven add-ons played a protected title with their patch on
an iPhone XR (iOS 18.7) and an Apple TV 4K (tvOS 27.2), each with a signed-in
account. Those Kodi builds have no inputstream.adaptive at all, so:

- The Plex and Apple TV+ patches make the `inputstream.adaptive` import in
  `addon.xml` optional; Kodi does not enable the add-on otherwise.
- The Amazon patch falls back to a fixed version when the add-on asks for
  inputstream.adaptive's; the lookup raised `RuntimeError: Unknown addon id
  'inputstream.adaptive'` before the FairPlay code was reached.
- Amazon's `script.module.mechanicalsoup`, `script.module.amazoncaptcha` and
  `script.module.pyautogui` have to be the `+matrix.1` zips from the
  repository's `packages-py3/` directory. The copies at the repository root
  declare `xbmc.python` 2.25.0 and Kodi refuses them.
- The four SlyGuy patches needed nothing more.

Where the add-ons come from, all on GitHub:

| Add-on | Source |
| --- | --- |
| `plugin.video.plexondemand`, `plugin.video.appletv`, `script.module.skipbuttons` | `Breezyslasher/Kodi-Addons`, versioned zips under `zips/` |
| `plugin.video.amazon-test` 1.2.5~beta1 | `Sandmann79/xbmc`, the `plugin.video.amazon-test` directory of `master` (the newest zip is 1.2.4); modules from `packages-py3/` |
| `slyguy.disney.plus`, `slyguy.paramount.plus`, `slyguy.max`, `slyguy.hulu` | `matthuisman/slyguy.addons`, versioned zips, with `script.module.slyguy`, `slyguy.dependencies` and `repository.slyguy` |

### Plex on Demand, played through Kodi

On 2026-11-29, on macOS 26 (Apple Silicon) with this branch, a Plex account
signed in, and the add-on at 2026.11.24 (the patch applies cleanly):

- Five titles (Jesse Stone: Stone Cold, Night Passage, Death in Paradise, No
  Remorse, Innocents Lost) list an HLS part with `drm=fairplay` and a
  `license` and `certificate`, go to `CAVPlayerDarwin`, get a DRMtoday key
  (`skd://drmtoday?assetId=...`) and play, with the OSD and dialogs drawn over
  the picture. Output was not obscured by content protection.
- Free ad-supported titles in the same catalogue come as clear streams and
  stay with VideoPlayer. Nothing in the add-on's lists says which titles are
  protected; the log line `FairPlay part:` does.
- The add-on needs `script.module.requests` and `script.module.skipbuttons`
  (Breezyslasher's repository) installed first, or its service fails with
  `No module named 'requests'`.

### Paramount+, played through Kodi

On 2026-11-29, same setup, add-on 0.9.21 with the patch, a signed-in account:

- link.theplatform.com answers 404 for every asset type of these titles (the
  streams are under `intl_vms`), so only the API session token is left. For
  the `desktop` platform it gives Widevine DASH (`*_cenc_dash/stream.mpd`);
  for `iphone` it gives FairPlay HLS (`*_fp_precon_hls/master.m3u8`) with the
  license at `cbsi.live.ott.irdeto.com/streaming/getckc`. `appletv`, `tvos`
  and `ios` are refused.
- `cbsi.live.ott.irdeto.com` answers 403 to Kodi's user agent for both the
  certificate and the license, and 200 to Safari's or none.
- With both, the key is delivered and the title plays.

### Disney+, played through Kodi

On 2026-11-29, same setup, add-on 0.20.33 with the patch unchanged, a
signed-in account: the playback request goes to `/v7/playback/cbcs-high` with
the add-on's Android TV identity, the item goes to `CAVPlayerDarwin`, and the
two key requests (`skd://` with a base64 JSON key id) are answered by
`fairplay/v1/obtain-license`. The title plays.

### Apple TV+, played through Kodi

On 2026-11-29, same setup, add-on 2026.11.19 with the patch, a signed-in
account: Way of the Warrior Kid plays at 3840x1600 with 5.1 audio (the
add-on's Widevine path is limited to standard definition). Three key requests
(`skd://itunes.apple.com/...`) are answered by `fpsRequest`.

- The manifest URL carries a signed token, so the player hands it to AVPlayer
  exactly as the add-on gave it; rebuilding it through `CURL` re-encoded the
  query and the manifest request failed with HTTP 400.
- Live events work the same way: an F1 race from `linear.tv.apple.com` plays
  at 3840x2160 with 5.1 audio. Its keys (`skd://linear/...`, one per tier:
  `HD_H`, `AUDIO`, `FOUR_K_H`) are answered by `streaming-key-delivery` with
  the event's `service-id` and `reference-id` parameters.

### HBO Max, played through Kodi

On 2026-11-29, same setup, add-on 0.3.0 with the patch, a signed-in account:
Abbott Elementary and The Magic Faraway Tree play at 1920x1080 with 5.1
(EC-3) audio.

- `playbackInfo` returns FairPlay HLS only for the `IOS` and `TVOS` client
  names in `x-disco-client`. The add-on's `ANDROIDTV`, and `APPLETV`,
  `MACOS`, `SAFARI` and `IPAD`, get Widevine DASH whatever DRM is asked for.
- The licence server (`drm-proxy/.../license/fps/key`) wants JSON with the
  key id, the host part of the `skd://<key id>/2` URI; raw, base64 and form
  bodies get HTTP 400.
- Both titles top out at 1080p SDR, also on the add-on's own Widevine path
  and with the web player's full capability block (`videoQuality: best`,
  4K HDR video sink), so the limit is the account's plan or the title, not
  FairPlay.

### Hulu, played through Kodi

On 2026-11-29, same setup, add-on 0.5.1 with the patch, a signed-in account:
90 Day Fiancé plays at 1920x1080.

- `v6/playlist` answers a request for `FAIRPLAY` with an `HLS` manifest and
  `FMP4`/`CBCS` segments with an HLS stream (`com.apple.streamingkeydelivery`
  keys, `skd://hulu/<key id>`), `fp_server` on
  `hulu.playback.edge.bamgrid.com` and `fp_cert` as a URL, for the add-on's
  existing device identity. `FAIRPLAY` with `DASH` is refused.
- The licence server answers HTTP 400 to a raw SPC. A base64 SPC gets a
  base64 CKC; used raw, that CKC makes AVPlayer fail with CoreMedia error
  -42681.
- Audio is 5.1 only with the add-on's `ec3` setting on, as on its Widevine
  path.


### Netflix probe

`plugin.video.netflix-1.23.5-fairplay-probe.patch` (against the
SchapplM `htpc-fixes` branch) does not play anything. With
`fairplay_probe.json` in the add-on's data folder, playing a title requests
the MSL manifest without inputstream.adaptive and logs the response, redacted,
to `kodi.log` and `fairplay_probe_manifest.json`. All keys are optional:

```json
{
  "esn": "<ESN to present>",
  "profiles": ["<profile names>"],
  "params": {"drmType": "<value>", "drmVersion": 0},
  "drop": ["challenge", "challenges"]
}
```

`params` replaces keys of the manifest request, `profiles` replaces the
profile list, `drop` removes keys. Without the file the add-on is unchanged.
The debug-level `manifest.json` the add-on saves is not redacted.

### Amazon Prime Video, played through Kodi

On 2026-11-29, same setup, Sandmann79's `plugin.video.amazon-test`
1.2.5~beta1 (Python 3 dependencies from the repository's `packages-py3`) with
the patch, a signed-in Prime account: Tom Clancy's Jack Ryan: Ghost War plays
at 1920x800.

- The older `catalog/GetPlaybackResources` the add-on uses returns FairPlay
  HLS and the certificate when asked with `deviceDrmOverride=FairPlay`,
  `deviceStreamingTechnologyOverride=HLS` and `operatingSystemName=Mac OS X`,
  but refuses every `FairPlayLicense` request (`PRS.InvalidRequest`).
- The web player's flow works. The title page carries a `playbackEnvelope`
  for the trailer and one for the feature; the feature's `playbackID` is the
  `titleId`. `POST /playback/prs/GetVodPlaybackResources` (JSON as
  `text/plain`, with `deviceTypeID`, `deviceID`, `marketplaceID` and
  `gascEnabled` in the query) returns the HLS URL set, the certificate and
  `sessionization.sessionHandoffToken`. `POST /playback/drm-vod/GetFairPlayLicense`
  with `{playbackEnvelope, sessionHandoffToken, licenseChallenge}` answers with
  the CKC at `fairPlayLicense/license`.
- The SPC has to be made for the whole key URI (`content_id` `{SKD}`); with
  the bare key id the licence service answers `Invalid`.
- Browsing in this add-on version failed with `TypeError: argument of type
  'NoneType' is not a container` in `_LazyLoad`. Its new batched page loading
  fetches up to four pages per pass but processes only the last one, outside
  the per-page loop; when that page fails (`getLandingPage` answers HTTP 400
  past the end of a list) it runs on `None`. `plugin.video.amazon-test-1.2.5beta1-browse-fix.patch`
  moves the processing into the per-page loop; it is independent of FairPlay
  and applies on its own.

