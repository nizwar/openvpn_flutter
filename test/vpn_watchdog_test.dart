import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openvpn_flutter/openvpn_flutter.dart';

const _control = MethodChannel('id.laskarmedia.openvpn_flutter/vpncontrol');
const _stageChannel = EventChannel('id.laskarmedia.openvpn_flutter/vpnstage');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('vpnWatchdogShouldCut', () {
    const staleAfterMs = 35000;
    const startupGraceMs = 60000;
    const armedAtMs = 1000000;

    bool shouldCut(int nowMs, int? lastHeartbeatMs) => vpnWatchdogShouldCut(
          nowMs: nowMs,
          armedAtMs: armedAtMs,
          lastHeartbeatMs: lastHeartbeatMs,
          staleAfterMs: staleAfterMs,
          startupGraceMs: startupGraceMs,
        );

    test('never cuts during the startup grace without a heartbeat', () {
      expect(shouldCut(armedAtMs, null), isFalse);
      expect(shouldCut(armedAtMs + startupGraceMs - 1, null), isFalse);
    });

    test('cuts after the grace when no heartbeat was ever received', () {
      expect(shouldCut(armedAtMs + startupGraceMs, null), isTrue);
    });

    test('the first heartbeat ends the grace: silence then cuts', () {
      const firstBeat = armedAtMs + 5000;
      expect(shouldCut(firstBeat + staleAfterMs, firstBeat), isFalse);
      expect(shouldCut(firstBeat + staleAfterMs + 1, firstBeat), isTrue);
      // Well before the end of the 60 s grace.
      expect(
        firstBeat + staleAfterMs + 1 - armedAtMs,
        lessThan(startupGraceMs),
      );
    });

    test('a heartbeat written at arming time counts', () {
      expect(shouldCut(armedAtMs + staleAfterMs + 1, armedAtMs), isTrue);
    });

    test('a heartbeat older than the arming (previous session) is ignored', () {
      const leftover = armedAtMs - 1000;
      expect(shouldCut(armedAtMs + startupGraceMs - 1, leftover), isFalse);
      expect(shouldCut(armedAtMs + startupGraceMs, leftover), isTrue);
    });

    test('app killed 8 s after arming: cut within staleAfter + one check', () {
      const checkIntervalMs = 15000;
      const killAt = armedAtMs + 8000;
      const lastBeat = killAt;
      var tick = armedAtMs + checkIntervalMs;
      while (!shouldCut(tick, lastBeat)) {
        tick += checkIntervalMs;
      }
      expect(tick - killAt, lessThanOrEqualTo(staleAfterMs + checkIntervalMs));
      expect(tick - killAt, lessThan(startupGraceMs - 8000));
    });

    test('keeps the tunnel while the heartbeat is fresh', () {
      const now = armedAtMs + 120000;
      expect(shouldCut(now, now - 10000), isFalse);
      expect(shouldCut(now, now - staleAfterMs), isFalse);
    });

    test('cuts when the heartbeat is stale', () {
      const now = armedAtMs + 120000;
      expect(shouldCut(now, now - staleAfterMs - 1), isTrue);
    });

    test('a heartbeat in the future (clock change) is not stale', () {
      const now = armedAtMs + 120000;
      expect(shouldCut(now, now + 5000), isFalse);
    });
  });

  group('VpnWatchdogConfig', () {
    test(
      'defaults check at most every 30 s and tolerate missed heartbeats',
      () {
        const config = VpnWatchdogConfig();
        expect(
          config.checkInterval,
          lessThanOrEqualTo(const Duration(seconds: 30)),
        );
        expect(config.staleAfter, greaterThan(config.heartbeatInterval * 3));
        expect(config.validate, returnsNormally);
        expect(config.toArguments(), {
          'checkIntervalMs': 15000,
          'staleAfterMs': 35000,
          'startupGraceMs': 60000,
        });
      },
    );

    test('rejects a stale threshold too close to the heartbeat period', () {
      const config = VpnWatchdogConfig(
        heartbeatInterval: Duration(seconds: 20),
        staleAfter: Duration(seconds: 30),
      );
      expect(config.validate, throwsArgumentError);
    });

    test('rejects non-positive periods', () {
      const config = VpnWatchdogConfig(checkInterval: Duration.zero);
      expect(config.validate, throwsArgumentError);
    });
  });

  group('OpenVPN watchdog', () {
    late List<MethodCall> calls;
    late bool supported;
    late OpenVPN vpn;

    setUp(() {
      calls = [];
      supported = true;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_control, (call) async {
        calls.add(call);
        if (call.method.startsWith('watchdog_') && !supported) {
          throw MissingPluginException();
        }
        if (call.method == 'initialize' || call.method == 'stage') {
          return 'disconnected';
        }
        return null;
      });
      messenger.setMockStreamHandler(
        _stageChannel,
        MockStreamHandler.inline(onListen: (_, __) {}),
      );
      vpn = OpenVPN();
    });

    tearDown(() => vpn.dispose());

    Future<void> initialize() => vpn.initialize(
          groupIdentifier: 'group.test',
          providerBundleIdentifier: 'test.extension',
          localizedDescription: 'Test',
        );

    List<String> watchdogCalls() => [
          for (final call in calls)
            if (call.method.startsWith('watchdog_')) call.method,
        ];

    test('requires initialize', () {
      expect(vpn.startWatchdog, throwsStateError);
    });

    test('rejects invalid settings before calling the platform', () async {
      await initialize();
      await expectLater(
        vpn.startWatchdog(
          config: const VpnWatchdogConfig(staleAfter: Duration(seconds: 5)),
        ),
        throwsArgumentError,
      );
      expect(watchdogCalls(), isEmpty);
      expect(vpn.isWatchdogArmed, isFalse);
    });

    test('arms the platform side and sends heartbeats', () async {
      await initialize();
      final armed = await vpn.startWatchdog(
        config: const VpnWatchdogConfig(
          heartbeatInterval: Duration(milliseconds: 20),
          staleAfter: Duration(milliseconds: 50),
        ),
      );
      expect(armed, isTrue);
      expect(vpn.isWatchdogArmed, isTrue);
      expect(calls.last.method, 'watchdog_start');
      expect(calls.last.arguments, {
        'checkIntervalMs': 15000,
        'staleAfterMs': 50,
        'startupGraceMs': 60000,
      });

      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(
        watchdogCalls().where((m) => m == 'watchdog_heartbeat').length,
        greaterThanOrEqualTo(2),
      );

      await vpn.stopWatchdog();
      expect(vpn.isWatchdogArmed, isFalse);
      expect(watchdogCalls().last, 'watchdog_stop');
      final sent = watchdogCalls().length;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(watchdogCalls().length, sent);
    });

    test('disconnect stops the heartbeats', () async {
      await initialize();
      await vpn.startWatchdog();
      await vpn.disconnect();
      expect(vpn.isWatchdogArmed, isFalse);
      expect(calls.last.method, 'disconnect');
    });

    test('dispose stops the heartbeats', () async {
      await initialize();
      await vpn.startWatchdog();
      vpn.dispose();
      expect(vpn.isWatchdogArmed, isFalse);
    });

    test('returns false where the platform has no watchdog', () async {
      supported = false;
      await initialize();
      expect(await vpn.startWatchdog(), isFalse);
      expect(vpn.isWatchdogArmed, isFalse);
      await vpn.stopWatchdog();
    });
  });
}
