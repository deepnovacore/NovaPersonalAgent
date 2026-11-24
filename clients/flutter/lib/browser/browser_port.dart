import 'dart:async';
import 'dart:typed_data';

/// One JPEG picture of the agent browser, for the floating preview.
class BrowserFrame {
  const BrowserFrame(this.jpeg, this.width, this.height);
  final Uint8List jpeg;
  final int width, height;
  double get aspect => height == 0 ? .5 : width / height;
}

/// A failure the native host reports by a stable code (see docs/browser-tools.md).
class BrowserPortException implements Exception {
  const BrowserPortException(this.code, [this.detail]);
  final String code;
  final String? detail;
  @override
  String toString() => 'BrowserPortException($code)';
}

/// The single WebView the agent drives. One implementation per surface: the
/// in-window host today, a virtual-display host later; nothing above this
/// interface knows which. Coordinates are CSS pixels of the top-level viewport.
///
/// Every method may throw [BrowserPortException]. No method returns the value
/// of a sensitive field or a cookie.
abstract class BrowserPort {
  /// Creates the WebView if needed and installs [pageScript] (the source of
  /// assets/browser/page.js) for every later document. Idempotent.
  Future<void> open({required String pageScript});

  /// Destroys the WebView. Cookies and site storage persist on the device.
  Future<void> close();

  /// Loads [url] in the top frame and waits for the load to finish or fail
  /// (20 s cap), or for 6 s after the page committed, whichever is first.
  /// Returns `{url, title, loaded: bool, http_status: int?, error: String?,
  /// loading: true?}`; a failed load is a result, not an exception, and
  /// `loading` marks a usable page whose late resources are still arriving.
  Future<Map<String, dynamic>> navigate(String url);

  /// History back. Returns the same map as [navigate]; `loaded` is false and
  /// `error` is `no_history` when there is nothing to go back to.
  Future<Map<String, dynamic>> back();

  /// `{url, title, loading: bool, can_go_back: bool}` of the top frame.
  Future<Map<String, dynamic>> state();

  /// Calls one function of the page-script API with JSON [args] and returns
  /// its JSON result (≤ 256 KiB, 10 s cap). The API is listed in
  /// docs/browser-tools.md. Throws `script_unavailable` when the document has
  /// no page script (for example an error page).
  Future<Object?> page(String function, [List<Object?> args = const []]);

  /// A real pointer tap at a viewport point. Android sends native touch
  /// events; iOS dispatches untrusted DOM events at that point.
  Future<void> tap(double x, double y);

  /// Inserts [text] into the focused editable element as typed input.
  Future<void> insertText(String text);

  /// Presses one key in the focused element: `enter`, `backspace` or `tab`.
  Future<void> key(String name);

  /// Scrolls the scrollable under the point by a CSS-pixel delta.
  Future<void> scroll(double x, double y, double dx, double dy);

  /// Abandons a tap, swipe or typing step still in flight without completing
  /// it; the call it belonged to fails with `cancelled`.
  Future<void> cancelInput();

  /// Frames while the page is shown small; 2–4 per second, only while
  /// listened to. Emits nothing during [setTakeover].
  Stream<BrowserFrame> get frames;

  /// Moves the same WebView between the hidden agent surface and the platform
  /// view `nova/browser/view` used by the takeover page. Page state is kept.
  Future<void> setTakeover(bool active);

  /// Hosts that hold cookies or site storage, sorted, without values.
  Future<List<String>> sites();

  /// Removes cookies and storage of [host], or of every site when null.
  Future<void> clearSite(String? host);
}
