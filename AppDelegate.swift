import Flutter
import UIKit
import UniformTypeIdentifiers
import WebKit

class FilePickerHelper: NSObject, UIDocumentPickerDelegate {
  var completion: ((String?) -> Void)?

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let url = urls.first else {
      completion?(nil)
      completion = nil
      return
    }
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed { url.stopAccessingSecurityScopedResource() }
    }
    if let data = try? Data(contentsOf: url),
       var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) {
      if text.hasPrefix("\u{FEFF}") {
        text.removeFirst()
      }
      completion?(text)
    } else {
      completion?(nil)
    }
    completion = nil
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    completion?(nil)
    completion = nil
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let pickerHelper = FilePickerHelper()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let keyWin = scenes.flatMap { $0.windows }.first { $0.isKeyWindow } ?? scenes.flatMap { $0.windows }.first
    var top = keyWin?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "GarenaCookieBridge") {
      let channel = FlutterMethodChannel(
        name: "garena_checker/cookies",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { [weak self] call, result in
        let store = WKWebsiteDataStore.default()
        switch call.method {
        case "getCookies":
          let args = call.arguments as? [String: Any]
          let urlStr = (args?["url"] as? String) ?? "https://lienquan.hotro.garena.vn/"
          let targetHost = (URL(string: urlStr)?.host ?? "lienquan.hotro.garena.vn").lowercased()
          store.httpCookieStore.getAllCookies { cookies in
            var exactFirst: [(String, String)] = []
            var parentSecond: [(String, String)] = []
            for c in cookies {
              let rawDom = c.domain.lowercased()
              let dom = rawDom.hasPrefix(".") ? String(rawDom.dropFirst()) : rawDom
              if dom == targetHost {
                exactFirst.append((c.name, c.value))
              } else if targetHost.hasSuffix("." + dom) && (rawDom.hasPrefix(".") || dom == "hotro.garena.vn") {
                parentSecond.append((c.name, c.value))
              }
            }
            var seen = Set<String>()
            var parts: [String] = []
            for (name, val) in (exactFirst + parentSecond) {
              if !seen.contains(name) {
                seen.insert(name)
                parts.append("\(name)=\(val)")
              }
            }
            result(parts.joined(separator: "; "))
          }
        case "clearCookies":
          let types: Set<String> = [WKWebsiteDataTypeCookies, WKWebsiteDataTypeSessionStorage, WKWebsiteDataTypeLocalStorage]
          store.removeData(ofTypes: types, modifiedSince: Date.distantPast) {
            result(true)
          }
        case "getUserAgent":
          result("")
        case "pickTextFile":
          DispatchQueue.main.async {
            guard let self = self, let vc = self.topViewController() else {
              result(nil)
              return
            }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.text, .json, .commaSeparatedText, .data])
            picker.allowsMultipleSelection = false
            self.pickerHelper.completion = { text in
              result(text)
            }
            picker.delegate = self.pickerHelper
            vc.present(picker, animated: true)
          }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }
}
