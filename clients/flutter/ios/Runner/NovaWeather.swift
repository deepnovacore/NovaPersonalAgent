import CoreLocation
import Foundation
import WeatherKit

/// The Weather connector's native half: location while in use, asked for
/// only when the user taps Connect; one rough position fix and one WeatherKit
/// request, kept for an hour. Reading the weather never prompts.
@MainActor final class NovaWeather: NSObject, CLLocationManagerDelegate {
  static let shared = NovaWeather()
  private let manager = CLLocationManager()
  private var answered: [CheckedContinuation<Void, Never>] = []
  private var fixes: [CheckedContinuation<CLLocation, Error>] = []
  private var cached: (at: Date, value: [String: Any])?
  /// Bumped by every disconnect, so a lookup already under way neither sends
  /// its position nor keeps what it got.
  private var generation = 0
  private static let lifetime: TimeInterval = 60 * 60
  /// A forecast day as the phone's own calendar date, e.g. 2026-12-11.
  private static let day: DateFormatter = {
    let format = DateFormatter()
    format.calendar = Calendar(identifier: .gregorian)
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = .current
    format.dateFormat = "yyyy-MM-dd"
    return format
  }()

  override private init() {
    super.init()
    manager.delegate = self
    // A town is enough for the weather, and the fix comes faster.
    manager.desiredAccuracy = kCLLocationAccuracyKilometer
  }

  /// The permission row's status, in the shared vocabulary.
  var status: String {
    switch manager.authorizationStatus {
    case .notDetermined: return "not_determined"
    case .authorizedWhenInUse, .authorizedAlways: return "granted"
    case .restricted: return "restricted"
    default: return "denied"
    }
  }

  /// Connect: asks for location while in use, once, through the shared
  /// one-at-a-time prompts. Already answered, it asks nothing.
  func request() async {
    guard manager.authorizationStatus == .notDetermined else { return }
    _ = await NovaPermissionPrompts.shared.prompt("location") { [self] in
      // Answered while waiting behind another dialog: nothing to ask.
      guard manager.authorizationStatus == .notDetermined else { return status == "granted" }
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        answered.append(done)
        manager.requestWhenInUseAuthorization()
      }
      return status == "granted"
    }
    // The prompt gave up (timed out, or NearSide left the screen before iOS
    // showed it): nobody waits for an answer that may never come.
    if manager.authorizationStatus == .notDetermined {
      let waiting = answered
      answered = []
      for done in waiting { done.resume() }
    }
  }

  /// Disconnect: what was looked up is forgotten.
  func clear() {
    cached = nil
    generation += 1
  }

  /// Current weather and the forecast for today and tomorrow here. Throws
  /// when location is not allowed, no fix comes, or WeatherKit refuses.
  /// [lastKnown]: when no new fix comes (in the background, say, where a
  /// while-in-use permission gets none), the last one iOS has will do, at
  /// any age: the morning weather brief books tomorrow's forecast with it.
  func now(lastKnown: Bool = false) async throws -> [String: Any] {
    guard status == "granted" else { throw LocalAgentError("location_not_authorized") }
    if let cached, Date().timeIntervalSince(cached.at) < Self.lifetime { return cached.value }
    let started = generation
    let fix: CLLocation
    do { fix = try await position() } catch {
      guard lastKnown, let last = manager.location else { throw error }
      fix = last
    }
    guard generation == started else { throw LocalAgentError("weather_disconnected") }
    // Rounded to about a kilometre before it leaves the phone.
    let here = CLLocation(latitude: (fix.coordinate.latitude * 100).rounded() / 100,
                          longitude: (fix.coordinate.longitude * 100).rounded() / 100)
    let (current, daily) = try await WeatherService.shared.weather(for: here, including: .current, .daily)
    let attribution = try? await WeatherService.shared.attribution
    func celsius(_ value: Measurement<UnitTemperature>) -> Double {
      (value.converted(to: .celsius).value * 10).rounded() / 10
    }
    var value: [String: Any] = [
      "source": attribution?.serviceName ?? "Apple Weather",
      "legal_url": attribution?.legalPageURL.absoluteString ?? "https://weatherkit.apple.com/legal-attribution.html",
      "as_of": ISO8601DateFormatter().string(from: current.date),
      "now": [
        "condition": current.condition.description,
        "temperature_c": celsius(current.temperature),
        "feels_like_c": celsius(current.apparentTemperature),
        "humidity_percent": Int((current.humidity * 100).rounded()),
        "wind_kmh": Int(current.wind.speed.converted(to: .kilometersPerHour).value.rounded()),
        "uv_index": current.uvIndex.value,
        "daylight": current.isDaylight,
      ],
    ]
    if let attribution {
      // Apple's own artwork of the Weather mark, for the attribution line.
      value["mark_light_url"] = attribution.combinedMarkLightURL.absoluteString
      value["mark_dark_url"] = attribution.combinedMarkDarkURL.absoluteString
    }
    let calendar = Calendar.current
    func day(_ day: DayWeather) -> [String: Any] {
      [
        "date": Self.day.string(from: day.date),
        "condition": day.condition.description,
        "high_c": celsius(day.highTemperature),
        "low_c": celsius(day.lowTemperature),
        "precipitation_chance_percent": Int((day.precipitationChance * 100).rounded()),
        // none, rain, snow, sleet, hail or mixed: what the brief's rules read.
        "precipitation": day.precipitation.rawValue,
        "wind_max_kmh": Int(day.wind.speed.converted(to: .kilometersPerHour).value.rounded()),
        "uv_index_max": day.uvIndex.value,
      ]
    }
    if let today = daily.forecast.first(where: { calendar.isDateInToday($0.date) }) ?? daily.forecast.first {
      value["today"] = day(today)
    }
    if let tomorrow = daily.forecast.first(where: { calendar.isDateInTomorrow($0.date) }) {
      value["tomorrow"] = day(tomorrow)
    }
    guard generation == started else { throw LocalAgentError("weather_disconnected") }
    cached = (Date(), value)
    return value
  }

  /// The Location connector's location.now: where the phone is, to about a
  /// hundred metres, and the place iOS names for it. Throws when location is
  /// not allowed or no fix comes; the place is left out when it cannot be
  /// named (no network, say).
  func here() async throws -> [String: Any] {
    guard status == "granted" else { throw LocalAgentError("location_not_authorized") }
    let fix = try await position(within: 1_000, maxAge: 5 * 60)
    // Rounded to about a hundred metres.
    func round(_ value: CLLocationDegrees) -> Double { (value * 1_000).rounded() / 1_000 }
    var value: [String: Any] = [
      "latitude": round(fix.coordinate.latitude),
      "longitude": round(fix.coordinate.longitude),
      "datum": "WGS-84",
      "accuracy_m": Int(max(fix.horizontalAccuracy, 100).rounded()),
      "as_of": ISO8601DateFormatter().string(from: fix.timestamp),
    ]
    if let place = try? await CLGeocoder().reverseGeocodeLocation(fix).first {
      let named: [String: String?] = [
        "country": place.country,
        "province": place.administrativeArea,
        "city": place.locality ?? place.administrativeArea,
        "district": place.subLocality,
        "street": place.thoroughfare,
        "name": place.name,
      ]
      value["place"] = named.compactMapValues { $0 }
    }
    return value
  }

  /// A recent fix within [within] metres when there is one, else one new
  /// request. Weather wants a town; location.now wants a street.
  private func position(within: CLLocationAccuracy = 5_000, maxAge: TimeInterval = 30 * 60) async throws -> CLLocation {
    if let last = manager.location, -last.timestamp.timeIntervalSinceNow < maxAge,
       last.horizontalAccuracy >= 0, last.horizontalAccuracy <= within {
      return last
    }
    return try await withCheckedThrowingContinuation { (fix: CheckedContinuation<CLLocation, Error>) in
      fixes.append(fix)
      // One request answers every caller waiting for it.
      if fixes.count == 1 {
        manager.desiredAccuracy = within < 5_000 ? kCLLocationAccuracyHundredMeters : kCLLocationAccuracyKilometer
        manager.requestLocation()
      }
    }
  }

  private func deliver(_ result: Result<CLLocation, Error>) {
    let waiting = fixes
    fixes = []
    for fix in waiting { fix.resume(with: result) }
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    Task { @MainActor in
      // Called once with the current status when the delegate is set.
      guard self.manager.authorizationStatus != .notDetermined else { return }
      let waiting = self.answered
      self.answered = []
      for done in waiting { done.resume() }
      if self.status != "granted" { self.deliver(.failure(LocalAgentError("location_not_authorized"))) }
    }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let last = locations.last else { return }
    Task { @MainActor in self.deliver(.success(last)) }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    Task { @MainActor in self.deliver(.failure(error)) }
  }
}
