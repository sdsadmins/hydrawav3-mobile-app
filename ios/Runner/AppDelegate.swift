import AudioToolbox
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// System sound ids for the soft chimes (F-47), created once per sound.
  private var chimeSoundIds: [String: SystemSoundID] = [:]

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerChimeChannel(engineBridge.pluginRegistry)
  }

  /// `hw/chime` — plays a bundled chime as a SYSTEM sound, so the ring/silent
  /// switch mutes it and it never interrupts the session music.
  private func registerChimeChannel(_ registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "HwChime") else { return }
    let channel = FlutterMethodChannel(name: "hw/chime", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "play", let name = call.arguments as? String else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let self = self else { result(nil); return }
      var soundId = self.chimeSoundIds[name] ?? 0
      if soundId == 0 {
        let key = registrar.lookupKey(forAsset: "assets/audio/\(name).wav")
        guard let path = Bundle.main.path(forResource: key, ofType: nil) else {
          result(nil)
          return
        }
        AudioServicesCreateSystemSoundID(URL(fileURLWithPath: path) as CFURL, &soundId)
        self.chimeSoundIds[name] = soundId
      }
      AudioServicesPlaySystemSound(soundId)
      result(nil)
    }
  }
}
