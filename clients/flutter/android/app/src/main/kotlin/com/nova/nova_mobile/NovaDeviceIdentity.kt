package com.nova.nova_mobile

import android.content.Context
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** What this phone is called, for the Space's devices page; Dart picks the label. */
internal object NovaDeviceIdentity {
    fun install(messenger: BinaryMessenger, context: Context) {
        MethodChannel(messenger, "nova/device/v1").setMethodCallHandler { call, reply ->
            if (call.method != "identity") { reply.notImplemented(); return@setMethodCallHandler }
            reply.success(mapOf(
                "name" to (runCatching { Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME) }.getOrNull() ?: ""),
                "marketName" to marketName(),
                "manufacturer" to (Build.MANUFACTURER ?: ""),
                "model" to (Build.MODEL ?: ""),
            ))
        }
    }

    /** Vendors such as Xiaomi keep the retail name here; Build.MODEL is a code like 23127PN0CC. */
    private fun marketName(): String = runCatching {
        val get = Class.forName("android.os.SystemProperties").getMethod("get", String::class.java)
        listOf("ro.product.marketname", "ro.product.vendor.marketname", "ro.config.marketing_name")
            .map { get.invoke(null, it) as? String ?: "" }.firstOrNull { it.isNotBlank() } ?: ""
    }.getOrDefault("")
}
