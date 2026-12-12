# Forvalte for Flutter

`forvalte_flutter` connects iOS 15+ and Android API 21+ apps to Forvalte.
Configure your offerings in Forvalte and register their products with App Store
Connect or Play Console. Set the iOS app's deployment target to at least 15.0.

## Install

```sh
flutter pub add forvalte_flutter
```

```dart
import 'package:forvalte_flutter/forvalte.dart';
import 'package:forvalte_flutter/forvalte_flutter_channel.dart';

final client = ForvalteClient(
  baseUrl: 'https://api.forvalte.com',
  apiKey: publishableKey,
  userToken: signedInUserJwt,
);
final flow = ForvalteFlow(client, const ForvalteFlutterStore(), userSubject);

final offerings = await flow.offerings();
final purchase = await flow.buy('hosted_monthly', seats: 2);
final entitlement = await flow.entitlement();
```

Use the JWT subject as the customer ID. Keep `fvt_sec_` keys on your server.
Call `client.close()` when disposing of the client. Call `flow.identify(name: ..., email: ...)` (or `client.identify(customerId, ...)`) at signup or login to record
customer details; omitted fields are kept and empty strings clear them. Use `buy` for native
purchases, `restore` for the user's Restore Purchases action,
`drain` at sign-in or on resume to recover pending transactions silently,
and `manageSubscriptions` to open the device's store. For web checkout,
use the API's `checkout` action with `client.request` and open the returned URL.

`buy` returns a record with `outcome`, `entitlement`, `error`, and `finished`.
Use entitlement data to determine access. After a retryable response or a
finish failure, use `drain` to re-submit store evidence. The SDK finishes
transactions after a verified response or a terminal verified refusal.

The core is importable without the channel adapter on the Dart VM. To verify a
license offline, pass your trusted Ed25519 public key and app ID to
`verifyLicense(token, publicKey, expectedApp: appId)`. It returns the signed
claims or throws `FormatException`.

## Offline conformance

From `sdk/flutter`, run the core checks with the Dart SDK alone.

```sh
mise exec dart@latest -- dart analyze lib test
mise exec dart@latest -- dart test/run_tests.dart
```

The runner uses repository vectors and a loopback HTTP server. Its direct file
invocation skips dependency resolution for the Flutter plugin manifest.
