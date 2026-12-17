import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let administrator = FlutterMethodChannel(
      name: "com.oxbowapp.oxbow/administrator",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    administrator.setMethodCallHandler { call, result in
      guard call.method == "copyPassword" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard UIApplication.shared.applicationState == .active,
            let arguments = call.arguments as? [String: Any],
            let seconds = arguments["expirySeconds"] as? Int, (1...300).contains(seconds),
            let password = arguments["password"] as? String, !password.isEmpty else {
        result(false)
        return
      }
      UIPasteboard.general.setItems(
        [["public.utf8-plain-text": password]],
        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(TimeInterval(seconds))]
      )
      result(true)
    }
  }
}
