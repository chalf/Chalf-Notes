import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let clipboardChannelName = "com.chalf.notes/system_clipboard"
  private static let maxImageBytes = 20 * 1024 * 1024

  private var clipboardChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: Self.clipboardChannelName,
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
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
