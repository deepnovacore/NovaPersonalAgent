package com.nova.nova_mobile

import android.content.Context
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

class NovaFirebaseMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) { NovaSpacePush.token(this, "fcm", token) }
    override fun onMessageReceived(message: RemoteMessage) {
        // A content-free "new data" wakeup (12-hub-spec §2.7): the running app syncs once while this
        // worker thread holds FCM's wake lock. With no Flutter listener nothing syncs now; the next open does.
        if (message.data["type"] == "wake") NovaSpacePush.wake()
    }
    override fun onDeletedMessages() {
        getSharedPreferences("nova_push", Context.MODE_PRIVATE).edit().putBoolean("sync_required", true).apply()
        NovaSpacePush.emit(mapOf("type" to "syncRequired"))
    }
}
