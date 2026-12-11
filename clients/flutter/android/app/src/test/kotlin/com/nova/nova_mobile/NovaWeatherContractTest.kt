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
          "utc_offset_seconds":28800,
          "daily":{"time":[1764259200,1764345600],"weather_code":[61,73],"temperature_2m_max":[11.2,2.0],"temperature_2m_min":[1.9,-3.4],"precipitation_probability_max":[35,80],"uv_index_max":[3.1,1.0],"wind_speed_10m_max":[18.4,41.6]}}""")
        val value = NovaWeatherContract.parse(body)
        assertEquals("Open-Meteo", value.getString("source"))
        assertEquals("https://open-meteo.com/", value.getString("legal_url"))
        assertEquals("2025-11-28T06:20:00Z", value.getString("as_of"))
        val now = value.getJSONObject("now")
        assertEquals(setOf("condition", "temperature_c", "feels_like_c", "humidity_percent", "wind_kmh", "uv_index", "daylight"), now.keys().asSequence().toSet())
        assertEquals("Partly Cloudy", now.getString("condition")); assertEquals(8.0, now.getDouble("temperature_c"), 0.0)
        assertEquals(13, now.getInt("wind_kmh")); assertTrue(now.getBoolean("daylight"))
        val today = value.getJSONObject("today")
        assertEquals(setOf("date", "condition", "high_c", "low_c", "precipitation_chance_percent", "precipitation", "wind_max_kmh", "uv_index_max"), today.keys().asSequence().toSet())
        assertEquals("Light Rain", today.getString("condition")); assertEquals(35, today.getInt("precipitation_chance_percent"))
        assertEquals("2025-11-28", today.getString("date")); assertEquals("rain", today.getString("precipitation")); assertEquals(18, today.getInt("wind_max_kmh"))
        // Tomorrow, for the morning brief booked the day before.
        val tomorrow = value.getJSONObject("tomorrow")
        assertEquals("2025-11-29", tomorrow.getString("date")); assertEquals("snow", tomorrow.getString("precipitation"))
        assertEquals(-3.4, tomorrow.getDouble("low_c"), 0.0); assertEquals(42, tomorrow.getInt("wind_max_kmh"))
    }
}
