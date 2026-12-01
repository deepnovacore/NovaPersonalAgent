// Stage 0 probe: can a shell-uid process hear and speak into an ongoing cellular call?
// Never dials. Every call command requires a call the user already placed by hand.
import android.app.Application;
import android.app.Instrumentation;
import android.content.AttributionSource;
import android.content.Context;
import android.content.ContextWrapper;
import android.media.AudioAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.os.Build;
import android.os.Looper;
import android.os.Process;
import android.os.SystemClock;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.file.Files;
import java.util.HashMap;
import java.util.Map;

public final class CallAudioProbe {
    static final int SHELL_UID = 2000;
    static final String SHELL = "com.android.shell";
    // Hidden or API-gated constants.
    static final int CALL_REDIRECT_PSTN = 1;
    static final int USAGE_CALL_ASSISTANT = 17;
    static final int MODE_CALL_REDIRECT = 5;
    static final int SRC_MIC = 1, SRC_DOWNLINK = 3, SRC_CALL = 4;
    static final File OUT = new File("/data/local/tmp/nova-call-poc/out");

    static Context context;
    static AudioManager audio;
    static Map<String, String> opts = new HashMap<>();
    static int rate = 16000;
    static volatile boolean running = true;
    static boolean restoreMic, restoreMode;

    static final class ShellContext extends ContextWrapper {
        ShellContext(Context base) { super(base); }
        @Override public String getPackageName() { return SHELL; }
        @Override public String getOpPackageName() { return SHELL; }
        @Override public AttributionSource getAttributionSource() {
            return new AttributionSource.Builder(SHELL_UID).setPackageName(SHELL).build();
        }
        @Override public Context getApplicationContext() { return this; }
    }

    public static void main(String[] args) {
        int code = 1;
        try {
            if (Process.myUid() != SHELL_UID) throw new IllegalStateException("run as shell uid");
            if (Build.VERSION.SDK_INT < 33) throw new IllegalStateException("Android 13+ required");
            String command = args.length == 0 ? "probe" : args[0];
            for (int i = 1; i < args.length; i++) {
                String[] pair = args[i].replaceFirst("^--", "").split("=", 2);
                opts.put(pair[0], pair.length == 2 ? pair[1] : "true");
            }
            rate = Integer.parseInt(opt("rate", "16000"));
            Looper.prepareMainLooper();
            context = shellContext();
            Constructor<AudioManager> ctor = AudioManager.class.getDeclaredConstructor(Context.class);
            ctor.setAccessible(true);
            audio = ctor.newInstance(context);
            Runtime.getRuntime().addShutdownHook(new Thread(CallAudioProbe::restore));
            run(command);
            code = 0;
        } catch (Throwable t) {
            Throwable cause = root(t);
            log("FAILED " + cause.getClass().getName() + ": " + cause.getMessage());
            if (opts.containsKey("trace")) cause.printStackTrace(System.out);
        } finally {
            running = false;
            restore();
            System.out.flush();
            System.exit(code);
        }
    }

    static void run(String command) throws Exception {
        switch (command) {
            case "probe": probe(); return;
            case "recover": recover(); return;
            case "capture": requireCall(); capture(opt("source", "downlink")); return;
            case "mic": requireCall(); if (flag("mute")) muteCallMic(true); capture("mic"); return;
            case "inject": requireCall(); if (flag("mute")) muteCallMic(true); inject(); return;
            case "duplex": requireCall(); muteCallMic(!flag("keep-mic")); duplex(); return;
            case "listen": requireCall(); muteCallMic(!flag("keep-mic")); listen(); return;
            case "takeover": requireCall(); takeover(); return;
            default: throw new IllegalArgumentException("unknown command " + command);
        }
    }

    // --- commands ---

    static void probe() {
        log("device " + Build.MODEL + " sdk=" + Build.VERSION.SDK_INT + " soc=" + Build.SOC_MODEL);
        log("mode=" + audio.getMode() + " micMute=" + audio.isMicrophoneMute());
        for (String p : new String[] {"CALL_AUDIO_INTERCEPTION", "CAPTURE_AUDIO_OUTPUT", "MODIFY_AUDIO_ROUTING",
                "MODIFY_PHONE_STATE", "RECORD_AUDIO", "MODIFY_AUDIO_SETTINGS", "READ_PRIVILEGED_PHONE_STATE"}) {
            attempt("permission " + p, () -> context.checkPermission("android.permission." + p, Process.myPid(), Process.myUid()) == 0);
        }
        attempt("isPstnCallAudioInterceptable", () -> hidden(audio, "isPstnCallAudioInterceptable"));
        attempt("isInEmergencyCall", CallAudioProbe::inEmergencyCall);
        attempt("isInCall", () -> hidden(telecom(), "isInCall"));
        attempt("method getCallDownlinkExtractionAudioRecord",
                () -> AudioManager.class.getDeclaredMethod("getCallDownlinkExtractionAudioRecord", AudioFormat.class) != null);
        attempt("method getCallUplinkInjectionAudioTrack",
                () -> AudioManager.class.getDeclaredMethod("getCallUplinkInjectionAudioTrack", AudioFormat.class) != null);
        for (AudioDeviceInfo d : audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) log("output type=" + d.getType());
        for (AudioDeviceInfo d : audio.getDevices(AudioManager.GET_DEVICES_INPUTS)) log("input type=" + d.getType());
        // Construction only: proves the attribution and attributes are accepted. Nothing is started.
        attempt("construct record downlink", () -> { AudioRecord r = record("downlink"); int s = r.getState(); r.release(); return s == 1; });
        attempt("construct record mic", () -> { AudioRecord r = record("mic"); int s = r.getState(); r.release(); return s == 1; });
        attempt("construct track assistant", () -> { AudioTrack t = track("assistant"); int s = t.getState(); t.release(); return s == 1; });
        attempt("construct track direct", () -> { AudioTrack t = track("direct"); int s = t.getState(); t.release(); return s == 1; });
    }

    /** Clears only state this probe can leave behind after SIGKILL. */
    static void recover() {
        audio.setMicrophoneMute(false);
        // MODE_CALL_REDIRECT belongs to the dead process's binder and is dropped by AudioService.
        log("recovered mode=" + audio.getMode() + " micMute=" + audio.isMicrophoneMute());
    }

    static void capture(String source) throws Exception {
        AudioRecord in = record(source);
        Recording wav = new Recording(source);
        try {
            in.startRecording();
            check(in.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING, "capture did not start");
            byte[] frame = new byte[frameBytes()];
            long end = deadline();
            while (inCall(end)) { int n = readFully(in, frame); if (n > 0) wav.add(frame, n); }
            log("routed input type=" + type(in.getRoutedDevice()));
        } finally { in.release(); wav.close(); }
    }

    static void inject() throws Exception {
        AudioTrack out = track(opt("path", "api"));
        Source voice = new Source();
        try {
            out.play();
            byte[] frame = new byte[frameBytes()];
            long end = deadline();
            while (inCall(end)) { voice.next(frame); write(out, frame); }
            report(out);
        } finally { out.release(); }
    }

    /** Sends the far end's own voice back after a delay: proves both directions with real content. */
    static void duplex() throws Exception {
        AudioRecord in = record(opt("source", "api"));
        AudioTrack out = null;
        Recording wav = new Recording("duplex");
        try {
            out = track(opt("path", "api"));
            byte[][] delay = new byte[Math.max(1, Integer.parseInt(opt("delay-ms", "1000")) / 20)][frameBytes()];
            in.startRecording(); out.play();
            long end = deadline(); int at = 0;
            byte[] frame = new byte[frameBytes()];
            while (inCall(end)) {
                int n = readFully(in, frame); if (n <= 0) continue;
                wav.add(frame, n);
                byte[] old = delay[at].clone();
                System.arraycopy(frame, 0, delay[at], 0, frame.length);
                at = (at + 1) % delay.length;
                write(out, old);
            }
            report(out);
        } finally { in.release(); if (out != null) out.release(); wav.close(); }
    }

    /** Route a: system keeps playing the far end, add agent voice. Route b: redirect and mix both ourselves. */
    static void listen() throws Exception {
        boolean redirect = opt("route", "a").equals("b");
        if (redirect) { restoreMode = true; audio.setMode(MODE_CALL_REDIRECT); SystemClock.sleep(300); log("mode=" + audio.getMode()); }
        AudioTrack uplink = track(opt("path", "api"));
        AudioTrack local = null; AudioRecord in = null;
        try {
            local = local();
            if (redirect) { in = record(opt("source", "api")); in.startRecording(); }
            uplink.play(); local.play();
            Source voice = new Source();
            byte[] agent = new byte[frameBytes()], far = new byte[frameBytes()];
            long end = deadline();
            while (inCall(end)) {
                voice.next(agent);
                byte[] heard = agent.clone();
                if (in != null && readFully(in, far) > 0) mix(heard, far);
                write(uplink, agent); write(local, heard);
            }
            log("local routed type=" + type(local.getRoutedDevice())); report(uplink);
        } finally { uplink.release(); if (local != null) local.release(); if (in != null) in.release(); }
    }

    static void takeover() throws Exception {
        for (int i = 0; i < 2; i++) {
            muteCallMic(true);
            AudioTrack out = track(opt("path", "api"));
            try {
                out.play();
                Source voice = new Source(); byte[] frame = new byte[frameBytes()];
                long end = SystemClock.elapsedRealtime() + 6000;
                log("AGENT speaking");
                while (inCall(end)) { voice.next(frame); write(out, frame); }
                long t = SystemClock.elapsedRealtime();
                out.pause(); out.flush(); out.release(); out = null; muteCallMic(false);
                log("YOU speaking; handover API time ms=" + (SystemClock.elapsedRealtime() - t));
            } finally { if (out != null) out.release(); }
            long end = SystemClock.elapsedRealtime() + 6000;
            while (inCall(end)) SystemClock.sleep(50);
        }
    }

    // --- audio endpoints ---

    static AudioFormat format(int mask) {
        return new AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(mask).build();
    }

    static AudioRecord record(String source) throws Exception {
        if (source.equals("api")) {
            Method m = AudioManager.class.getDeclaredMethod("getCallDownlinkExtractionAudioRecord", AudioFormat.class);
            m.setAccessible(true);
            return (AudioRecord) m.invoke(audio, format(AudioFormat.CHANNEL_IN_MONO));
        }
        int preset = source.equals("mic") ? SRC_MIC : source.equals("call") ? SRC_CALL : SRC_DOWNLINK;
        int min = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
        AudioRecord r = new AudioRecord.Builder().setContext(context).setAudioSource(preset)
                .setAudioFormat(format(AudioFormat.CHANNEL_IN_MONO)).setBufferSizeInBytes(Math.max(min, frameBytes() * 8)).build();
        check(r.getState() == AudioRecord.STATE_INITIALIZED, "record not initialized: " + source);
        return r;
    }

    static AudioTrack track(String path) throws Exception {
        if (path.equals("api")) {
            Method m = AudioManager.class.getDeclaredMethod("getCallUplinkInjectionAudioTrack", AudioFormat.class);
            m.setAccessible(true);
            return (AudioTrack) m.invoke(audio, format(AudioFormat.CHANNEL_OUT_MONO));
        }
        AudioAttributes.Builder attrs = new AudioAttributes.Builder().setContentType(AudioAttributes.CONTENT_TYPE_SPEECH);
        if (path.equals("assistant")) {
            Method usage = AudioAttributes.Builder.class.getDeclaredMethod("setSystemUsage", int.class);
            usage.setAccessible(true); usage.invoke(attrs, USAGE_CALL_ASSISTANT);
        } else check(path.equals("direct"), "unknown path " + path);
        if (path.equals("direct")) attrs.setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION);
        AudioTrack.Builder b = builder(attrs.build());
        if (path.equals("assistant")) {
            Method redirect = AudioTrack.Builder.class.getDeclaredMethod("setCallRedirectionMode", int.class);
            redirect.setAccessible(true); redirect.invoke(b, CALL_REDIRECT_PSTN);
        }
        AudioTrack t = b.build();
        check(t.getState() == AudioTrack.STATE_INITIALIZED, "track not initialized: " + path);
        if (path.equals("direct")) {
            AudioDeviceInfo tx = null;
            for (AudioDeviceInfo d : audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) if (d.getType() == AudioDeviceInfo.TYPE_TELEPHONY) tx = d;
            check(tx != null && t.setPreferredDevice(tx), "no telephony output device");
        }
        return t;
    }

    static AudioTrack local() {
        int usage = opt("local-usage", "media").equals("voice") ? AudioAttributes.USAGE_VOICE_COMMUNICATION : AudioAttributes.USAGE_MEDIA;
        return builder(new AudioAttributes.Builder().setUsage(usage).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()).build();
    }

    static AudioTrack.Builder builder(AudioAttributes attrs) {
        int min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT);
        AudioTrack.Builder b = new AudioTrack.Builder().setAudioAttributes(attrs).setAudioFormat(format(AudioFormat.CHANNEL_OUT_MONO))
                .setTransferMode(AudioTrack.MODE_STREAM).setBufferSizeInBytes(Math.max(min, frameBytes() * 4));
        return Build.VERSION.SDK_INT >= 34 ? b.setContext(context) : b;
    }

    // --- call state, all fail closed ---

    static void requireCall() throws Exception {
        check(audio.getMode() == AudioManager.MODE_IN_CALL, "no active cellular call (mode=" + audio.getMode() + ")");
        check(!inEmergencyCall(), "emergency call");
    }

    static boolean inCall(long end) {
        int mode = audio.getMode();
        boolean live = mode == AudioManager.MODE_IN_CALL || (restoreMode && mode == MODE_CALL_REDIRECT && telecomInCall());
        return running && live && SystemClock.elapsedRealtime() < end;
    }

    static boolean telecomInCall() {
        try { return (Boolean) hidden(telecom(), "isInCall"); } catch (Exception e) { return false; }
    }

    static boolean inEmergencyCall() throws Exception { return (Boolean) hidden(telecom(), "isInEmergencyCall"); }

    static Object telecom() throws Exception {
        Constructor<?> c = Class.forName("android.telecom.TelecomManager").getDeclaredConstructor(Context.class);
        c.setAccessible(true);
        return c.newInstance(context);
    }

    static void muteCallMic(boolean mute) {
        if (mute) restoreMic = true;
        audio.setMicrophoneMute(mute);
        log("callMicMute=" + audio.isMicrophoneMute());
    }

    static synchronized void restore() {
        if (restoreMode) { restoreMode = false; try { audio.setMode(AudioManager.MODE_NORMAL); } catch (Throwable t) { log("mode restore failed " + t); } }
        if (restoreMic) { restoreMic = false; try { audio.setMicrophoneMute(false); } catch (Throwable t) { log("mic restore failed " + t); } }
    }

    // --- pcm ---

    /** Speech from --wav (mono PCM16 at --rate), looped; otherwise a gated 440 Hz tone. */
    static final class Source {
        final byte[] pcm; int at; long n;
        Source() throws Exception {
            String path = opts.get("wav");
            if (path == null) { pcm = null; return; }
            byte[] file = Files.readAllBytes(new File(path).toPath());
            ByteBuffer b = ByteBuffer.wrap(file).order(ByteOrder.LITTLE_ENDIAN);
            byte[] data = null; int p = 12;
            while (p + 8 <= file.length) {
                int id = b.getInt(p), size = b.getInt(p + 4);
                if (id == 0x20746d66) check(b.getShort(p + 8) == 1 && b.getShort(p + 10) == 1 && b.getInt(p + 12) == rate && b.getShort(p + 22) == 16,
                        "wav must be mono PCM16 at --rate");
                if (id == 0x61746164) { data = java.util.Arrays.copyOfRange(file, p + 8, Math.min(file.length, p + 8 + size)); break; }
                p += 8 + size + (size & 1);
            }
            check(data != null && data.length > 0, "wav has no data");
            pcm = data;
        }
        void next(byte[] frame) {
            if (pcm != null) { for (int i = 0; i < frame.length; i++) { frame[i] = pcm[at]; at = (at + 1) % pcm.length; } return; }
            ByteBuffer b = ByteBuffer.wrap(frame).order(ByteOrder.LITTLE_ENDIAN);
            while (b.hasRemaining()) {
                boolean on = (n / (rate / 2)) % 2 == 0;
                b.putShort((short) (on ? 8000 * Math.sin(2 * Math.PI * 440 * n / rate) : 0)); n++;
            }
        }
    }

    static final class Recording {
        final String name; final ByteArrayOutputStream data = new ByteArrayOutputStream();
        double sum; long samples, loud; int peak; long first = -1; final long start = SystemClock.elapsedRealtime();
        Recording(String name) { this.name = name; }
        void add(byte[] pcm, int n) {
            if (first < 0) first = SystemClock.elapsedRealtime() - start;
            data.write(pcm, 0, n);
            ByteBuffer b = ByteBuffer.wrap(pcm, 0, n).order(ByteOrder.LITTLE_ENDIAN); double s = 0; int c = 0;
            while (b.remaining() > 1) { int v = b.getShort(); peak = Math.max(peak, Math.abs(v)); s += (double) v * v; c++; }
            sum += s; samples += c; if (Math.sqrt(s / Math.max(1, c)) > 300) loud++;
        }
        void close() throws Exception {
            log(name + " samples=" + samples + " rms=" + Math.round(Math.sqrt(sum / Math.max(1, samples))) + " peak=" + peak
                    + " loudFrames=" + loud + " firstFrameMs=" + first);
            if (!flag("save") || data.size() == 0) return;
            OUT.mkdirs();
            File f = new File(OUT, name + ".wav");
            ByteBuffer h = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN);
            h.putInt(0x46464952).putInt(36 + data.size()).putInt(0x45564157).putInt(0x20746d66).putInt(16).putShort((short) 1).putShort((short) 1)
                    .putInt(rate).putInt(rate * 2).putShort((short) 2).putShort((short) 16).putInt(0x61746164).putInt(data.size());
            try (FileOutputStream o = new FileOutputStream(f)) { o.write(h.array()); data.writeTo(o); }
            log("saved " + f);
        }
    }

    static int frameBytes() { return rate / 50 * 2; }

    static int readFully(AudioRecord in, byte[] frame) {
        int n = in.read(frame, 0, frame.length, AudioRecord.READ_BLOCKING);
        check(n >= 0, "read error " + n);
        return n;
    }

    static void write(AudioTrack out, byte[] frame) {
        int n = out.write(frame, 0, frame.length, AudioTrack.WRITE_BLOCKING);
        check(n == frame.length, "write error " + n);
    }

    static void mix(byte[] into, byte[] other) {
        ByteBuffer a = ByteBuffer.wrap(into).order(ByteOrder.LITTLE_ENDIAN), b = ByteBuffer.wrap(other).order(ByteOrder.LITTLE_ENDIAN);
        for (int i = 0; i + 1 < into.length; i += 2)
            a.putShort(i, (short) Math.max(-32768, Math.min(32767, a.getShort(i) + b.getShort(i))));
    }

    static void report(AudioTrack t) { log("uplink routed type=" + type(t.getRoutedDevice()) + " underruns=" + t.getUnderrunCount()); }

    // --- plumbing ---

    static Context shellContext() throws Exception {
        Class<?> at = Class.forName("android.app.ActivityThread");
        Constructor<?> c = at.getDeclaredConstructor(); c.setAccessible(true);
        Object thread = c.newInstance();
        set(at, null, "sCurrentActivityThread", thread);
        Field system = at.getDeclaredField("mSystemThread"); system.setAccessible(true); system.setBoolean(thread, true);
        Method m = at.getDeclaredMethod("getSystemContext"); m.setAccessible(true);
        Context shell = new ShellContext((Context) m.invoke(thread));
        try {
            Class<?> internal = Class.forName("android.app.ActivityThreadInternal");
            Constructor<?> cc = Class.forName("android.app.ConfigurationController").getDeclaredConstructor(internal);
            cc.setAccessible(true); set(at, thread, "mConfigurationController", cc.newInstance(thread));
        } catch (Throwable t) { log("no configuration controller: " + t); }
        set(at, thread, "mInitialApplication", Instrumentation.newApplication(Application.class, shell));
        return shell;
    }

    static void set(Class<?> type, Object target, String name, Object value) throws Exception {
        Field f = type.getDeclaredField(name); f.setAccessible(true); f.set(target, value);
    }

    static Object hidden(Object target, String name) throws Exception {
        Method m = target.getClass().getDeclaredMethod(name); m.setAccessible(true);
        return m.invoke(target);
    }

    interface Check { Object get() throws Exception; }
    static void attempt(String name, Check c) {
        try { log(name + " = " + c.get()); }
        catch (Throwable t) { Throwable r = root(t); log(name + " = ERROR " + r.getClass().getSimpleName() + ": " + r.getMessage()); }
    }

    static Throwable root(Throwable t) {
        while (t instanceof InvocationTargetException && t.getCause() != null) t = t.getCause();
        return t;
    }

    static void check(boolean ok, String message) { if (!ok) throw new IllegalStateException(message); }
    static String type(AudioDeviceInfo d) { return d == null ? "none" : String.valueOf(d.getType()); }
    static String opt(String name, String fallback) { return opts.getOrDefault(name, fallback); }
    static boolean flag(String name) { return opt(name, "false").equals("true"); }
    static long deadline() { return SystemClock.elapsedRealtime() + 1000L * Math.min(120, Integer.parseInt(opt("seconds", "10"))); }
    static void log(String line) { System.out.println(line); }
}
