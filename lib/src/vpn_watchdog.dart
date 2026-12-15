/// Settings of the tunnel watchdog, see `OpenVPN.startWatchdog`.
///
/// The watchdog stops the tunnel when the app dies without disconnecting
/// (a crash, or the app killed from the app switcher). While it is armed the
/// app sends a heartbeat every [heartbeatInterval]; the VPN side checks every
/// [checkInterval] and stops the tunnel once the last heartbeat is older than
/// [staleAfter]. Until a first heartbeat newer than the arming arrives, it
/// waits [startupGrace] instead.
class VpnWatchdogConfig {
  /// How often the app sends a heartbeat.
  static const Duration defaultHeartbeatInterval = Duration(seconds: 10);

  /// How often the VPN side checks the heartbeat.
  static const Duration defaultCheckInterval = Duration(seconds: 15);

  /// Age after which the heartbeat is stale (more than 3 missed heartbeats).
  static const Duration defaultStaleAfter = Duration(seconds: 35);

  /// How long the VPN side waits for a first heartbeat after arming. Covers a
  /// tunnel that is still being established.
  static const Duration defaultStartupGrace = Duration(seconds: 60);

  /// Creates watchdog settings; the defaults suit most apps.
  const VpnWatchdogConfig({
    this.heartbeatInterval = defaultHeartbeatInterval,
    this.checkInterval = defaultCheckInterval,
    this.staleAfter = defaultStaleAfter,
    this.startupGrace = defaultStartupGrace,
  });

  /// How often the app sends a heartbeat.
  final Duration heartbeatInterval;

  /// How often the VPN side checks the heartbeat.
  final Duration checkInterval;

  /// Age after which the heartbeat is stale and the tunnel is stopped.
  final Duration staleAfter;

  /// How long the VPN side waits for a first heartbeat after arming.
  final Duration startupGrace;

  /// Throws an [ArgumentError] when the settings would stop the tunnel of an
  /// app that is still alive.
  void validate() {
    if (heartbeatInterval <= Duration.zero ||
        checkInterval <= Duration.zero ||
        startupGrace < Duration.zero) {
      throw ArgumentError("Watchdog durations must be positive");
    }
    if (staleAfter < heartbeatInterval * 2) {
      throw ArgumentError(
        "staleAfter must be at least twice heartbeatInterval",
      );
    }
  }

  /// The arguments of the `watchdog_start` method call.
  Map<String, int> toArguments() => {
        "checkIntervalMs": checkInterval.inMilliseconds,
        "staleAfterMs": staleAfter.inMilliseconds,
        "startupGraceMs": startupGrace.inMilliseconds,
      };
}

/// Whether the watchdog stops the tunnel, all times in milliseconds.
///
/// The native sides apply the same rule (Android `VpnWatchdog.shouldCut`, the
/// example `PacketTunnelProvider.watchdogShouldCut`). A heartbeat older than
/// the arming (left over from a previous session) does not count: without a
/// heartbeat since the arming, the tunnel is stopped after [startupGraceMs];
/// otherwise once the last heartbeat is older than [staleAfterMs].
bool vpnWatchdogShouldCut({
  required int nowMs,
  required int armedAtMs,
  required int? lastHeartbeatMs,
  required int staleAfterMs,
  required int startupGraceMs,
}) {
  if (lastHeartbeatMs == null || lastHeartbeatMs < armedAtMs) {
    return nowMs - armedAtMs >= startupGraceMs;
  }
  return nowMs - lastHeartbeatMs > staleAfterMs;
}
