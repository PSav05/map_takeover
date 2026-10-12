import Flutter
import CoreLocation
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate,
  FlutterStreamHandler, CLLocationManagerDelegate
{
  private let locationManager = CLLocationManager()
  private var locationStatusSink: FlutterEventSink?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    FlutterEventChannel(
      name: "map_takeover/location_status_events",
      binaryMessenger: engineBridge.engine.binaryMessenger
    ).setStreamHandler(self)
    locationManager.delegate = self
    locationManager.headingFilter = 2
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    locationStatusSink = events
    if CLLocationManager.headingAvailable() {
      locationManager.startUpdatingHeading()
    } else {
      events([
        "headingDegrees": NSNull(),
        "satellitesAvailable": false,
        "satellitesUsed": NSNull(),
        "satellitesVisible": NSNull(),
        "averageCn0DbHz": NSNull()
      ])
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    locationManager.stopUpdatingHeading()
    locationStatusSink = nil
    return nil
  }

  func locationManager(
    _ manager: CLLocationManager,
    didUpdateHeading newHeading: CLHeading
  ) {
    let heading = newHeading.trueHeading >= 0
      ? newHeading.trueHeading
      : newHeading.magneticHeading
    locationStatusSink?([
      "headingDegrees": heading,
      "satellitesAvailable": false,
      "satellitesUsed": NSNull(),
      "satellitesVisible": NSNull(),
      "averageCn0DbHz": NSNull()
    ])
  }
}
