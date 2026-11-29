// Demuxes a FairPlay cbcs fMP4 HLS stream itself and feeds the still encrypted
// samples to an AVSampleBufferDisplayLayer, which is what a Kodi pipeline that
// keeps its own demuxers would do.
// Build: swiftc -O samplebuffer_probe.swift -o samplebuffer_probe
// Run:   ./samplebuffer_probe <file.strm> [--no-key] [--no-attach] [--no-subsamples]

import AVFoundation
import AppKit
import CoreMedia

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ message: String) -> Never {
  print("RESULT: \(message)")
  exit(1)
}

// MARK: - Configuration from the .strm file

let arguments = CommandLine.arguments
let attachKey = !arguments.contains("--no-key")
let attachSubsamples = !arguments.contains("--no-subsamples")
let manualAttach = !arguments.contains("--no-attach")
guard arguments.count >= 2, let text = try? String(contentsOfFile: arguments[1], encoding: .utf8)
else {
  print("usage: samplebuffer_probe <file.strm> [--no-key] [--no-subsamples]")
  exit(2)
}

struct Config {
  var manifest: URL
  var licenseURL: URL
  var certificateURL: URL
  var headers: [String: String] = [:]
}

func readConfig(_ text: String) -> Config? {
  let lines = text.split(separator: "\n").map(String.init)
  let property = "#KODIPROP:inputstream.adaptive.drm="
  guard let propertyLine = lines.first(where: { $0.hasPrefix(property) }),
    let manifest = lines.last(where: { !$0.hasPrefix("#") }).flatMap(URL.init(string:)),
    let json = try? JSONSerialization.jsonObject(
      with: Data(propertyLine.dropFirst(property.count).utf8)) as? [String: [String: Any]],
    let license = json["com.apple.fps"]?["license"] as? [String: String],
    let licenseURL = license["server_url"].flatMap(URL.init(string:)),
    let certificateURL = license["server_certificate_url"].flatMap(URL.init(string:))
  else { return nil }
  var config = Config(manifest: manifest, licenseURL: licenseURL, certificateURL: certificateURL)
  for pair in (license["req_headers"] ?? "").split(separator: "&") {
    let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
    if parts.count == 2 {
      config.headers[parts[0]] = parts[1].removingPercentEncoding ?? parts[1]
    }
  }
  return config
}

let config: Config = {
  guard let config = readConfig(text) else {
    fail("could not read the FairPlay configuration from the file")
  }
  return config
}()

// MARK: - HLS playlists

func fetch(_ url: URL) -> Data {
  guard let data = try? Data(contentsOf: url) else { fail("download failed: \(url)") }
  return data
}

func attribute(_ name: String, in line: String) -> String? {
  guard let range = line.range(of: name + "=\"") else { return nil }
  let rest = line[range.upperBound...]
  return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
}

var playlistURL = config.manifest
var playlist = String(decoding: fetch(playlistURL), as: UTF8.self)
  .split(separator: "\n").map(String.init)
if playlist.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }) {
  guard let variant = playlist.first(where: { !$0.hasPrefix("#") && !$0.isEmpty }),
    let url = URL(string: variant, relativeTo: playlistURL)
  else { fail("no variant in the master playlist") }
  playlistURL = url
  playlist = String(decoding: fetch(url), as: UTF8.self).split(separator: "\n").map(String.init)
}

guard let skd = playlist.compactMap({ attribute("URI", in: $0) }).first(where: {
  $0.hasPrefix("skd://")
}),
  let initName = playlist.first(where: { $0.hasPrefix("#EXT-X-MAP") }).flatMap({
    attribute("URI", in: $0)
  }),
  let initURL = URL(string: initName, relativeTo: playlistURL)
else { fail("the media playlist has no skd:// key or no EXT-X-MAP") }
let segmentURLs = playlist.filter { !$0.hasPrefix("#") && !$0.isEmpty }.prefix(2).compactMap {
  URL(string: $0, relativeTo: playlistURL)
}
print("variant: \(playlistURL.lastPathComponent) key: \(skd)")

// MARK: - fMP4 parsing

struct Box {
  var type: String
  var body: Range<Int>
  var whole: Range<Int>
}

extension Data {
  func u8(_ at: Int) -> Int { Int(self[startIndex + at]) }
  func u16(_ at: Int) -> Int { u8(at) << 8 | u8(at + 1) }
  func u32(_ at: Int) -> Int { u16(at) << 16 | u16(at + 2) }
  func u64(_ at: Int) -> Int { u32(at) << 32 | u32(at + 4) }

  func boxes(in range: Range<Int>) -> [Box] {
    var result: [Box] = []
    var offset = range.lowerBound
    while offset + 8 <= range.upperBound {
      var size = u32(offset)
      var header = 8
      if size == 1 {
        size = u64(offset + 8)
        header = 16
      } else if size == 0 {
        size = range.upperBound - offset
      }
      guard size >= header, offset + size <= range.upperBound else { break }
      let type = String(decoding: self[(startIndex + offset + 4)..<(startIndex + offset + 8)],
        as: Unicode.ASCII.self)
      result.append(Box(type: type, body: (offset + header)..<(offset + size),
          whole: offset..<(offset + size)))
      offset += size
    }
    return result
  }

  func find(_ path: [String], in range: Range<Int>) -> Box? {
    guard let first = path.first,
      let box = boxes(in: range).first(where: { $0.type == first })
    else { return nil }
    return path.count == 1 ? box : find(Array(path.dropFirst()), in: box.body)
  }
}

let initData = fetch(initURL)
guard
  let mdia = initData.find(["moov", "trak", "mdia"], in: 0..<initData.count),
  let mdhd = initData.find(["mdhd"], in: mdia.body),
  let stsd = initData.find(["minf", "stbl", "stsd"], in: mdia.body),
  let entry = initData.boxes(in: (stsd.body.lowerBound + 8)..<stsd.body.upperBound).first
else { fail("could not parse the init segment") }
let timescale = Int32(
  initData.u8(mdhd.body.lowerBound) == 1
    ? initData.u32(mdhd.body.lowerBound + 20) : initData.u32(mdhd.body.lowerBound + 12))
print("sample entry: \(entry.type), \(entry.whole.count) bytes, timescale \(timescale)")

var format: CMFormatDescription?
let entryBytes = [UInt8](initData[entry.whole])
let formatStatus = CMVideoFormatDescriptionCreateFromBigEndianImageDescriptionData(
  allocator: kCFAllocatorDefault, bigEndianImageDescriptionData: entryBytes,
  size: entryBytes.count, stringEncoding: CFStringGetSystemEncoding(), flavor: .isoFamily,
  formatDescriptionOut: &format)
guard let format else { fail("no format description from the sample entry: \(formatStatus)") }
print("format description: \(format)")

struct Sample {
  var range: Range<Int>
  var decodeTime: Int
  var duration: Int
  var compositionOffset: Int
  var sync: Bool
  var subsamples: [(clear: Int, protected: Int)] = []
}

func samples(in data: Data) -> [Sample] {
  var result: [Sample] = []
  let top = data.boxes(in: 0..<data.count)
  for moof in top where moof.type == "moof" {
    guard let traf = data.find(["traf"], in: moof.body),
      let tfhd = data.find(["tfhd"], in: traf.body),
      let trun = data.find(["trun"], in: traf.body)
    else { continue }

    var cursor = tfhd.body.lowerBound
    let tfhdFlags = data.u32(cursor) & 0xffffff
    cursor += 8
    var defaultDuration = 0
    var defaultSize = 0
    var defaultFlags = 0
    if tfhdFlags & 0x1 != 0 { cursor += 8 }
    if tfhdFlags & 0x2 != 0 { cursor += 4 }
    if tfhdFlags & 0x8 != 0 { defaultDuration = data.u32(cursor); cursor += 4 }
    if tfhdFlags & 0x10 != 0 { defaultSize = data.u32(cursor); cursor += 4 }
    if tfhdFlags & 0x20 != 0 { defaultFlags = data.u32(cursor); cursor += 4 }

    var decodeTime = 0
    if let tfdt = data.find(["tfdt"], in: traf.body) {
      decodeTime = data.u8(tfdt.body.lowerBound) == 1
        ? data.u64(tfdt.body.lowerBound + 4) : data.u32(tfdt.body.lowerBound + 4)
    }

    cursor = trun.body.lowerBound
    let version = data.u8(cursor)
    let trunFlags = data.u32(cursor) & 0xffffff
    let count = data.u32(cursor + 4)
    cursor += 8
    var dataOffset = moof.whole.lowerBound
    if trunFlags & 0x1 != 0 { dataOffset += Int(Int32(truncatingIfNeeded: data.u32(cursor))); cursor += 4 }
    var firstFlags: Int?
    if trunFlags & 0x4 != 0 { firstFlags = data.u32(cursor); cursor += 4 }

    let first = result.count
    for index in 0..<count {
      var duration = defaultDuration
      var size = defaultSize
      var flags = index == 0 ? (firstFlags ?? defaultFlags) : defaultFlags
      var offset = 0
      if trunFlags & 0x100 != 0 { duration = data.u32(cursor); cursor += 4 }
      if trunFlags & 0x200 != 0 { size = data.u32(cursor); cursor += 4 }
      if trunFlags & 0x400 != 0 { flags = data.u32(cursor); cursor += 4 }
      if trunFlags & 0x800 != 0 {
        offset = version == 0 ? data.u32(cursor) : Int(Int32(truncatingIfNeeded: data.u32(cursor)))
        cursor += 4
      }
      result.append(Sample(range: dataOffset..<(dataOffset + size), decodeTime: decodeTime,
          duration: duration, compositionOffset: offset, sync: flags & 0x10000 == 0))
      dataOffset += size
      decodeTime += duration
    }

    // The stream uses a constant IV, so senc carries only subsample maps.
    if let senc = data.find(["senc"], in: traf.body) {
      cursor = senc.body.lowerBound
      let sencFlags = data.u32(cursor) & 0xffffff
      let sencCount = data.u32(cursor + 4)
      cursor += 8
      if sencFlags & 0x2 != 0 {
        for index in 0..<min(sencCount, count) {
          let entries = data.u16(cursor)
          cursor += 2
          for _ in 0..<entries {
            result[first + index].subsamples.append((data.u16(cursor), data.u32(cursor + 2)))
            cursor += 6
          }
        }
      }
    }
  }
  return result
}

func makeSampleBuffer(_ sample: Sample, from data: Data) -> CMSampleBuffer {
  var block: CMBlockBuffer?
  CMBlockBufferCreateWithMemoryBlock(
    allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: sample.range.count,
    blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
    dataLength: sample.range.count, flags: kCMBlockBufferAssureMemoryNowFlag,
    blockBufferOut: &block)
  data.subdata(in: sample.range).withUnsafeBytes {
    _ = CMBlockBufferReplaceDataBytes(
      with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0,
      dataLength: sample.range.count)
  }

  var timing = CMSampleTimingInfo(
    duration: CMTime(value: CMTimeValue(sample.duration), timescale: timescale),
    presentationTimeStamp: CMTime(
      value: CMTimeValue(sample.decodeTime + sample.compositionOffset), timescale: timescale),
    decodeTimeStamp: CMTime(value: CMTimeValue(sample.decodeTime), timescale: timescale))
  var size = sample.range.count
  var buffer: CMSampleBuffer?
  CMSampleBufferCreateReady(
    allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
    sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
    sampleSizeArray: &size, sampleBufferOut: &buffer)
  guard let buffer else { fail("could not create a sample buffer") }

  let attachments = unsafeBitCast(
    CFArrayGetValueAtIndex(
      CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true)!, 0),
    to: CFMutableDictionary.self)
  func set(_ key: CFString, _ value: CFTypeRef) {
    CFDictionarySetValue(
      attachments, Unmanaged.passUnretained(key).toOpaque(),
      Unmanaged.passUnretained(value).toOpaque())
  }
  if !sample.sync {
    set(kCMSampleAttachmentKey_NotSync, kCFBooleanTrue)
  }
  if attachSubsamples && !sample.subsamples.isEmpty {
    var pairs: [UInt32] = []
    for subsample in sample.subsamples {
      pairs.append(UInt32(subsample.clear))
      pairs.append(UInt32(subsample.protected))
    }
    let auxiliary = pairs.withUnsafeBufferPointer { Data(buffer: $0) } as CFData
    set(kCMSampleAttachmentKey_CryptorSubsampleAuxiliaryData, auxiliary)
  }
  return buffer
}

var buffers: [CMSampleBuffer] = []
for url in segmentURLs {
  let data = fetch(url)
  let parsed = samples(in: data)
  buffers += parsed.map { makeSampleBuffer($0, from: data) }
}
print("samples: \(buffers.count), subsample maps attached: \(attachSubsamples)")
guard !buffers.isEmpty else { fail("no samples parsed") }

// MARK: - Display

let application = NSApplication.shared
application.setActivationPolicy(.regular)
let window = NSWindow(
  contentRect: NSRect(x: 200, y: 200, width: 960, height: 540),
  styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = "samplebuffer_probe"
let layer = AVSampleBufferDisplayLayer()
layer.videoGravity = .resizeAspect
layer.backgroundColor = NSColor.darkGray.cgColor
window.contentView?.wantsLayer = true
layer.frame = window.contentView!.bounds
window.contentView?.layer?.addSublayer(layer)
window.makeKeyAndOrderFront(nil)
application.activate(ignoringOtherApps: true)

var timebase: CMTimebase?
CMTimebaseCreateWithSourceClock(
  allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
layer.controlTimebase = timebase

var decodeFailure: String?
NotificationCenter.default.addObserver(
  forName: .AVSampleBufferDisplayLayerFailedToDecode, object: layer, queue: .main
) { notification in
  decodeFailure = String(describing: notification.userInfo ?? [:])
  print("decode failure: \(decodeFailure!)")
}

func start(with key: AVContentKey?) {
  if let key, manualAttach {
    var attached = 0
    for buffer in buffers {
      var error: NSError?
      if AVSampleBufferAttachContentKey(buffer, key, &error) {
        attached += 1
      } else if attached == 0 {
        fail("attach refused: \(String(describing: error))")
      }
    }
    print("content key attached to \(attached) samples")
  }
  for buffer in buffers {
    layer.enqueue(buffer)
  }
  CMTimebaseSetTime(timebase!, time: CMSampleBufferGetPresentationTimeStamp(buffers[0]))
  CMTimebaseSetRate(timebase!, rate: 1)

  var ticks = 0
  Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
    ticks += 1
    print(
      "t=\(ticks)s status=\(layer.status.rawValue) error=\(String(describing: layer.error))"
        + " flush=\(layer.requiresFlushToResumeDecoding)"
        + " obscured=\(layer.isOutputObscuredDueToInsufficientExternalProtection)")
    if ticks == 8 {
      let failed = layer.status == .failed || decodeFailure != nil
      print(failed ? "RESULT: the layer rejected the samples" : "RESULT: no decode error reported")
      exit(failed ? 1 : 0)
    }
  }
}

// MARK: - FairPlay key

final class Recipient: NSObject, AVContentKeyRecipient {
  var mayRequireContentKeysForMediaDataProcessing: Bool { true }

  func contentKeySession(_ contentKeySession: AVContentKeySession, didProvide contentKey: AVContentKey)
  {
    print("content key provided")
    DispatchQueue.main.async { start(with: contentKey) }
  }
}

final class Delegate: NSObject, AVContentKeySessionDelegate {
  func contentKeySession(_ session: AVContentKeySession, didProvide keyRequest: AVContentKeyRequest)
  {
    guard let identifier = keyRequest.identifier as? String,
      let certificate = try? Data(contentsOf: config.certificateURL)
    else { fail("no key identifier or certificate") }
    let contentId = identifier.hasPrefix("skd://") ? String(identifier.dropFirst(6)) : identifier
    keyRequest.makeStreamingContentKeyRequestData(
      forApp: certificate, contentIdentifier: Data(contentId.utf8), options: nil
    ) { spc, error in
      guard let spc else { fail("no SPC: \(String(describing: error))") }
      var request = URLRequest(url: config.licenseURL)
      request.httpMethod = "POST"
      request.httpBody = spc
      request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
      for (name, value) in config.headers {
        request.setValue(value, forHTTPHeaderField: name)
      }
      URLSession.shared.dataTask(with: request) { data, response, error in
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let data, status == 200 else {
          fail("license request failed, HTTP \(status): \(String(describing: error))")
        }
        print("license response: \(data.count) bytes")
        keyRequest.processContentKeyResponse(
          AVContentKeyResponse(fairPlayStreamingKeyResponseData: data))
      }.resume()
    }
  }

  func contentKeySession(
    _ session: AVContentKeySession, contentKeyRequest keyRequest: AVContentKeyRequest,
    didFailWithError error: Error
  ) {
    fail("key request failed: \(error)")
  }
}

let delegate = Delegate()
let recipient = Recipient()
let session = AVContentKeySession(keySystem: .fairPlayStreaming)
if attachKey {
  session.setDelegate(delegate, queue: DispatchQueue(label: "probe"))
  session.addContentKeyRecipient(recipient)
  for candidate in [layer, layer.sampleBufferRenderer] as [NSObject] {
    let conforms = candidate.conforms(to: AVContentKeyRecipient.self)
    print("\(type(of: candidate)) is a key recipient: \(conforms)")
    if conforms {
      session.addContentKeyRecipient(unsafeBitCast(candidate, to: AVContentKeyRecipient.self))
    }
  }
  session.processContentKeyRequest(withIdentifier: skd, initializationData: nil, options: nil)
} else {
  print("running without a content key")
  start(with: nil)
}
application.run()
