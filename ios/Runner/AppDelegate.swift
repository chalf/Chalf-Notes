import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  static weak var shared: AppDelegate?

  private static let clipboardChannelName = "com.chalf.notes/system_clipboard"
  private static let externalPdfChannelName = "com.chalf.notes/external_pdf"
  private static let maxImageBytes = 20 * 1024 * 1024
  private static let maxPdfBytes = 100 * 1024 * 1024

  private var clipboardChannel: FlutterMethodChannel?
  private var externalPdfChannel: FlutterMethodChannel?
  private let pdfStateLock = NSLock()
  private var isDartReadyForExternalPdf = false
  private var pendingExternalPdfOrder: [String] = []
  private var pendingExternalPdfs: [String: [String: String]] = [:]
  private var pendingExternalPdfErrors: [String] = []
  private var inFlightPdfSourceKeys: Set<String> = []
  private var activePdfSourceKeys: Set<String> = []
  private var activeTempPdfPaths: Set<String> = []

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    AppDelegate.shared = self
    cleanupStaleExternalPdfCacheAsync()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    AppDelegate.shared = self
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    let channel = FlutterMethodChannel(
      name: Self.clipboardChannelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(["status": "none"])
        return
      }
      switch call.method {
      case "hasClipboardImage":
        result(UIPasteboard.general.hasImages)
      case "readClipboardImage":
        self.readClipboardImageAsync(result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    clipboardChannel = channel

    let pdfChannel = FlutterMethodChannel(
      name: Self.externalPdfChannelName,
      binaryMessenger: messenger
    )
    pdfChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "markExternalPdfReady":
        self.pdfStateLock.lock()
        self.isDartReadyForExternalPdf = true
        let snapshot = self.pendingExternalPdfOrder.compactMap { self.pendingExternalPdfs[$0] }
        let errors = self.pendingExternalPdfErrors
        self.pendingExternalPdfErrors.removeAll()
        self.pdfStateLock.unlock()
        result(snapshot)
        for code in errors {
          DispatchQueue.main.async {
            self.externalPdfChannel?.invokeMethod(
              "onExternalPdfError",
              arguments: ["code": code]
            )
          }
        }
      case "consumeInitialExternalPdf":
        self.pdfStateLock.lock()
        self.isDartReadyForExternalPdf = true
        var first: [String: String]? = nil
        if !self.pendingExternalPdfOrder.isEmpty {
          let firstId = self.pendingExternalPdfOrder.removeFirst()
          first = self.pendingExternalPdfs.removeValue(forKey: firstId)
        }
        self.pdfStateLock.unlock()
        result(first)
      case "ackExternalPdf":
        if let args = call.arguments as? [String: Any],
           let requestId = args["requestId"] as? String,
           !requestId.isEmpty {
          self.pdfStateLock.lock()
          self.pendingExternalPdfs.removeValue(forKey: requestId)
          self.pendingExternalPdfOrder.removeAll { $0 == requestId }
          self.pdfStateLock.unlock()
        }
        result(true)
      case "releaseExternalPdf":
        let args = call.arguments as? [String: Any]
        let sourceKey = args?["sourceKey"] as? String
        let path = args?["path"] as? String
        self.pdfStateLock.lock()
        if let sourceKey = sourceKey, !sourceKey.isEmpty {
          self.activePdfSourceKeys.remove(sourceKey)
        }
        if let path = path, !path.isEmpty {
          self.activeTempPdfPaths.remove(path)
        }
        self.pdfStateLock.unlock()
        if let path = path, !path.isEmpty {
          self.deleteExternalTempFileAsync(path)
        }
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    externalPdfChannel = pdfChannel
  }

  private func externalPdfTempDirectory() -> URL {
    return URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("external_pdf", isDirectory: true)
  }

  private func cleanupStaleExternalPdfCacheAsync() {
    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self = self else { return }
      let tempDir = self.externalPdfTempDirectory()
      guard let files = try? FileManager.default.contentsOfDirectory(
        at: tempDir,
        includingPropertiesForKeys: nil
      ) else { return }
      self.pdfStateLock.lock()
      let active = self.activeTempPdfPaths
      self.pdfStateLock.unlock()
      for fileUrl in files {
        if !active.contains(fileUrl.path) {
          try? FileManager.default.removeItem(at: fileUrl)
        }
      }
    }
  }

  private func deleteExternalTempFileAsync(_ path: String) {
    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self = self else { return }
      let tempDir = self.externalPdfTempDirectory().standardizedFileURL
      let target = URL(fileURLWithPath: path).standardizedFileURL
      if target.deletingLastPathComponent().path == tempDir.path {
        try? FileManager.default.removeItem(at: target)
      }
    }
  }

  /// Streams an external PDF URL off the main thread in 64 KiB chunks into a
  /// temporary file, validating the `%PDF-` signature and 100 MB ceiling
  /// (P5c, BUG-77, BUG-80, PERF-9).
  func handleExternalPdfUrl(_ url: URL) {
    guard url.pathExtension.lowercased() == "pdf" else { return }
    let sourceKey = url.isFileURL
      ? "file:\(url.standardizedFileURL.resolvingSymlinksInPath().path)"
      : url.absoluteString

    pdfStateLock.lock()
    let alreadyTracked = activePdfSourceKeys.contains(sourceKey) ||
      inFlightPdfSourceKeys.contains(sourceKey)
    if !alreadyTracked {
      inFlightPdfSourceKeys.insert(sourceKey)
    }
    let notifyAlreadyOpen = alreadyTracked && isDartReadyForExternalPdf
    pdfStateLock.unlock()

    if alreadyTracked {
      if notifyAlreadyOpen {
        DispatchQueue.main.async { [weak self] in
          self?.externalPdfChannel?.invokeMethod(
            "onExternalPdfAlreadyOpen",
            arguments: ["sourceKey": sourceKey]
          )
        }
      }
      return
    }

    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self = self else { return }
      let accessing = url.startAccessingSecurityScopedResource()
      defer {
        if accessing {
          url.stopAccessingSecurityScopedResource()
        }
      }

      func fail(_ code: String, dest: URL? = nil) {
        if let dest = dest {
          try? FileManager.default.removeItem(at: dest)
          self.pdfStateLock.lock()
          self.activeTempPdfPaths.remove(dest.path)
          self.pdfStateLock.unlock()
        }
        self.pdfStateLock.lock()
        self.inFlightPdfSourceKeys.remove(sourceKey)
        let shouldNotify = self.isDartReadyForExternalPdf
        if !shouldNotify {
          self.pendingExternalPdfErrors.append(code)
        }
        self.pdfStateLock.unlock()
        if shouldNotify {
          DispatchQueue.main.async {
            self.externalPdfChannel?.invokeMethod(
              "onExternalPdfError",
              arguments: ["code": code]
            )
          }
        }
      }

      if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
         let declaredSize = attrs[.size] as? Int,
         declaredSize > Self.maxPdfBytes {
        fail("too_large")
        return
      }

      guard let readHandle = try? FileHandle(forReadingFrom: url) else {
        fail("read_failed")
        return
      }
      defer { readHandle.closeFile() }

      let tempDir = self.externalPdfTempDirectory()
      try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      let dest = tempDir.appendingPathComponent("\(UUID().uuidString).pdf")
      self.pdfStateLock.lock()
      self.activeTempPdfPaths.insert(dest.path)
      self.pdfStateLock.unlock()

      guard FileManager.default.createFile(atPath: dest.path, contents: nil),
            let writeHandle = try? FileHandle(forWritingTo: dest) else {
        fail("read_failed", dest: dest)
        return
      }

      var totalBytes = 0
      var headerProbe = Data()
      let chunkSize = 64 * 1024
      var exceededLimit = false
      while true {
        var chunk = Data()
        autoreleasepool {
          chunk = readHandle.readData(ofLength: chunkSize)
        }
        if chunk.isEmpty {
          break
        }
        totalBytes += chunk.count
        if totalBytes > Self.maxPdfBytes {
          exceededLimit = true
          break
        }
        if headerProbe.count < 1024 {
          let remaining = 1024 - headerProbe.count
          headerProbe.append(chunk.prefix(remaining))
        }
        writeHandle.write(chunk)
      }
      writeHandle.closeFile()

      if exceededLimit {
        fail("too_large", dest: dest)
        return
      }
      if totalBytes <= 0 || !Self.hasPdfSignature(headerProbe) {
        fail("invalid_pdf", dest: dest)
        return
      }

      let requestId = UUID().uuidString
      let fileName = url.lastPathComponent.isEmpty ? "document.pdf" : url.lastPathComponent
      let payload: [String: String] = [
        "requestId": requestId,
        "sourceKey": sourceKey,
        "path": dest.path,
        "fileName": fileName,
      ]

      self.pdfStateLock.lock()
      self.inFlightPdfSourceKeys.remove(sourceKey)
      self.activePdfSourceKeys.insert(sourceKey)
      self.pendingExternalPdfs[requestId] = payload
      self.pendingExternalPdfOrder.append(requestId)
      let shouldEmit = self.isDartReadyForExternalPdf
      self.pdfStateLock.unlock()

      if shouldEmit {
        DispatchQueue.main.async {
          self.externalPdfChannel?.invokeMethod("onExternalPdfOpened", arguments: payload)
        }
      }
    }
  }

  private static func hasPdfSignature(_ data: Data) -> Bool {
    let sig = Data([0x25, 0x50, 0x44, 0x46, 0x2D]) // %PDF-
    return data.range(of: sig) != nil
  }

  private func readClipboardImageAsync(result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let pasteboard = UIPasteboard.general
      guard pasteboard.hasImages else {
        DispatchQueue.main.async {
          result(["status": "none"])
        }
        return
      }

      let preferredTypes: [(uti: String, mime: String, ext: String)] = [
        ("public.png", "image/png", "png"),
        ("public.jpeg", "image/jpeg", "jpg"),
        ("org.webmproject.webp", "image/webp", "webp"),
        ("com.compuserve.gif", "image/gif", "gif"),
        ("public.heic", "image/heic", "heic"),
        ("public.heif", "image/heif", "heif"),
      ]

      var rawData: Data?
      var resolvedMime = "image/png"
      var resolvedExt = "png"

      for entry in preferredTypes {
        if let data = pasteboard.data(forPasteboardType: entry.uti), !data.isEmpty {
          rawData = data
          resolvedMime = entry.mime
          resolvedExt = entry.ext
          break
        }
      }

      if rawData == nil, let image = pasteboard.image {
        rawData = image.pngData()
        resolvedMime = "image/png"
        resolvedExt = "png"
      }

      guard let data = rawData, !data.isEmpty else {
        DispatchQueue.main.async {
          result(["status": "error", "code": "read_failed"])
        }
        return
      }

      if data.count > Self.maxImageBytes {
        DispatchQueue.main.async {
          result(["status": "error", "code": "too_large"])
        }
        return
      }

      let payload: [String: Any] = [
        "status": "image",
        "bytes": FlutterStandardTypedData(bytes: data),
        "mimeType": resolvedMime,
        "fileName": "clipboard.\(resolvedExt)",
      ]
      DispatchQueue.main.async {
        result(payload)
      }
    }
  }
}
