import 'dart:io';

import 'package:flutter/services.dart';

import 'forvalte.dart';

class ForvalteFlutterStore implements ForvalteStoreBridge {
  static const _channel = MethodChannel('io.ingreio.forvalte/billing');
  const ForvalteFlutterStore();

  @override
  String get provider => Platform.isIOS ? 'apple' : Platform.isAndroid ? 'google'
      : throw UnsupportedError('Forvalte stores require iOS or Android');
  @override
  Future<ForvalteJson> purchase(ForvalteJson context) async =>
      (await _channel.invokeMapMethod<String, Object?>('purchase', context))!;
  @override
  Future<List<ForvalteJson>> restore({required bool sync}) async =>
      (await _channel.invokeListMethod<Map>('restore', sync))!.map(ForvalteJson.from).toList();
  @override
  Future<void> finish(String token) => _channel.invokeMethod<void>('finish', token);
  @override
  Future<void> manageSubscriptions() => _channel.invokeMethod<void>('manageSubscriptions');
}
