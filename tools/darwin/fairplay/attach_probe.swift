// Checks whether a FairPlay content key can be attached to a client-made
// CMSampleBuffer, which is what a sample buffer based player would need.
// Run with: swift attach_probe.swift

import AVFoundation
import CoreMedia

let certificateURL = URL(string: "https://tools.axinom.com/FPScert/fairplay.cer")!
let licenseURL = URL(string: "https://drm-fairplay-licensing.axprod.net/AcquireLicense")!
let skd = "skd://302f80dd-411e-4886-bca5-bb1f8018a024:77FD1889AAF4143B085548B3C0F95B9A"
let token =
  "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.ewogICJ2ZXJzaW9uIjogMSwKICAiY29tX2tleV9pZCI6ICI2OWU1NDA4OC1lOWUwLTQ1MzAtOGMxYS0xZWI2ZGNkMGQxNGUiLAogICJtZXNzYWdlIjogewogICAgInR5cGUiOiAiZW50aXRsZW1lbnRfbWVzc2FnZSIsCiAgICAidmVyc2lvbiI6IDIsCiAgICAibGljZW5zZSI6IHsKICAgICAgImFsbG93X3BlcnNpc3RlbmNlIjogdHJ1ZQogICAgfSwKICAgICJjb250ZW50X2tleXNfc291cmNlIjogewogICAgICAiaW5saW5lIjogWwogICAgICAgIHsKICAgICAgICAgICJpZCI6ICIzMDJmODBkZC00MTFlLTQ4ODYtYmNhNS1iYjFmODAxOGEwMjQiLAogICAgICAgICAgImVuY3J5cHRlZF9rZXkiOiAicm9LQWcwdDdKaTFpNDNmd3YremZ0UT09IiwKICAgICAgICAgICJ1c2FnZV9wb2xpY3kiOiAiUG9saWN5IEEiCiAgICAgICAgfQogICAgICBdCiAgICB9LAogICAgImNvbnRlbnRfa2V5X3VzYWdlX3BvbGljaWVzIjogWwogICAgICB7CiAgICAgICAgIm5hbWUiOiAiUG9saWN5IEEiLAogICAgICAgICJwbGF5cmVhZHkiOiB7CiAgICAgICAgICAibWluX2RldmljZV9zZWN1cml0eV9sZXZlbCI6IDE1MCwKICAgICAgICAgICJwbGF5X2VuYWJsZXJzIjogWwogICAgICAgICAgICAiNzg2NjI3RDgtQzJBNi00NEJFLThGODgtMDhBRTI1NUIwMUE3IgogICAgICAgICAgXQogICAgICAgIH0KICAgICAgfQogICAgXQogIH0KfQ._NfhLVY7S6k8TJDWPeMPhUawhympnrk6WAZHOVjER6M"

func probeAttach(_ key: AVContentKey) {
  var format: CMFormatDescription?
  CMVideoFormatDescriptionCreate(
    allocator: kCFAllocatorDefault, codecType: kCMVideoCodecType_H264, width: 1280, height: 720,
    extensions: nil, formatDescriptionOut: &format)

  var block: CMBlockBuffer?
  CMBlockBufferCreateWithMemoryBlock(
    allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: 1024,
    blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
    dataLength: 1024, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)

  var sample: CMSampleBuffer?
  var size = 1024
  CMSampleBufferCreateReady(
    allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
    sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
    sampleSizeArray: &size, sampleBufferOut: &sample)

  guard let sample else {
    print("RESULT: could not create a sample buffer")
    exit(1)
  }

  var error: NSError?
  if AVSampleBufferAttachContentKey(sample, key, &error) {
    print("RESULT: attach succeeded, the sample buffer route is open")
  } else {
    print("RESULT: attach refused: \(String(describing: error))")
  }
  exit(0)
}

final class Delegate: NSObject, AVContentKeySessionDelegate {
  func contentKeySession(_ session: AVContentKeySession, didProvide keyRequest: AVContentKeyRequest)
  {
    guard let certificate = try? Data(contentsOf: certificateURL) else {
      print("RESULT: certificate download failed")
      exit(1)
    }
    let contentId = Data(skd.dropFirst("skd://".count).utf8)
    keyRequest.makeStreamingContentKeyRequestData(
      forApp: certificate, contentIdentifier: contentId, options: nil
    ) { spc, error in
      guard let spc else {
        print("RESULT: no SPC: \(String(describing: error))")
        exit(1)
      }
      print("SPC: \(spc.count) bytes")

      var request = URLRequest(url: licenseURL)
      request.httpMethod = "POST"
      request.httpBody = spc
      request.setValue(token, forHTTPHeaderField: "X-AxDRM-Message")
      request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
      URLSession.shared.dataTask(with: request) { data, response, error in
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let data, status == 200 else {
          print("RESULT: license request failed, HTTP \(status): \(String(describing: error))")
          exit(1)
        }
        let ckc = Data(base64Encoded: data) ?? data
        print("CKC: \(ckc.count) bytes (base64 response: \(ckc.count != data.count))")
        keyRequest.processContentKeyResponse(
          AVContentKeyResponse(fairPlayStreamingKeyResponseData: ckc))
        probeAttach(keyRequest.contentKey)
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

let delegate = Delegate()
let session = AVContentKeySession(keySystem: .fairPlayStreaming)
session.setDelegate(delegate, queue: DispatchQueue(label: "probe"))
session.processContentKeyRequest(withIdentifier: skd, initializationData: nil, options: nil)
RunLoop.main.run()
