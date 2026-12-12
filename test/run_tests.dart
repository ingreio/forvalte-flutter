import 'dart:convert';
import 'dart:io';

import '../lib/forvalte.dart';
import '../lib/src/sha512.dart';

typedef Json = Map<String, dynamic>;
const customer = 'customer /#?';
const entitlement = {'status': 'active', 'capacity': 2};
const verified = {'state': 'verified', 'entitlement': entitlement};
var passed = 0;

void equal(Object? actual, Object? expected, [String? field]) {
  if (jsonEncode(actual) != jsonEncode(expected)) {
    throw StateError('Mismatch${field == null ? '' : ' for $field'}');
  }
}

Future<void> test(String name, Future<void> Function() run) async {
  try {
    await run();
    passed++;
    stdout.writeln('PASS $name');
  } catch (error, stack) {
    stderr.writeln('FAIL $name\n${error.runtimeType}\n$stack');
    rethrow;
  }
}

Json vectors(String name) => jsonDecode(
  File.fromUri(Platform.script.resolve('../testdata/$name-vectors.json'))
      .readAsStringSync(),
) as Json;

class FakeStore implements ForvalteStoreBridge {
  @override
  final String provider;
  final List<Json> steps, owned, attempts = [];
  final List<String> finished = [];
  final List<bool> restoreSync = [];
  final List<String> events;
  int manages = 0;
  bool failFinish = false;
  FakeStore(
    this.provider,
    this.events, {
    this.steps = const [],
    this.owned = const [],
  });

  @override
  Future<Json> purchase(ForvalteJson context) async {
    attempts.add(context);
    return steps[attempts.length - 1];
  }

  @override
  Future<List<Json>> restore({required bool sync}) async {
    restoreSync.add(sync);
    return owned;
  }

  @override
  Future<void> finish(String token) async {
    if (failFinish) throw const FileSystemException();
    events.add('finish');
    finished.add(token);
  }

  @override
  Future<void> manageSubscriptions() async => manages++;
}

Future<void> withServer(
  Future<void> Function(HttpRequest) handle,
  Future<void> Function(String) run,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    try {
      await handle(request);
    } catch (error, stack) {
      stderr.writeln('Loopback handler failed: ${error.runtimeType}\n$stack');
      request.response.statusCode = 500;
      await request.response.close();
      rethrow;
    }
  });
  try {
    await run('http://127.0.0.1:${server.port}');
  } finally {
    await server.close(force: true);
  }
}

Future<void> respond(
  HttpRequest request,
  Json spec, {
  Json success = verified,
}) async {
  final status = spec['status'] as int;
  if (status == 0) {
    final socket = await request.response.detachSocket(writeHeaders: false);
    socket.destroy();
    return;
  }
  request.response
    ..statusCode = status
    ..headers.contentType = ContentType.json;
  request.response.write(
    jsonEncode(
      status < 300
          ? success
          : {
              'error': {
                'code': spec['code'],
                'message': 'Fixture refusal',
                if (spec case {'nextAction': final String action})
                  'nextAction': action,
              },
            },
    ),
  );
  await request.response.close();
}

Future<Json> body(HttpRequest request) async =>
    jsonDecode(await utf8.decoder.bind(request).join()) as Json;

Future<void> licenseTests() async {
  final fixture = vectors('license');
  final key = fixture['publicKey'] as String;
  final now = fixture['verificationTime'] as int;
  for (final entry in (fixture['cases'] as List).cast<Json>()) {
    await test('license ${entry['name']}', () async {
      ForvalteJson? claims;
      try {
        claims = verifyLicense(
          entry['license'],
          key,
          nowUnix: now,
          expectedApp: 'vector-app',
        );
      } on FormatException catch (e) {
        if (entry['valid'] == true) stderr.writeln(e.message);
      }
      equal(claims != null, entry['valid']);
      if (claims != null) {
        equal(claims['iss'], 'forvalte');
        equal(claims['app'], 'vector-app');
        switch (entry['name']) {
          case 'one_time':
            equal(claims['plan'], 'lifetime');
            equal(claims.containsKey('exp'), false);
          case 'subscription':
            equal(claims['capacity'], 4);
            equal(claims['entitlements'], ['export', 'sync']);
        }
      }
    });
  }
  await test('license expiry boundary, app binding, and weak key', () async {
    final token = fixture['cases'][1]['license'] as String;
    final claims = verifyLicense(token, key, nowUnix: now);
    // For the identity key, R = the base point and S = 1 satisfy the equation
    // for any message unless the verifier rejects the key.
    final signature = base64UrlEncode([
      0x58,
      ...List.filled(31, 0x66),
      1,
      ...List.filled(31, 0),
    ]).replaceAll('=', '');
    final forged = [...token.split('.').take(2), signature].join('.');
    for (final verify in <void Function()>[
      () => verifyLicense(token, key, nowUnix: claims['exp'] as int),
      () => verifyLicense(token, key, nowUnix: now, expectedApp: 'wrong-app'),
      () => verifyLicense(
        forged,
        'AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        nowUnix: now,
      ),
    ]) {
      try {
        verify();
        throw StateError('Invalid license accepted');
      } on FormatException {
        // Expected.
      }
    }
  });
  await test('SHA-512 known answer', () async {
    final digest = sha512(ascii.encode('abc'))
        .map((n) => n.toRadixString(16).padLeft(2, '0'))
        .join();
    equal(
      digest,
      'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a'
      '2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f',
    );
  });
}

Future<void> flowTests() async {
  final fixture = vectors('flow');
  for (final entry in (fixture['buy_cases'] as List).cast<Json>()) {
    await test('buy ${entry['name']}', () async {
      final context = entry['context'] as Json;
      final steps = (entry['storeSteps'] as List).cast<Json>();
      final expect = entry['expect'] as Json;
      final events = <String>[];
      final store = FakeStore(context['provider'], events, steps: steps);
      final submits = <Json>[];
      final contexts = <Json>[];
      await withServer(
        (request) async {
          equal(request.method, 'POST');
          final payload = await body(request);
          switch (request.uri.pathSegments) {
            case ['v1', 'customers', customer, 'purchase-contexts']:
              contexts.add(payload);
              await respond(request, {'status': 200}, success: context);
            case ['v1', 'customers', customer, 'purchases']:
              submits.add(payload);
              events.add('submit');
              await respond(request, entry['serverSubmit'] as Json);
            default:
              throw StateError('Unexpected route');
          }
        },
        (url) async {
          final client = ForvalteClient(
            baseUrl: url,
            apiKey: 'fvt_pub_test_fixture',
            userToken: 'jwt-fixture',
          );
          try {
            final flow = ForvalteFlow(client, store, customer);
            final result = await flow.buy(
              entry['offeringId'],
              seats: entry['seats'],
            );
            equal(result.outcome, expect['outcome'], 'outcome');
            if (expect.containsKey('code'))
              equal(result.error?.code, expect['code'], 'error code');
            equal(result.finished, expect['finishCalled'], 'finished');
            equal(
              result.entitlement,
              result.outcome == 'verified' ? entitlement : null,
            );
            equal(contexts.single, {
              'offeringId': entry['offeringId'],
              'provider': context['provider'],
              'quantity': entry['seats'],
            });
            equal(store.attempts.length, expect['storePurchaseCalls']);
            equal(store.attempts.first, context);
            equal(submits.length, expect['submitCalls']);
            if (submits.isNotEmpty) {
              equal(submits.single['evidence'], steps.last['evidence']);
              final sent =
                  expect['purchaseContextIdSent'] ??
                  (context['provider'] == 'apple');
              equal(
                submits.single['purchaseContextId'],
                sent ? context['id'] : null,
              );
            }
            if (store.attempts.length == 2) {
              equal(store.attempts.last, {...context}..remove('offerId'));
              if (expect.containsKey('expectedReplacement')) {
                equal(
                  store.attempts.last['replacement'],
                  expect['expectedReplacement'],
                );
              }
            }
            equal(
              store.finished,
              expect['finishCalled'] ? [expect['finishedToken']] : [],
            );
            equal(events, [
              if (submits.isNotEmpty) 'submit',
              if (result.finished) 'finish',
            ]);
          } finally {
            client.close();
          }
        },
      );
    });
  }

  for (final entry in (fixture['restore_drain_cases'] as List).cast<Json>()) {
    await test('restore and drain ${entry['name']}', () async {
      final transactions = (entry['transactions'] as List).cast<Json>();
      final expect = entry['expect'] as Json;
      for (final sync in [true, false]) {
        final events = <String>[];
        final store = FakeStore(entry['provider'], events, owned: transactions);
        var submitted = 0, entitlementCalls = 0;
        await withServer(
          (request) async {
            switch (request.uri.pathSegments) {
              case ['v1', 'customers', customer, 'restores']:
                final tx = transactions[submitted++];
                equal(request.method, 'POST');
                equal(await body(request), {'evidence': tx['evidence']});
                events.add('submit');
                await respond(request, tx['serverSubmit']);
              case ['v1', 'customers', customer, 'entitlement']:
                entitlementCalls++;
                events.add('entitlement');
                await respond(request, {'status': 200}, success: entitlement);
              default:
                throw StateError('Unexpected route');
            }
          },
          (url) async {
            final client = ForvalteClient(
              baseUrl: url,
              apiKey: 'fvt_sec_test_fixture',
            );
            try {
              final flow = ForvalteFlow(client, store, customer);
              final result = sync ? await flow.restore() : await flow.drain();
              equal(
                result.results.map((r) => r.outcome).toList(),
                expect['outcomes'],
              );
              equal(result.entitlement, entitlement);
              equal(result.error, null);
              equal(store.finished, expect['finishedTokens']);
              equal(store.restoreSync, [sync]);
              equal(submitted, transactions.length);
              equal(entitlementCalls, expect['entitlementCalls']);
              equal(events, [
                for (final tx in transactions) ...[
                  'submit',
                  if (store.finished.contains(tx['finishToken'])) 'finish',
                ],
                'entitlement',
              ]);
            } finally {
              client.close();
            }
          },
        );
      }
    });
  }
}

Future<void> clientTests() async {
  await test(
    'client auth, idempotency, errors, offerings and management',
    () async {
      final keys = <String?>[];
      final headers = <(String?, String?)>[];
      final evidence = {
        'provider': 'google',
        'purchaseToken': 'synthetic-token',
      };
      const offerings = {
        'offerings': [
          {'id': 'team'},
        ],
      };
      await withServer(
        (request) async {
          headers.add((
            request.headers.value('Authorization'),
            request.headers.value('X-Forvalte-User-Token'),
          ));
          keys.add(request.headers.value('Idempotency-Key'));
          switch (request.uri.pathSegments.last) {
            case 'offerings':
              await respond(request, {'status': 200}, success: offerings);
            case 'purchases':
              equal(await body(request), {'evidence': evidence});
              await respond(request, {'status': 200});
            case 'purchase-contexts':
              await body(request);
              await respond(request, {'status': 200});
            case 'entitlement':
              request.response
                ..statusCode = 409
                ..headers.set('X-Request-Id', 'header-id')
                ..write(
                  jsonEncode({
                    'error': {
                      'code': 'other_provider_active',
                      'nextAction': 'manage',
                      'message': 'Use the original store',
                      'requestId': 'body-id',
                    },
                  }),
                );
              await request.response.close();
            default:
              throw StateError('Unexpected route');
          }
        },
        (url) async {
          final pub = ForvalteClient(
            baseUrl: '$url/',
            apiKey: 'fvt_pub_test_fixture',
            userToken: 'fixture-jwt',
          );
          final sec = ForvalteClient(
            baseUrl: url,
            apiKey: 'fvt_sec_test_fixture',
          );
          final store = FakeStore('google', []);
          try {
            final flow = ForvalteFlow(pub, store, customer);
            equal(await flow.offerings(), offerings);
            await flow.manageSubscriptions();
            equal(store.manages, 1);
            for (var i = 0; i < 2; i++) {
              await pub.request(
                'purchases',
                customerId: customer,
                body: {'evidence': evidence},
                replay: true,
              );
              await sec.request(
                'purchase-contexts',
                customerId: customer,
                body: {'offeringId': 'team', 'provider': 'google'},
              );
            }
            try {
              await flow.entitlement();
              throw StateError('Expected structured error');
            } on ForvalteError catch (error) {
              equal(
                [
                  error.status,
                  error.code,
                  error.message,
                  error.requestId,
                  error.nextAction,
                  error.retryable,
                ],
                [
                  409,
                  'other_provider_active',
                  'Use the original store',
                  'body-id',
                  'manage',
                  false,
                ],
              );
            }
            for (final i in [0, 1, 3, 5]) {
              equal(headers[i].$1, 'Bearer fvt_pub_test_fixture');
              equal(headers[i].$2, 'fixture-jwt');
            }
            for (final i in [2, 4]) {
              equal(headers[i].$1, 'Bearer fvt_sec_test_fixture');
              equal(headers[i].$2, null);
            }
            equal(keys.map((key) => key != null && key.isNotEmpty).toList(), [
              false,
              true,
              true,
              true,
              true,
              false,
            ]);
            equal(keys[1], keys[3]);
            equal(keys[2] == keys[4], false);
            equal(keys[1]!.contains(evidence['purchaseToken']!), false);
          } finally {
            pub.close();
            sec.close();
          }
        },
      );
    },
  );

  await test(
    'unrecognized success and failed finishing remain recoverable',
    () async {
      final tx = {
        'result': 'purchased',
        'finishToken': 'tx',
        'evidence': {'provider': 'apple', 'signedTransaction': 'fixture'},
      };
      final store = FakeStore('apple', [], owned: [tx])..failFinish = true;
      var submits = 0;
      await withServer(
        (request) async {
          if (request.uri.pathSegments.last == 'restores') {
            await body(request);
            final result = submits++ == 0
                ? {'entitlement': entitlement}
                : verified;
            await respond(request, {'status': 200}, success: result);
          } else {
            await respond(request, {'status': 200}, success: entitlement);
          }
        },
        (url) async {
          final client = ForvalteClient(
            baseUrl: url,
            apiKey: 'fvt_pub_test_fixture',
          );
          try {
            final flow = ForvalteFlow(client, store, customer);
            final bad = (await flow.drain()).results.single;
            equal([bad.outcome, bad.finished], ['retryable', false]);
            final failed = (await flow.drain()).results.single;
            equal([failed.outcome, failed.finished], ['verified', false]);
            store.failFinish = false;
            equal((await flow.drain()).results.single.finished, true);
            equal(store.finished, ['tx']);
          } finally {
            client.close();
          }
        },
      );
    },
  );
}

Future<void> main() async {
  await licenseTests();
  await flowTests();
  await clientTests();
  stdout.writeln('$passed tests passed');
}
