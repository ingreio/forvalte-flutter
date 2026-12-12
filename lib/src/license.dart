import 'dart:convert';

import 'client.dart';
import 'sha512.dart';

/// Returns the authenticated claims, or throws [FormatException].
ForvalteJson verifyLicense(String token, String publicKeyBase64Url, {int? nowUnix, String? expectedApp}) {
  final parts = token.split('.');
  if (parts.length != 3) throw const FormatException('Malformed license');
  final header = jsonDecode(utf8.decode(_decode(parts[0])));
  if (header is! ForvalteJson || header['alg'] != 'EdDSA' || header['typ'] != 'forvalte-license+jwt')
    throw const FormatException('Invalid license header');
  final key = _decode(publicKeyBase64Url), signature = _decode(parts[2]);
  if (key.length != 32 || signature.length != 64) throw const FormatException('Invalid Ed25519 length');
  final r = signature.sublist(0, 32), s = _little(signature.sublist(32));
  final a = _point(key);
  final h = _little(sha512([...r, ...key, ...ascii.encode('${parts[0]}.${parts[1]}')])) % _l;
  if (s >= _l || a == _identity || _multiply(a, _l) != _identity ||
      _multiply(_base, s) != _add(_point(r), _multiply(a, h)))
    throw const FormatException('Invalid license signature');
  final claims = jsonDecode(utf8.decode(_decode(parts[1])));
  if (claims is! ForvalteJson || claims['iss'] != 'forvalte' || claims['app'] is! String ||
      (expectedApp != null && claims['app'] != expectedApp)) throw const FormatException('Invalid license issuer or app');
  final now = nowUnix ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final exp = claims['exp'];
  if (claims.containsKey('exp') && (exp is! int || now >= exp)) throw const FormatException('Invalid or expired license');
  return claims;
}

List<int> _decode(String encoded) {
  final bytes = base64Url.decode(base64Url.normalize(encoded));
  if (base64UrlEncode(bytes).replaceAll('=', '') != encoded) throw const FormatException('Invalid base64url');
  return bytes;
}

typedef _Point = (BigInt, BigInt);
final _p = (BigInt.one << 255) - BigInt.from(19);
final _l = (BigInt.one << 252) + BigInt.parse('27742317777372353535851937790883648493');
final _d = -BigInt.from(121665) * BigInt.from(121666).modInverse(_p) % _p;
final _identity = (BigInt.zero, BigInt.one);
final _base = _point([0x58, ...List.filled(31, 0x66)]);

BigInt _little(List<int> bytes) =>
    bytes.reversed.fold(BigInt.zero, (value, byte) => (value << 8) | BigInt.from(byte));

_Point _point(List<int> bytes) {
  final encoded = _little(bytes);
  final odd = (encoded >> 255).isOdd;
  final y = encoded & ((BigInt.one << 255) - BigInt.one);
  if (y >= _p) throw const FormatException('Invalid Ed25519 point');
  final yy = y * y % _p;
  final xx = (yy - BigInt.one) * (_d * yy + BigInt.one).modInverse(_p) % _p;
  var x = xx.modPow((_p + BigInt.from(3)) >> 3, _p);
  if (x * x % _p != xx) x = x * BigInt.two.modPow((_p - BigInt.one) >> 2, _p) % _p;
  if (x * x % _p != xx || (x == BigInt.zero && odd)) throw const FormatException('Invalid Ed25519 point');
  return (x.isOdd == odd ? x : _p - x, y);
}

// RFC 8032 affine addition. Verification uses public points and scalars only.
_Point _add(_Point a, _Point b) {
  final (x1, y1) = a;
  final (x2, y2) = b;
  final product = _d * x1 * x2 * y1 * y2 % _p;
  return ((x1 * y2 + x2 * y1) * (BigInt.one + product).modInverse(_p) % _p,
      (y1 * y2 + x1 * x2) * (BigInt.one - product).modInverse(_p) % _p);
}

_Point _multiply(_Point point, BigInt scalar) {
  var result = _identity;
  for (; scalar > BigInt.zero; scalar >>= 1) {
    if (scalar.isOdd) result = _add(result, point);
    point = _add(point, point);
  }
  return result;
}
