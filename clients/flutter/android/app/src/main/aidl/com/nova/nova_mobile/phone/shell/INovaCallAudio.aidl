package com.nova.nova_mobile.phone.shell;

import android.os.Bundle;
import android.os.IBinder;
import android.os.ParcelFileDescriptor;

/**
 * Audio of an ongoing cellular call, served by the shell-uid helper. Far-end speech is read as
 * 16 kHz mono PCM16 and the agent's speech is written as 24 kHz mono PCM16. Never dials, answers
 * or mutes: call control stays with the app's Telecom companion service.
 * Every call is rejected unless Binder.getCallingUid() is NearSide's app uid.
 * Transaction ids are explicit and must never be renumbered or reused.
 */
interface INovaCallAudio {
    const int BACKEND_AUTO = 0;
    /** Records the telephony downlink source and plays to the telephony output device. */
    const int BACKEND_DIRECT = 1;
    /** Android 13+ call redirection streams. */
    const int BACKEND_REDIRECT = 2;

    /** Capabilities without opening a stream: sdk, direct, redirect, reason. */
    Bundle probe() = 1;

    /**
     * Attaches to the active cellular call. Result: ok, backend, error, retryable (the call exists
     * but its audio is not up yet). The session ends when the call ends, owner dies, or close().
     */
    Bundle open(int backend, IBinder owner) = 2;

    /** Read end of far-end PCM; handed out once per session. Frames are dropped when not read. */
    ParcelFileDescriptor downlink() = 3;

    /** Write end of agent PCM; handed out once per session. Write at real-time pace. */
    ParcelFileDescriptor uplink() = 4;

    /** Discards agent audio already buffered for playback (barge-in). */
    void interrupt() = 5;

    /** Counters of the current or last session: active, backend, ended, down*, up*. */
    Bundle stats() = 6;

    void close() = 7;

    /**
     * Lets NearSide's own InCallService observe carrier calls beside the system dialer, or undoes it.
     * Android forgets the registration at reboot.
     */
    boolean setCallCompanion(boolean enabled) = 8;
}
