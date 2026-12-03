package com.nova.nova_mobile

import android.content.Context
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

class NovaFirebaseMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) { NovaSpacePush.token(this, "fcm", token) }
    override fun onMessageReceived(message: RemoteMessage) {
        // A content-free "new data" wakeup (12-hub-spec §2.7): the running app syncs once. With no
        // Flutter listener it waits in the pending queue and the next open syncs anyway.
        if (message.data["type"] == "wake") NovaSpacePush.emit(mapOf("type" to "wake"))
    }
    override fun onDeletedMessages() {
        getSharedPreferences("nova_push", Context.MODE_PRIVATE).edit().putBoolean("sync_required", true).apply()
        NovaSpacePush.emit(mapOf("type" to "syncRequired"))
    }
}
