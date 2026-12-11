package com.nova.nova_mobile

import android.annotation.SuppressLint
import android.content.Context
import android.location.Geocoder
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Looper
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.time.Instant
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** The platform-free half of [NovaWeather]: the request and the iOS-shaped answer. */
object NovaWeatherContract {
    const val SOURCE = "Open-Meteo"
    const val LEGAL_URL = "https://open-meteo.com/"

    /** Rounded to about a kilometre before it leaves the phone. */
    fun round(value: Double): String = String.format(Locale.US, "%.2f", Math.round(value * 100) / 100.0)

    fun url(latitude: Double, longitude: Double): String =
        "https://api.open-meteo.com/v1/forecast?latitude=${round(latitude)}&longitude=${round(longitude)}" +
            "&current=temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code,is_day,uv_index" +
            "&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,uv_index_max,wind_speed_10m_max" +
            "&timezone=auto&forecast_days=2&timeformat=unixtime"

    /** WMO weather codes in the words Apple Weather's descriptions use. */
    fun condition(code: Int): String = when (code) {
        0 -> "Clear"
        1 -> "Mostly Clear"
        2 -> "Partly Cloudy"
        3 -> "Cloudy"
        45, 48 -> "Foggy"
        51, 53, 55 -> "Drizzle"
        56, 57, 66, 67 -> "Freezing Rain"
        61, 80 -> "Light Rain"
        63, 81 -> "Rain"
        65, 82 -> "Heavy Rain"
        71, 85 -> "Light Snow"
        73 -> "Snow"
        75, 86 -> "Heavy Snow"
        77 -> "Snow Grains"
        95 -> "Thunderstorms"
        96, 99 -> "Thunderstorms with Hail"
        else -> "Unknown"
    }

    /** What falls, in WeatherKit's words (`Precipitation.rawValue`). */
    fun precipitation(code: Int): String = when (code) {
        51, 53, 55, 61, 63, 65, 80, 81, 82, 95 -> "rain"
        56, 57, 66, 67 -> "sleet"
        71, 73, 75, 77, 85, 86 -> "snow"
        96, 99 -> "hail"
        else -> "none"
    }

    private fun tenth(value: Double) = Math.round(value * 10) / 10.0

    fun parse(body: JSONObject): JSONObject {
        val current = body.getJSONObject("current")
        val value = JSONObject().put("source", SOURCE).put("legal_url", LEGAL_URL)
            .put("as_of", Instant.ofEpochSecond(current.getLong("time")).toString())
            .put("now", JSONObject()
                .put("condition", condition(current.optInt("weather_code", -1)))
                .put("temperature_c", tenth(current.getDouble("temperature_2m")))
                .put("feels_like_c", tenth(current.optDouble("apparent_temperature", current.getDouble("temperature_2m"))))
                .put("humidity_percent", current.optDouble("relative_humidity_2m", 0.0).let { Math.round(it).toInt() })
                .put("wind_kmh", current.optDouble("wind_speed_10m", 0.0).let { Math.round(it).toInt() })
                .put("uv_index", current.optDouble("uv_index", 0.0).let { Math.round(it).toInt() })
                .put("daylight", current.optInt("is_day", 1) == 1))
        val daily = body.optJSONObject("daily")
        val days = daily?.optJSONArray("time")?.length() ?: 0
        // Days start at the place's midnight; its offset gives the calendar date.
        val offset = body.optLong("utc_offset_seconds", 0)
        fun day(index: Int): JSONObject {
            fun at(key: String) = daily!!.optJSONArray(key)?.takeIf { it.length() > index && !it.isNull(index) }?.getDouble(index)
            val code = at("weather_code")?.toInt() ?: -1
            return JSONObject()
                .put("date", Instant.ofEpochSecond(daily!!.getJSONArray("time").getLong(index) + offset).toString().substring(0, 10))
                .put("condition", condition(code))
                .put("high_c", tenth(at("temperature_2m_max") ?: 0.0))
                .put("low_c", tenth(at("temperature_2m_min") ?: 0.0))
                .put("precipitation_chance_percent", Math.round(at("precipitation_probability_max") ?: 0.0).toInt())
                .put("precipitation", precipitation(code))
                .put("wind_max_kmh", Math.round(at("wind_speed_10m_max") ?: 0.0).toInt())
                .put("uv_index_max", Math.round(at("uv_index_max") ?: 0.0).toInt())
        }
        if (days > 0) value.put("today", day(0))
        if (days > 1) value.put("tomorrow", day(1))
        return value
    }
}

/**
 * The Weather connector's native half on Android: a rough position (asked
 * for only on Connect, see [NovaPermissions]) and one Open-Meteo request,
 * kept for an hour. Reading the weather never prompts.
 */
class NovaWeather(context: Context) {
    private val app = context.applicationContext
    private val manager = app.getSystemService(LocationManager::class.java)
    private val callbacks = Executors.newSingleThreadExecutor()
    @Volatile private var cached: Pair<Long, JSONObject>? = null
    /** Bumped by every disconnect: a lookup under way neither sends nor keeps. */
    @Volatile private var generation = 0

    private val lock = Any()
    fun clear() = synchronized(lock) { cached = null; generation++ }

    /**
     * Current weather and the forecast for today and tomorrow. [lastKnown]:
     * when no new fix comes (in the background, say), the last one the
     * system has will do, at any age; the morning brief books tomorrow's
     * forecast with it.
     */
    fun now(lastKnown: Boolean = false): JSONObject {
        if (NovaPermissions.status(app, "location") != "granted") throw LocalEventException("location_not_authorized")
        cached?.let { (at, value) -> if (System.currentTimeMillis() - at < 3600_000L) return value }
        val started = generation
        val fix = try { position() } catch (error: LocalEventException) {
            if (!lastKnown) throw error
            position(maxAgeMs = Long.MAX_VALUE, within = Float.MAX_VALUE, fresh = false)
        }
        val connection = URL(NovaWeatherContract.url(fix.latitude, fix.longitude)).openConnection() as HttpURLConnection
        val value = try {
            connection.connectTimeout = 10_000; connection.readTimeout = 10_000
            // The request goes out (and its status comes back) under the lock
            // clear() takes: once a disconnect returns, no position is sent.
            val status = synchronized(lock) {
                if (generation != started) throw LocalEventException("weather_disconnected")
                connection.responseCode
            }
            if (status != 200) throw LocalEventException("weather_unavailable")
            NovaWeatherContract.parse(JSONObject(connection.inputStream.bufferedReader().use { it.readText() }))
        } finally { connection.disconnect() }
        synchronized(lock) {
            if (generation != started) throw LocalEventException("weather_disconnected")
            cached = System.currentTimeMillis() to value
        }
        return value
    }

    /**
     * The Location connector's location.now: where the phone is, to about a
     * hundred metres, and the place the system geocoder names for it (left
     * out when it cannot). Never prompts.
     */
    fun here(): JSONObject {
        if (NovaPermissions.status(app, "location") != "granted") throw LocalEventException("location_not_authorized")
        val fix = position(within = 1_000f, maxAgeMs = 5 * 60_000L)
        fun round(value: Double) = Math.round(value * 1000) / 1000.0
        val value = JSONObject()
            .put("latitude", round(fix.latitude))
            .put("longitude", round(fix.longitude))
            .put("datum", "WGS-84")
            .put("accuracy_m", Math.round(maxOf(fix.accuracy, 100f)))
            .put("as_of", Instant.ofEpochMilli(fix.time).toString())
        val place = runCatching {
            @Suppress("DEPRECATION")
            Geocoder(app, Locale.getDefault()).getFromLocation(fix.latitude, fix.longitude, 1)?.firstOrNull()
        }.getOrNull()
        if (place != null) {
            val named = JSONObject()
            fun put(key: String, text: String?) { if (!text.isNullOrBlank()) named.put(key, text) }
            put("country", place.countryName)
            put("province", place.adminArea)
            put("city", place.locality ?: place.subAdminArea ?: place.adminArea)
            put("district", place.subLocality)
            put("street", place.thoroughfare)
            put("name", place.featureName)
            value.put("place", named)
        }
        return value
    }

    @SuppressLint("MissingPermission")
    private fun position(within: Float = 5_000f, maxAgeMs: Long = 30 * 60_000L, fresh: Boolean = true): Location {
        val providers = manager.getProviders(true)
        val recent = providers.mapNotNull { runCatching { manager.getLastKnownLocation(it) }.getOrNull() }
            .filter { System.currentTimeMillis() - it.time < maxAgeMs && it.accuracy <= within }
            .maxByOrNull { it.time }
        if (recent != null) return recent
        if (!fresh) throw LocalEventException("location_unavailable")
        val provider = when {
            Build.VERSION.SDK_INT >= 31 && LocationManager.FUSED_PROVIDER in providers -> LocationManager.FUSED_PROVIDER
            LocationManager.NETWORK_PROVIDER in providers -> LocationManager.NETWORK_PROVIDER
            else -> providers.firstOrNull { it != LocationManager.PASSIVE_PROVIDER } ?: throw LocalEventException("location_unavailable")
        }
        var found: Location? = null
        val done = CountDownLatch(1)
        if (Build.VERSION.SDK_INT >= 30) {
            val cancel = CancellationSignal()
            manager.getCurrentLocation(provider, cancel, callbacks) { found = it; done.countDown() }
            if (!done.await(20, TimeUnit.SECONDS)) cancel.cancel()
        } else {
            val listener = object : LocationListener {
                override fun onLocationChanged(location: Location) { found = location; done.countDown() }
                @Deprecated("Deprecated in Java") override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            @Suppress("DEPRECATION") manager.requestSingleUpdate(provider, listener, Looper.getMainLooper())
            if (!done.await(20, TimeUnit.SECONDS)) manager.removeUpdates(listener)
        }
        return found ?: throw LocalEventException("location_unavailable")
    }
}
