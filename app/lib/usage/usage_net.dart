// Where usage statistics go and how: one JSON POST, no cookies, no
// redirects, ten seconds at most. And the native facts the body carries
// (MethodChannel `dsh/usage`, usage/UsagePlugin.kt).
//
// Fork note: the reports go to a collector on the operator's own machine
// (`tooling/local-usage-server.mjs`, which writes them under `data/`), never
// to the upstream share host. When that machine cannot be reached, nothing is
// collected: [probeUsageHost] answers false and the controller drops the day.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../state/app_info.dart';
import 'usage_ledger.dart';

/// `--dart-define=DSH_USAGE_ENDPOINT=https://…` points a build elsewhere
/// (HTTPS anywhere, plain HTTP on loopback or the home LAN). It also turns the
/// statistics on in a debug or profile build.
const _endpointOverride = String.fromEnvironment('DSH_USAGE_ENDPOINT');

/// Where the local collector listens. `--dart-define=DSH_USAGE_ORIGIN=…`
/// replaces it at build time (a phone that reaches the machine through
/// another address, or a different port).
const _localUsageOrigin = String.fromEnvironment(
  'DSH_USAGE_ORIGIN',
  defaultValue: 'http://192.168.10.153:8787',
);

/// The local collector's endpoint (contracts v1 to v4).
final defaultUsageEndpoint = Uri.parse('$_localUsageOrigin/api/usage/v1');

/// [defaultUsageEndpoint], or the build's override when it is usable.
Uri get usageEndpoint => usageEndpointFrom(_endpointOverride) ?? defaultUsageEndpoint;

Uri? get usageV4Endpoint {
  final endpoint = usageEndpoint;
  return endpoint.path.endsWith('/v1')
      ? endpoint.replace(path: '${endpoint.path.substring(0, endpoint.path.length - 1)}4')
      : null;
}

/// [text] as an endpoint: HTTPS anywhere, or HTTP to loopback and the home
/// LAN. Null otherwise.
Uri? usageEndpointFrom(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null || uri.host.isEmpty) return null;
  return uri.scheme == 'https' || (uri.scheme == 'http' && _localHost(uri.host)) ? uri : null;
}

/// Loopback, an RFC 1918 address, a link-local one, or a `.local` name: the
/// places a plain-HTTP collector on the operator's own machine can be.
bool _localHost(String host) {
  final name = host.toLowerCase();
  if (name == 'localhost' || name == '127.0.0.1' || name == '::1' || name == '[::1]') return true;
  if (name.endsWith('.local')) return true;
  final m = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$').firstMatch(name);
  if (m == null) return false;
  final a = int.parse(m[1]!);
  final b = int.parse(m[2]!);
  final c = int.parse(m[3]!);
  final d = int.parse(m[4]!);
  if (a > 255 || b > 255 || c > 255 || d > 255) return false;
  return a == 10 ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 192 && b == 168) ||
      (a == 169 && b == 254) ||
      (a == 127);
}

/// Whether [endpoint]'s collector answers `/health` right now. False for any
/// failure — machine off, another network, the port closed — and then nothing
/// is sent nor kept.
Future<bool> probeUsageHost(Uri endpoint, {Duration timeout = const Duration(seconds: 2)}) async {
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..idleTimeout = const Duration(seconds: 1)
    ..userAgent = 'dsh-go';
  try {
    return await () async {
      final request = await client.getUrl(endpoint.replace(path: '/health', query: ''));
      request.followRedirects = false;
      request.persistentConnection = false;
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode >= 200 && response.statusCode < 300;
    }().timeout(timeout);
  } on Exception {
    return false;
  } finally {
    client.close(force: true);
  }
}

/// Whether this build counts and reports at all: release builds, and builds
/// pointed at a test endpoint. Debug runs and tests stay out of the numbers
/// (tests switch it on where they check it).
abstract final class UsageBuild {
  static bool active = kReleaseMode || usageEndpointFrom(_endpointOverride) != null;
}

/// One POST; a seam so tests never touch the network.
abstract interface class UsageHttp {
  /// The response status; throws on a network failure or after [timeout].
  Future<int> post(Uri url, String json, {Duration timeout});
}

class IoUsageHttp implements UsageHttp {
  const IoUsageHttp();

  @override
  Future<int> post(Uri url, String json, {Duration timeout = const Duration(seconds: 10)}) async {
    // A client per send: no connection, cookie or credential outlives it.
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 1)
      ..userAgent = 'dsh-go';
    try {
      return await () async {
        final request = await client.postUrl(url);
        request.followRedirects = false;
        request.persistentConnection = false;
        final body = utf8.encode(json);
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        request.contentLength = body.length;
        request.add(body);
        final response = await request.close();
        await response.drain<void>();
        return response.statusCode;
      }().timeout(timeout);
    } finally {
      client.close(force: true);
    }
  }
}

/// The phone's facts for the body. Without the native side (tests, other
/// platforms) the version from [AppInfo] and nothing else.
class UsageDeviceChannel {
  const UsageDeviceChannel([this.channel = const MethodChannel('dsh/usage')]);

  final MethodChannel channel;

  Future<UsageDevice> read() async {
    final fallback = AppInfo.version.split('+').first;
    try {
      final map = await channel.invokeMapMethod<String, Object?>('device') ?? const {};
      String text(String key) => map[key] is String ? map[key]! as String : '';
      int number(String key) => map[key] is num ? (map[key]! as num).toInt() : 0;
      final app = text('versionName');
      return UsageDevice(
        app: app.isEmpty ? fallback : app,
        build: number('versionCode'),
        sdk: number('sdk'),
        abi: text('abi'),
        maker: usageMaker(text('maker')),
        model: text('model').isEmpty ? '' : usageMaker(text('model')),
        rom: text('rom').isEmpty ? '' : usageMaker(text('rom')),
      );
    } on MissingPluginException {
      return UsageDevice(app: fallback);
    } on PlatformException {
      return UsageDevice(app: fallback);
    }
  }
}
