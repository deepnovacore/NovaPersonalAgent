package com.nova.nova_mobile

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NovaWeatherContractTest {
    @Test fun onlyTwoDecimalsLeaveThePhone() {
        val url = NovaWeatherContract.url(39.908823, 116.397470)
        assertTrue(url.contains("latitude=39.91&longitude=116.40&"))
        assertFalse(url.contains("39.9088"))
        assertTrue(url.startsWith("https://api.open-meteo.com/"))
    }

    @Test fun answerHasTheIosShape() {
        val body = JSONObject("""{"current":{"time":1764310800,"temperature_2m":8.04,"apparent_temperature":5.66,"relative_humidity_2m":41,"wind_speed_10m":12.6,"weather_code":2,"is_day":1,"uv_index":2.4},
          "daily":{"time":[1764259200],"weather_code":[61],"temperature_2m_max":[11.2],"temperature_2m_min":[1.9],"precipitation_probability_max":[35],"uv_index_max":[3.1]}}""")
        val value = NovaWeatherContract.parse(body)
        assertEquals("Open-Meteo", value.getString("source"))
        assertEquals("https://open-meteo.com/", value.getString("legal_url"))
        assertEquals("2025-11-28T06:20:00Z", value.getString("as_of"))
        val now = value.getJSONObject("now")
        assertEquals(setOf("condition", "temperature_c", "feels_like_c", "humidity_percent", "wind_kmh", "uv_index", "daylight"), now.keys().asSequence().toSet())
        assertEquals("Partly Cloudy", now.getString("condition")); assertEquals(8.0, now.getDouble("temperature_c"), 0.0)
        assertEquals(13, now.getInt("wind_kmh")); assertTrue(now.getBoolean("daylight"))
        val today = value.getJSONObject("today")
        assertEquals(setOf("condition", "high_c", "low_c", "precipitation_chance_percent", "uv_index_max"), today.keys().asSequence().toSet())
        assertEquals("Light Rain", today.getString("condition")); assertEquals(35, today.getInt("precipitation_chance_percent"))
    }
}
