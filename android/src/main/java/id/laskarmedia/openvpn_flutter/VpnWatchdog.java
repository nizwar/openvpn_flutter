package id.laskarmedia.openvpn_flutter;

import android.os.Handler;
import android.os.SystemClock;
import android.util.Log;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

/**
 * Stops the tunnel when the app dies without disconnecting.
 * <p>
 * OpenVPNService has no {@code android:process}: it runs in the app process and,
 * as a foreground service, keeps that process alive when the app is removed from
 * the recent apps screen. What dies then is the FlutterEngine (the Dart code), so
 * the Dart side sends the heartbeat and this class checks it, in memory, in the
 * process of the VPN service. If the whole process dies, the service and the
 * OpenVPN process (libovpnexec.so) go down with it.
 * <p>
 * Same rule as the Dart side ({@code vpnWatchdogShouldCut}). Arming comes from
 * the living app and counts as the first heartbeat, so the startup grace only
 * applies to heartbeats older than the arming. Main thread only.
 */
final class VpnWatchdog {
    private static final String TAG = "OpenVPNFlutter";

    private final Handler handler;
    private final Runnable stopTunnel;
    private final Runnable check = this::check;

    private boolean armed;
    private long armedAtMs;
    private long lastHeartbeatMs;
    private long checkIntervalMs;
    private long staleAfterMs;
    private long startupGraceMs;

    VpnWatchdog(@NonNull Handler handler, @NonNull Runnable stopTunnel) {
        this.handler = handler;
        this.stopTunnel = stopTunnel;
    }

    static boolean shouldCut(long nowMs, long armedAtMs, @Nullable Long lastHeartbeatMs,
                             long staleAfterMs, long startupGraceMs) {
        if (lastHeartbeatMs == null || lastHeartbeatMs < armedAtMs) {
            return nowMs - armedAtMs >= startupGraceMs;
        }
        return nowMs - lastHeartbeatMs > staleAfterMs;
    }

    boolean isArmed() {
        return armed;
    }

    void start(long checkIntervalMs, long staleAfterMs, long startupGraceMs) {
        handler.removeCallbacks(check);
        this.checkIntervalMs = checkIntervalMs;
        this.staleAfterMs = staleAfterMs;
        this.startupGraceMs = startupGraceMs;
        armedAtMs = SystemClock.elapsedRealtime();
        lastHeartbeatMs = armedAtMs;
        armed = true;
        handler.postDelayed(check, checkIntervalMs);
    }

    void heartbeat() {
        lastHeartbeatMs = SystemClock.elapsedRealtime();
    }

    void stop() {
        armed = false;
        handler.removeCallbacks(check);
    }

    private void check() {
        if (!armed) {
            return;
        }
        long now = SystemClock.elapsedRealtime();
        if (shouldCut(now, armedAtMs, lastHeartbeatMs, staleAfterMs, startupGraceMs)) {
            Log.w(TAG, "Watchdog: no heartbeat from the app for " + (now - lastHeartbeatMs) / 1000
                    + " s, stopping the VPN");
            stop();
            stopTunnel.run();
            return;
        }
        handler.postDelayed(check, checkIntervalMs);
    }
}
