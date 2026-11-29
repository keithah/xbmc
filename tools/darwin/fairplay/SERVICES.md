# FairPlay by streaming service

Survey of what it would take for Kodi add-ons to request FairPlay HLS from each
service, done on 2026-11-29 by reading add-on and open-source client code.
**Plex, Paramount+, Disney+, Apple TV+, HBO Max, Hulu and Amazon Prime Video have been tested against a live account** (all seven play; see the README). Peacock was tested and is blocked. Nothing else has. "Verified" means the value
was read in the cited source; everything else is an inference from the shape of
the request.

Plex on Demand, Paramount+, Disney+, Apple TV+ (on-demand and live), HBO Max and
Hulu, with the
patches on this branch, are the only add-ons with a working FairPlay path so
far.

## What a service needs to be playable

1. An HLS manifest with FairPlay keys (`skd://`), as MPEG-TS SAMPLE-AES or
   fMP4 `cbcs`. `cenc`/CTR HLS that add-ons play with Widevine today will not
   work.
2. A license URL and the service's application certificate.
3. A license exchange this branch can express (see "License framing").
4. A client identity the service accepts for FairPlay. This is the most common
   unknown: most add-ons present themselves as an Android TV device.

## Candidates, best first

| Service | Add-on | Today | Outlook | Biggest unknown |
| --- | --- | --- | --- | --- |
| Plex (free on-demand) | Breezyslasher `plugin.video.plexondemand` | Clear HLS, or Widevine DASH | **Plays** with the patch (2026-11-29, see README): DRM titles get a FairPlay HLS part with license and certificate, keys from DRMtoday | None |
| Disney+ | SlyGuy `slyguy.disney.plus` | Widevine HLS, `ctr-*` scenarios | **Plays** with the patch (2026-11-29, see README): `cbcs-high` is honoured for the Android TV identity | None |
| ESPN+ | SlyGuy `slyguy.espn` | Widevine HLS, same platform as Disney+ | As Disney+ | Scenario name; license URLs are hard-coded in the add-on |
| Paramount+ | SlyGuy `slyguy.paramount.plus` | Widevine DASH/HLS | **Plays** with the patch (2026-11-29, see README): `iphone` session token gives FairPlay HLS, Irdeto needs a non-Kodi user agent | None |
| Apple TV+ | Breezyslasher `plugin.video.appletv` | Widevine HLS via a local license proxy (SD) | **Plays** on-demand and live in 4K with the patch (2026-11-29, see README) | None |
| HBO Max / discovery+ | SlyGuy `slyguy.max`, `slyguy.discovery.plus` | Widevine DASH | **HBO Max plays** with the patch (2026-11-29, see README): IOS client identity, JSON licence with `assetId` and `spc`. discovery+ is the same platform and untested | discovery+ |
| Hulu | SlyGuy `slyguy.hulu` | Widevine DASH | **Plays** with the patch (2026-11-29, see README): FAIRPLAY + HLS + CBCS in `v6/playlist`, base64 SPC and CKC | None |
| Crunchyroll | smirgol `plugin.video.crunchyroll` | Widevine | Plausible. FairPlay license URL, DRMtoday certificate URL and an iOS play path are known from other clients | Client id tied to device type |
| Zattoo | `pvr.zattoo`, `plugin.video.zattoo_com` | Widevine DASH, clear `hls7` | Plausible. One `stream_type` field | `hls7_fairplay` is inferred, certificate |
| waipu.tv | `pvr.waipu` | Widevine DASH (DRMtoday), HLS offered | Plausible | Whether the HLS is FairPlay encrypted |
| RTBF Auvio | Catch-up TV & More | Widevine | Plausible. `supportedDrms` is a request field; response has `certificateUrl` | Response for FairPlay |
| DAZN / Kayo | Maven85 `plugin.video.dazn`, SlyGuy `slyguy.kayo.sports` | Widevine DASH | Plausible. `DrmType`, `Format`, `Platform` fields | Accepted values, certificate |
| Joyn | Maven85 `plugin.video.joyn` | Widevine DASH | Plausible. `protectionSystem`, `streamingFormat`; response has `certificateUrl` | Signature secret per platform |
| Orange TV France | f-lawe `plugin.video.orange.fr` | Widevine DASH | Plausible. This is the service the 2022 proof of concept played | Apple `deviceModel`, FairPlay key system string, certificate. The 2022 changes are not published |
| Sky Go NZ | SlyGuy `slyguy.skygo.nz` | Widevine DASH | Plausible. GraphQL schema has a `FairplayLicense` type with `certificateUri` | Whether the Android app id may ask for it |
| TVNZ+, 7plus, Stan, Neon, NZ Film | SlyGuy | Widevine | Plausible. DRM and format are request fields | Values, certificates |
| Sky Sport Now, RugbyPass | SlyGuy | Widevine HLS | Plausible | Whether a FairPlay variant is returned |
| VTM GO, Streamz, TF1+, 6play | add-ons, Catch-up TV & More | Widevine DASH (DRMtoday) | Plausible | Apple device type |
| NOW / WOW / Peacock / SkyShowtime | Paco8 `plugin.video.skyott` | Widevine DASH | Blocked (2026-11-29). Signed in with the add-on, `playouts/vod` returns no assets for FAIRPLAY (or any HLS) to the add-on's Android identity; with a `COMPUTER`/`MACOSX`, `TV`/`TVOS` or `TV`/`APPLETV` user token it finds a FairPlay asset but returns `OVP_00022 No endpoints returned for asset`. The web player signs as `NBCU-WEB-v8`, the add-on as the Android app; the mismatch is the likely cause | Signing as an Apple client |
| Amazon Prime Video | Sandmann79 `plugin.video.amazon-test` | Widevine DASH | **Plays** with the patch (2026-11-29, see README): the web player's envelope flow, `GetVodPlaybackResources` and `drm-vod/GetFairPlayLicense` | Live, trailers |
| Udemy, DStv, Philo, beIN, Singtel, Magenta TV | various | Widevine | Hard. Tokens or endpoints tied to the Android client | |
| Netflix | CastagnaIT (`htpc-fixes` fork) | Widevine DASH over MSL | Unknown. No HLS: the add-on builds the DASH manifest itself, so a FairPlay path would need local HLS playlists built from the MSL manifest. A probe patch logs what the service returns for a FairPlay request (see README) | Whether the service returns FairPlay streams to an Apple client identity at all |

Not relevant: YouTube (the add-on skips DRM formats; normal videos have none),
and SlyGuy's DRM-free add-ons (Pluto TV, 9now, SBS On Demand, 10play, Nebula
and others).

## Details worth keeping

**Disney+.** Read from the web client's Safari code path and its SDK config
(`client-sdk-configs.bamgrid.com/bam-sdk/v7.0/disney-svod-3d9324fc/browser/v35.9/macosx/safari/prod.json`,
2026-11-29):

- Scenario: `{encryption}-{quality}`. The Safari config has
  `playbackEncryptionDefault: cbcs` and `mediaQualityDefault: high`, giving
  `cbcs-high`; `cbcs-regular` is the other form. The names seen in
  third-party tools (`tv-drm-cbcs` and similar) are not in the current client.
- Request attributes: `"encryption":["cbcs"]`, `"videoSegmentTypes":["FMP4"]`,
  `"supportsPlaylistFiltering":true`.
- License: `POST https://disney.playback.edge.bamgrid.com/fairplay/v1/obtain-license`
  (linear: `/fairplay/v1/channel/obtain-license`), raw SPC, raw CKC,
  `Authorization: Bearer`, plus `X-PLAYBACK-RIGHTS-AUTHORIZATION` with
  `stream.playbackRights.playbackRightsContext` from the playback response
  when present. No capability call.
- Certificate: `https://playback-certs.bamgrid.com/static/v1.0/disney/fairplay.cer`.
- Content id: everything after `skd://` (base64 JSON carrying the key id).
- The Safari client registers as `deviceFamily=browser`,
  `applicationRuntime=safari`, `deviceProfile=macosx` and sends
  `X-BAMSDK-Platform: javascript/macosx/safari`. Whether the service ties the
  scenario to that identity is unknown; the add-on registers as Android TV.
  The iPad and iPhone Safari configs default to `ctr-regular`.

**Paramount+.** `assetTypes` `HLS_FPS`, `HLS_FPS_HDR`, `HLS_FPS_PRECON` on
link.theplatform.com. Read from the web player's Safari code path (Avia
player, 2026-11-29):

- Certificate: `https://cbsi.live.ott.irdeto.com/licenseServer/streaming/v1/cbsi/getcertificate?applicationId=cbsi`,
  plain GET, binary.
- License URL: the playlist's `skd://` key URI with `https://` instead, query
  kept. The session token response has no FairPlay field.
- Content id: the `ContentId` query parameter of the key URI.
- Request: `POST`, `Content-Type: application/x-www-form-urlencoded`,
  `Authorization: Bearer <ls_session>`, body
  `spc=<url encoded base64 SPC>&<content id>`. Response: raw CKC.
- The session token call sends nothing FairPlay specific, so the add-on's
  `desktop` platform is expected to work. Not confirmed.
- Whether the segments are MPEG-TS or fMP4 was not found.

**Apple TV+.** License `POST
https://play-edge.itunes.apple.com/WebObjects/MZPlayLocal.woa/wa/fpsRequest`
with a JSON envelope: `{"streaming-request":{"version":1,"streaming-keys":
[{"lease-action":"start","id":1,"challenge":"<base64>","key-system":"...",
"uri":"<key uri>","adamId":"..."}]}}`, answered by
`streaming-response/streaming-keys/0/license` in base64. The add-on sends
`com.widevine.alpha` and the `data:` key URI; FairPlay would send the `skd://`
URI. The request template and JSON unwrapper on this branch can express that.
Leases must be released when playback stops, which the add-on does in its own
proxy.

**Plex.** DRM titles list an HLS media whose part is FairPlay next to the DASH
media. Read from Plex Web 4.163.0's Safari code path (2026-11-29):

- The part carries `drm`, `license` and `certificate`. The license URL is
  `Part.license` on the VOD host; the certificate is fetched from
  `Part.certificate` with a plain GET and used as is.
- Plex Web sends `X-Plex-Drm: fairplay` and `X-Plex-Provider-Version: 7.2` on
  provider requests, and `X-Plex-Drm: <Part.drm>` with the license request
  (as query parameters; the Widevine flow in the add-on uses headers).
- Request: raw SPC. Response: raw CKC. Content id: the key URI without
  `skd://`.
- Not seen: real `Part.license` / `Part.certificate` values, and whether the
  server lists them only for certain platforms.

**Peacock (blocked).** Tested 2026-11-29 with Paco8's `plugin.video.skyott`
signed in, against `playouts/vod`, `playouts/live` and `play-preview`:

- The Android identity the add-on uses (`MOBILE`/`ANDROID`), and `IOS`, `PC`
  and `MAC`, get `OVP_00009 No assets found for requested device capabilities`
  for FairPlay, and for any HLS.
- A user token for `COMPUTER`/`MACOSX`, `TV`/`TVOS` or `TV`/`APPLETV` finds the
  FairPlay asset (HLS, ISOBMFF, H264, AAC, the web SDK's `FAIRPLAY_HLS_ISOBMFF`)
  but gets `OVP_00022 No endpoints returned for asset`. This holds without ad
  third parties, without the `client` block, with `hdcpEnabled`, with the
  Apple token sent under Android headers, and on the live endpoint.
- Requests are signed as the Android app (`NBCU-ANDROID-v3`); the web player
  signs as `NBCU-WEB-v8`. The endpoint list is most likely withheld because
  the signing client is not an Apple-capable one.
- If an Apple-capable client were available, the rest is known from the web
  SDK: the certificate is `<licence host>/drm/certificate/fairplay.cer`, the
  licence URL is `protection.licenceAcquisitionUrl`.

**Hulu.** `POST https://play.hulu.com/v6/playlist`; `playback.drm.values`
accepts `{'type':'FAIRPLAY'}` and `playback.segments.values` accepts
`{"type":"FMP4","encryption":{"mode":"CBCS","type":"CENC"}}` and an MPEG-TS
SAMPLE-AES form (seen in a third-party client).

**Amazon.** License `POST
https://atv-ps.primevideo.com/playback/drm-vod/GetFairPlayLicense?titleId=`
with JSON `{"playbackEnvelope","sessionHandoffToken","licenseChallenge"}`; CKC
at `fairPlayLicense.license`; certificate in the playback resources at
`fairPlayApplicationCertificate.result.encodedApplicationCertificate`.

**Crunchyroll.** License
`https://cr-license-proxy.prd.crunchyrollsvc.com/v1/license/fairPlay`,
certificate `https://lic.drmtoday.com/license-server-fairplay/cert/`, play
endpoint `https://cr-play-service.prd.crunchyrollsvc.com/v1/{id}/ios/iphone/play`.

## License framing by DRM vendor

Read from the THEOplayer DRM integration samples, Shaka Player and DoveRunner
samples.

| Vendor | Request body | Response | Auth | Content id |
| --- | --- | --- | --- | --- |
| Axinom | raw SPC | raw CKC | `X-AxDRM-Message` | not sent |
| EZDRM | raw SPC | raw CKC | asset id in the URL | from the `skd://` URI |
| BAMTech (Disney+, ESPN+) | raw SPC | raw CKC | `Authorization: Bearer` | not sent |
| Irdeto Control | raw SPC, `contentId` and `keyId` in the URL | raw CKC | varies | query of the `skd://` URI |
| DRMtoday | form `spc=<url encoded base64>&<skd url>` | base64, sometimes in `<ckc>` | `dt-custom-data` | whole `skd://` URL |
| PallyCon / DoveRunner | form `spc=<base64>` | base64 | `pallycon-customdata-v2` | not sent |
| BuyDRM KeyOS | `spc=<base64>&assetId=<id>` | base64, sometimes in `<ckc>` | `x-keyos-authorization` | from the `skd://` URI |
| Azure Media Services | `spc=<base64>&assetId=<id>` | `<ckc>base64</ckc>` | `Authorization: Bearer` | from the `skd://` URI |
| VUDRM | JSON `{token, contentId, payload}` | raw CKC | `x-vudrm-token` | from the `skd://` URI |
| Verimatrix | form `spc=<base64>` or JSON `{spc}` | base64 or JSON `.ckc` | varies | host of the `skd://` URI |
| Nagra | raw SPC | JSON `.CkcMessage` (base64) | `nv-authorizations` | base64 of the URI host |
| Comcast / thePlatform | JSON `{getFairplayLicense:{releasePid, spcMessage}}` | JSON `.getFairplayLicenseResponse.ckcResponse` | token in the URL | `releasePid` |
| Apple (TV+, iTunes) | JSON envelope, base64 challenge | JSON, base64 | Bearer and media user token | key URI in the body |

The branch covers raw, base64, form and JSON request bodies through the request
template, and raw, base64, `<ckc>` and JSON responses. Not covered yet:

- A certificate that is base64 text or sits inside a JSON response.
- Any per-key value other than the key URI (`assetId`, `releasePid`).
