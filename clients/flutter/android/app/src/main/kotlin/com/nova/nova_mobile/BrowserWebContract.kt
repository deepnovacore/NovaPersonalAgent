// Derived from Mika (https://github.com/wangzan101/Mika, Apache-2.0, commit a40f6a98),
// Copyright 2026 wangzan101. Modified by NearSide: http/https-only top-level policy without app links,
// channel argument validation, bounded page-call decoding and a secret-keyed bridge wrapper.
package com.nova.nova_mobile

import java.net.URI
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener

/** Pure wire and policy rules of the agent browser (docs/browser-tools.md); no Android. */
internal object BrowserWebContract {
    const val CHANNEL = "nova/browser/v1"
    const val FRAMES = "nova/browser/frames"
    const val VIEW = "nova/browser/view"
    const val PROFILE = "nova-browser"

    const val NOT_OPEN = "not_open"
    const val INVALID_ARGUMENT = "invalid_argument"
    const val SCRIPT_UNAVAILABLE = "script_unavailable"
    const val SCRIPT_ERROR = "script_error"
    const val SCRIPT_TIMEOUT = "script_timeout"
    const val RESULT_TOO_LARGE = "result_too_large"
    const val RENDERER_GONE = "renderer_gone"
    const val BUSY = "busy"

    const val maxResultBytes = 256 * 1024
    const val maxScriptBytes = 2 * 1024 * 1024
    const val maxTextChars = 20000
    const val maxUrlChars = 8192
    const val navigationTimeoutMillis = 20000L
    const val committedWaitMillis = 6000L
    const val pageTimeoutMillis = 10000L
    const val frameIntervalMillis = 333L
    const val frameLongEdge = 720
    const val jpegQuality = 60
    val keys = setOf("enter", "backspace", "tab")
    private val functionName = Regex("^[A-Za-z][A-Za-z0-9_]{0,63}$")
    private val hostName = Regex("^[a-z0-9.-]{1,253}$")

    private fun scheme(url: String?): String? =
        url?.substringBefore(':', "")?.takeIf { it.isNotEmpty() && it.length < url.length }?.lowercase()

    /**
     * Top-level loads: http and https to a host that is not this device or the local network.
     * Everything else is cancelled, never handed to the OS.
     */
    fun topLevelAllowed(url: String?, loopback: Boolean = false): Boolean {
        if (url == null || url.length > maxUrlChars) return false
        val scheme = scheme(url)
        if (scheme != "http" && scheme != "https") return false
        return try { !localHost(URI(url).host, loopback) } catch (_: Exception) { false }
    }

    /** Embedded frames may also hold the browser's own local documents. */
    fun subframeAllowed(url: String?, loopback: Boolean = false): Boolean =
        topLevelAllowed(url, loopback) || scheme(url) in setOf("about", "data", "blob")

    fun url(value: Any?, loopback: Boolean = false): String? = (value as? String)?.takeIf { topLevelAllowed(it, loopback) }

    private val numericLabel = Regex("^(0x[0-9a-f]*|[0-9]+)$")

    /**
     * True for a host on this device or the local network, judged from its spelling alone (no
     * DNS, so a public name that resolves to a private address is not caught). IPv6 literals
     * and numeric spellings other than dotted decimal are refused whole. [loopback] lets
     * `localhost` and 127.0.0.0/8 through, for tests that serve a page on this device.
     */
    fun localHost(host: String?, loopback: Boolean = false): Boolean {
        val name = host?.lowercase()?.trimEnd('.') ?: return true
        if (name.isEmpty() || name.contains(':') || name.startsWith('[')) return true
        if (name == "localhost" || name.endsWith(".localhost")) return !loopback
        if (name.endsWith(".local")) return true
        val labels = name.split('.')
        if (!numericLabel.matches(labels.last())) return false
        val parts = labels.map { it.takeIf { p -> p.length <= 3 && p.all(Char::isDigit) }?.toIntOrNull() }
        if (parts.size != 4 || parts.any { it == null || it > 255 }) return true
        val a = parts[0]!!
        val b = parts[1]!!
        if (a == 127) return !loopback
        return a == 0 || a == 10 || a >= 224 || (a == 100 && b in 64..127) || (a == 169 && b == 254) ||
            (a == 172 && b in 16..31) || (a == 192 && (b == 168 || b == 0)) || (a == 198 && b in 18..19)
    }

    fun host(url: String?): String? = try {
        if (topLevelAllowed(url, loopback = true)) URI(url).host?.lowercase()?.trimEnd('.') else null
    } catch (_: Exception) { null }

    fun function(value: Any?): String? = (value as? String)?.takeIf(functionName::matches)

    /** A JSON array within the result budget. */
    fun argsJson(value: Any?): String? {
        val text = value as? String ?: return null
        if (text.length > maxResultBytes || text.toByteArray(Charsets.UTF_8).size > maxResultBytes) return null
        if (!boundedDepth(text, 32)) return null
        return try {
            val tokener = JSONTokener(text)
            if (tokener.nextValue() !is JSONArray || tokener.more()) null else text
        } catch (_: Exception) { null }
    }

    /** A finite CSS-pixel coordinate or delta. */
    fun number(value: Any?): Double? {
        val number = when (value) {
            is Int -> value.toDouble()
            is Long -> value.toDouble()
            is Double -> value
            is Float -> value.toDouble()
            else -> return null
        }
        return number.takeIf { it.isFinite() && kotlin.math.abs(it) <= 1_000_000 }
    }

    fun text(value: Any?): String? = (value as? String)?.takeIf { it.length <= maxTextChars }
    fun key(value: Any?): String? = (value as? String)?.takeIf { it in keys }
    fun script(value: Any?): String? =
        (value as? String)?.takeIf { it.isNotEmpty() && it.length <= maxScriptBytes && it.toByteArray(Charsets.UTF_8).size <= maxScriptBytes }

    /** Host for clear_site; absent or null means every site. Returns false when invalid. */
    fun clearHost(args: Map<*, *>?): Pair<Boolean, String?> {
        val value = args?.get("host") ?: return true to null
        val host = (value as? String)?.lowercase()?.trimEnd('.') ?: return false to null
        return if (hostName.matches(host) && !host.startsWith('.')) true to host else false to null
    }

    /** True when [candidate] (a cookie/storage host) is [host] or a subdomain of it. */
    fun hostMatches(candidate: String?, host: String): Boolean {
        val value = candidate?.lowercase()?.trimStart('.')?.trimEnd('.') ?: return false
        return value == host || value.endsWith(".$host")
    }

    /** [host] and its parent domain (one label up, never a bare TLD). */
    fun cookieDomains(host: String): List<String> {
        val labels = host.split('.')
        return if (labels.size >= 3) listOf(host, labels.drop(1).joinToString(".")) else listOf(host)
    }

    fun cookieNames(header: String?): List<String> =
        header.orEmpty().split(';').map { it.substringBefore('=').trim() }.filter { it.isNotEmpty() && it.length <= 256 }.distinct()

    /** Cookie strings that expire [name] whether it was set host-only or for one of [domains]. */
    fun expiredCookies(name: String, domains: List<String>, secure: Boolean): List<String> {
        val suffix = "; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Path=/" + if (secure) "; Secure" else ""
        if (name.startsWith("__Host-")) return listOf("$name=$suffix")
        return listOf("$name=$suffix") + domains.map { "$name=$suffix; Domain=.$it" }
    }

    /** A JS string literal that is safe inside any script context. */
    fun js(value: String): String {
        val out = StringBuilder(value.length + 2).append('"')
        for (c in value) {
            when {
                c == '"' -> out.append("\\\"")
                c == '\\' -> out.append("\\\\")
                c.code in 0x20..0x7e && c != '<' && c != '>' -> out.append(c)
                else -> out.append("\\u").append(String.format("%04x", c.code))
            }
        }
        return out.append('"').toString()
    }

    fun newBridgeName(random: String): String = "_" + random.filter { it.isLetterOrDigit() }.take(16).lowercase()

    /**
     * Calls the page-script function expression with the per-open [name] and [secret].
     * Frames cross-origin with the top document, and documents that already hold the
     * bridge, return before running it.
     */
    fun bootstrap(script: String, name: String, secret: String): String =
        "(function(){try{if(window!==window.top&&window.top.location.origin!==location.origin)return;}catch(e){return;}" +
            "if(typeof window[${js(name)}]==='function')return;\n(" + script + "\n).call(null,${js(name)},${js(secret)});})();"

    /**
     * One page-script call. The bridge parses the arguments, calls the function and
     * serialises the result itself with entry points it captured at document start, so
     * nothing the page redefined takes part; the wrapper only reads one own property.
     */
    fun call(name: String, secret: String, function: String, argsJson: String): String =
        "(function(){try{var g=window[${js(name)}];if(typeof g!=='function')return {k:'missing'};" +
            "var r=g(${js(secret)},${js(function)},${js(argsJson)});" +
            "return r&&typeof r==='object'?r:{k:'missing'};}catch(e){return {k:'error'};}})()"

    /** Either an error code or the JSON text of the page-script result. */
    data class Outcome(val code: String?, val json: String?)

    /** Decodes evaluateJavascript's JSON encoding of the [call] wrapper's value, bounded before parsing. */
    fun decode(raw: String?): Outcome {
        if (raw == null || raw == "null" || raw.isEmpty()) return Outcome(SCRIPT_UNAVAILABLE, null)
        if (raw.length > maxResultBytes * 6 + 256 || !boundedDepth(raw, 4)) return Outcome(RESULT_TOO_LARGE, null)
        return try {
            val root = JSONTokener(raw).nextValue() as? JSONObject ?: return Outcome(SCRIPT_ERROR, null)
            when (root.optString("k")) {
                "missing" -> Outcome(SCRIPT_UNAVAILABLE, null)
                "unknown" -> Outcome(INVALID_ARGUMENT, null)
                "big" -> Outcome(RESULT_TOO_LARGE, null)
                "ok" -> {
                    val json = root.opt("j") as? String ?: return Outcome(SCRIPT_ERROR, null)
                    if (json.toByteArray(Charsets.UTF_8).size > maxResultBytes) Outcome(RESULT_TOO_LARGE, null)
                    else Outcome(null, json)
                }
                else -> Outcome(SCRIPT_ERROR, null)
            }
        } catch (_: Exception) { Outcome(SCRIPT_ERROR, null) }
    }

    /** Bounds container nesting before org.json recurses. */
    fun boundedDepth(text: String, limit: Int): Boolean {
        var depth = 0
        var quoted = false
        var escaped = false
        for (c in text) {
            if (quoted) {
                if (escaped) escaped = false
                else if (c == '\\') escaped = true
                else if (c == '"') quoted = false
            } else when (c) {
                '"' -> quoted = true
                '{', '[' -> { depth++; if (depth > limit) return false }
                '}', ']' -> { depth--; if (depth < 0) return false }
            }
        }
        return depth == 0 && !quoted
    }

    /** Stable `error` strings for WebViewClient error codes (WebViewClient.ERROR_*). */
    fun loadError(code: Int): String = when (code) {
        -2 -> "name_not_resolved"
        -6 -> "connect_failed"
        -8 -> "timed_out"
        -11 -> "tls_error"
        -16 -> "unsafe_resource"
        else -> "load_failed:$code"
    }

    /** Scale that keeps the long edge of a [width]×[height] frame within [frameLongEdge]. */
    fun frameScale(width: Int, height: Int): Float {
        val long = maxOf(width, height)
        return if (long <= frameLongEdge) 1f else frameLongEdge.toFloat() / long
    }

    /** Swipe end point for a scroll of ([dx],[dy]) view pixels, clamped inside the view. */
    fun swipeEnd(x: Float, y: Float, dx: Float, dy: Float, width: Int, height: Int): Pair<Float, Float> =
        (x - dx).coerceIn(1f, maxOf(1f, width - 2f)) to (y - dy).coerceIn(1f, maxOf(1f, height - 2f))
}
