import CoreLocation
import Foundation
import MapKit
import UIKit

/// The Apple Maps connector's native half. Search, geocoding and routes
/// are plain MapKit requests that need no permission: the model passes
/// coordinates itself, and NearSide never reads the phone's position for them.
/// `open` hands one place or route to the Maps app.
@MainActor enum NovaMaps {
  static func run(_ tool: String, _ input: [String: Any]) async throws -> [String: Any] {
    switch tool {
    case "search": return try await search(input)
    case "geocode": return try await geocode(input)
    case "directions": return try await directions(input)
    case "open": return try await open(input)
    default: throw LocalAgentError("unsupported_command")
    }
  }

  private static func text(_ input: [String: Any], _ key: String, max: Int = 200) throws -> String {
    guard let value = (input[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.isEmpty, value.count <= max else { throw LocalAgentError("invalid_\(key)") }
    return value
  }

  private static func number(_ input: [String: Any], _ key: String, _ range: ClosedRange<Double>) throws -> Double {
    guard let value = (input[key] as? NSNumber)?.doubleValue, value.isFinite, range.contains(value) else {
      throw LocalAgentError("invalid_\(key)")
    }
    return value
  }

  private static func point(_ input: [String: Any], _ latKey: String, _ lonKey: String) throws -> CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: try number(input, latKey, -90...90), longitude: try number(input, lonKey, -180...180))
  }

  private static func limit(_ input: [String: Any], default fallback: Int, max: Int) -> Int {
    min(max, Swift.max(1, (input["limit"] as? NSNumber)?.intValue ?? fallback))
  }

  /// "Nothing matched" is an answer (an empty list), not a failure.
  private static func nothingFound(_ error: Error) -> Bool {
    let ns = error as NSError
    switch (ns.domain, ns.code) {
    case (MKErrorDomain, Int(MKError.Code.placemarkNotFound.rawValue)),
         (MKErrorDomain, Int(MKError.Code.directionsNotFound.rawValue)),
         (kCLErrorDomain, CLError.Code.geocodeFoundNoResult.rawValue),
         (kCLErrorDomain, CLError.Code.geocodeFoundPartialResult.rawValue):
      return true
    default: return false
    }
  }

  private static func round(_ value: Double) -> Double { (value * 1_000_000).rounded() / 1_000_000 }

  private static func describe(_ item: MKMapItem) -> [String: Any] {
    let place = item.placemark
    var row: [String: Any] = [
      "latitude": round(place.coordinate.latitude),
      "longitude": round(place.coordinate.longitude),
    ]
    if let name = item.name { row["name"] = name }
    let address = [place.subThoroughfare, place.thoroughfare, place.subLocality, place.locality, place.administrativeArea]
      .compactMap { $0 }.joined(separator: " ")
    if !address.isEmpty { row["address"] = address }
    if let phone = item.phoneNumber { row["phone"] = phone }
    if let category = item.pointOfInterestCategory?.rawValue { row["category"] = category }
    return row
  }

  private static func search(_ input: [String: Any]) async throws -> [String: Any] {
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = try text(input, "query")
    request.resultTypes = [.address, .pointOfInterest]
    if input["latitude"] != nil || input["longitude"] != nil {
      let center = try point(input, "latitude", "longitude")
      let radius = input["radius_m"] == nil ? 5_000 : try number(input, "radius_m", 100...100_000)
      request.region = MKCoordinateRegion(center: center, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
    }
    let found: [MKMapItem]
    do { found = try await MKLocalSearch(request: request).start().mapItems } catch where nothingFound(error) { found = [] }
    return ["items": found.prefix(limit(input, default: 8, max: 20)).map(describe)]
  }

  private static func geocode(_ input: [String: Any]) async throws -> [String: Any] {
    let address = try text(input, "address")
    let marks: [CLPlacemark]
    do { marks = try await CLGeocoder().geocodeAddressString(address) } catch where nothingFound(error) { marks = [] }
    return ["items": marks.prefix(limit(input, default: 3, max: 5)).map { describe(MKMapItem(placemark: MKPlacemark(placemark: $0))) }]
  }

  private static func transport(_ input: [String: Any]) throws -> MKDirectionsTransportType {
    switch input["transport"] as? String ?? "driving" {
    case "driving": return .automobile
    case "walking": return .walking
    default: throw LocalAgentError("invalid_transport")
    }
  }

  private static func directions(_ input: [String: Any]) async throws -> [String: Any] {
    let request = MKDirections.Request()
    request.source = MKMapItem(placemark: MKPlacemark(coordinate: try point(input, "start_latitude", "start_longitude")))
    request.destination = MKMapItem(placemark: MKPlacemark(coordinate: try point(input, "end_latitude", "end_longitude")))
    request.transportType = try transport(input)
    request.requestsAlternateRoutes = true
    let routes: [MKRoute]
    do { routes = try await MKDirections(request: request).calculate().routes } catch where nothingFound(error) { routes = [] }
    return ["routes": routes.prefix(3).map { route -> [String: Any] in
      [
        "distance_m": Int(route.distance.rounded()),
        "duration_s": Int(route.expectedTravelTime.rounded()),
        "name": route.name,
        "steps": route.steps.map(\.instructions).filter { !$0.isEmpty }.prefix(40).map { $0 },
      ]
    }]
  }

  /// Hands the place or route to the Maps app; NearSide goes to the background.
  /// The reply says the hand-off was requested, not that anything is showing.
  private static func open(_ input: [String: Any]) async throws -> [String: Any] {
    guard UIApplication.shared.applicationState == .active else { throw LocalAgentError("foreground_required") }
    let item = MKMapItem(placemark: MKPlacemark(coordinate: try point(input, "latitude", "longitude")))
    item.name = try text(input, "name")
    var options: [String: Any] = [:]
    switch input["mode"] as? String ?? "show" {
    case "show": break
    case "directions":
      switch input["transport"] as? String ?? "driving" {
      case "driving": options[MKLaunchOptionsDirectionsModeKey] = MKLaunchOptionsDirectionsModeDriving
      case "walking": options[MKLaunchOptionsDirectionsModeKey] = MKLaunchOptionsDirectionsModeWalking
      case "transit": options[MKLaunchOptionsDirectionsModeKey] = MKLaunchOptionsDirectionsModeTransit
      default: throw LocalAgentError("invalid_transport")
      }
    default: throw LocalAgentError("invalid_mode")
    }
    // A moment later, so the reply reaches the chat before NearSide leaves.
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 200_000_000)
      item.openInMaps(launchOptions: options)
    }
    return ["status": "handoff_requested"]
  }
}
