// Plays a FairPlay HLS stream with AVPlayer outside Kodi and reports progress,
// to tell stream or license problems apart from Kodi integration problems.
// Run with: swift avplayer_probe.swift <file.strm>

import AVFoundation

guard CommandLine.arguments.count == 2,
  let text = try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
else {
  print("usage: swift avplayer_probe.swift <file.strm>")
  exit(2)
}

let lines = text.split(separator: "\n").map(String.init)
let property = "#KODIPROP:inputstream.adaptive.drm="
guard let propertyLine = lines.first(where: { $0.hasPrefix(property) }),
  let manifest = lines.last(where: { !$0.hasPrefix("#") }).flatMap(URL.init(string:)),
  let json = try? JSONSerialization.jsonObject(
    with: Data(propertyLine.dropFirst(property.count).utf8)) as? [String: [String: Any]],
  let license = json["com.apple.fps"]?["license"] as? [String: String],
  let licenseURL = license["server_url"].flatMap(URL.init(string:)),
  let certificateURL = license["server_certificate_url"].flatMap(URL.init(string:))
else {
  print("RESULT: could not read the FairPlay configuration from the file")
  exit(2)
}

var headers: [String: String] = [:]
for pair in (license["req_headers"] ?? "").split(separator: "&") {
  let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
  if parts.count == 2 {
    headers[parts[0]] = parts[1].removingPercentEncoding ?? parts[1]
  }
}

final class Delegate: NSObject, AVContentKeySessionDelegate {
  let licenseURL: URL
  let certificateURL: URL
  let headers: [String: String]

  init(licenseURL: URL, certificateURL: URL, headers: [String: String]) {
    self.licenseURL = licenseURL
    self.certificateURL = certificateURL
    self.headers = headers
  }

  func contentKeySession(_ session: AVContentKeySession, didProvide keyRequest: AVContentKeyRequest)
  {
    guard let identifier = keyRequest.identifier as? String,
      let certificate = try? Data(contentsOf: certificateURL)
    else {
      print("RESULT: no key identifier or certificate")
      exit(1)
    }
    print("key request: \(identifier)")
    let contentId = identifier.hasPrefix("skd://") ? String(identifier.dropFirst(6)) : identifier
    keyRequest.makeStreamingContentKeyRequestData(
      forApp: certificate, contentIdentifier: Data(contentId.utf8), options: nil
    ) { spc, error in
      guard let spc else {
        print("RESULT: no SPC: \(String(describing: error))")
        exit(1)
      }
      var request = URLRequest(url: self.licenseURL)
      request.httpMethod = "POST"
      request.httpBody = spc
      request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
      for (name, value) in self.headers {
        request.setValue(value, forHTTPHeaderField: name)
      }
      URLSession.shared.dataTask(with: request) { data, response, error in
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let data, status == 200 else {
          print("RESULT: license request failed, HTTP \(status): \(String(describing: error))")
          exit(1)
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
    print("RESULT: key request failed: \(error)")
    exit(1)
  }
}

let delegate = Delegate(licenseURL: licenseURL, certificateURL: certificateURL, headers: headers)
let session = AVContentKeySession(keySystem: .fairPlayStreaming)
session.setDelegate(delegate, queue: DispatchQueue(label: "probe"))

let asset = AVURLAsset(url: manifest)
session.addContentKeyRecipient(asset)
let item = AVPlayerItem(asset: asset)
let player = AVPlayer(playerItem: item)
player.play()

var ticks = 0
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
  ticks += 1
  let seconds = player.currentTime().seconds
  print(
    "t=\(ticks)s status=\(item.status.rawValue) position=\(String(format: "%.1f", seconds))"
      + " size=\(item.presentationSize) error=\(String(describing: item.error))")
  if item.status == .failed {
    print("RESULT: playback failed")
    exit(1)
  }
  if ticks == 20 {
    print(seconds > 5 ? "RESULT: playing" : "RESULT: not progressing")
    exit(seconds > 5 ? 0 : 1)
  }
}
RunLoop.main.run()
