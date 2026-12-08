// Build-time configuration of the TRTC avatar call. Public source names no
// endpoint: release builds get NOVA_RTC_URL from tool/release_endpoints.sh.
/// The RTC service origin, or null when this build has none (it then offers
/// no avatar call; calls are plain voice).
Uri? rtcOriginFromEnvironment() {
  const raw = String.fromEnvironment('NOVA_RTC_URL');
  return parseRtcOrigin(raw);
}

/// Accepts an https address, optionally with a path prefix the service is
/// mounted under; no credentials, query or fragment.
Uri? parseRtcOrigin(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return null;
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  return uri.replace(
    pathSegments: uri.pathSegments.where((s) => s.isNotEmpty).toList(),
  );
}

/// Pilot builds only (--dart-define=RTC_PILOT_ECHO=true; release scripts never
/// pass it): route the call to the service's echo probe, which sends the
/// microphone back and shows a test picture. Device test builds are Release,
/// so this is not tied to kReleaseMode.
const rtcPilotEcho = bool.fromEnvironment('RTC_PILOT_ECHO');
