import 'client.dart';

abstract interface class ForvalteStoreBridge {
  String get provider;
  /// Returns a result and, for purchases, a finishToken and evidence.
  Future<ForvalteJson> purchase(ForvalteJson context);
  Future<List<ForvalteJson>> restore({required bool sync});
  Future<void> finish(String token);
  Future<void> manageSubscriptions();
}

typedef ForvalteOutcome = ({String outcome, ForvalteJson? entitlement, ForvalteError? error, bool finished});
typedef ForvalteRestore = ({List<ForvalteOutcome> results, ForvalteJson? entitlement, ForvalteError? error});

class ForvalteFlow {
  final ForvalteClient client;
  final ForvalteStoreBridge store;
  final String customerId;
  const ForvalteFlow(this.client, this.store, this.customerId);

  Future<ForvalteJson> identify({String? name, String? email}) => client.identify(customerId, name: name, email: email);
  Future<ForvalteJson> offerings() => client.request('offerings');
  Future<ForvalteJson> entitlement() => client.request('entitlement', customerId: customerId);
  Future<void> manageSubscriptions() => store.manageSubscriptions();
  Future<ForvalteRestore> restore() => drain(sync: true);

  Future<ForvalteOutcome> buy(String offeringId, {int? seats}) async {
    try {
      final provider = store.provider;
      final context = await client.request('purchase-contexts', customerId: customerId,
          body: {'offeringId': offeringId, 'provider': provider, 'quantity': ?seats});
      if (context['provider'] != provider || context['id'] is! String) return _result('store_error');
      var tx = await store.purchase(context);
      if (provider == 'google' && context['offerId'] != null && tx['result'] == 'offer_unavailable') {
        tx = await store.purchase({...context}..remove('offerId'));
      }
      final outcome = tx['result'];
      if (outcome == 'purchased') return await _settle('purchases', tx, provider == 'apple' ? context['id'] as String : null);
      return _result(outcome == 'pending' || outcome == 'cancelled' ? outcome as String : 'store_error');
    } on ForvalteError catch (error) {
      return _result(error.retryable ? 'retryable' : 'refused', error: error);
    } on Exception {
      return _result('store_error');
    }
  }

  Future<ForvalteRestore> drain({bool sync = false}) async {
    final results = [for (final tx in await store.restore(sync: sync)) await _settle('restores', tx)];
    try {
      return (results: results, entitlement: await entitlement(), error: null);
    } on ForvalteError catch (error) {
      return (results: results, entitlement: null, error: error);
    }
  }

  Future<ForvalteOutcome> _settle(String action, ForvalteJson tx, [String? context]) async {
    final evidence = tx['evidence'], token = tx['finishToken'];
    if (evidence is! Map || evidence['provider'] != store.provider || token is! String) return _result('store_error');
    final body = {'evidence': evidence, 'purchaseContextId': ?context};
    Future<bool> finish() => Future.sync(() => store.finish(token)).then((_) => true, onError: (Object _) => false);
    try {
      final reply = await client.request(action, customerId: customerId, body: body, replay: true);
      if (reply case {'state': 'verified', 'entitlement': final ForvalteJson access}) {
        return _result('verified', access: access, finished: await finish());
      }
      throw const ForvalteError(0, 'decode_error', 'Missing verification verdict');
    } on ForvalteError catch (error) {
      if (error.retryable) return _result('retryable', error: error);
      const terminal = {'purchase_owned_by_another_customer', 'purchase_unbound', 'purchase_not_eligible'};
      return _result('refused', error: error, finished: terminal.contains(error.code) && await finish());
    }
  }
}

ForvalteOutcome _result(String outcome, {ForvalteJson? access, ForvalteError? error, bool finished = false}) =>
    (outcome: outcome, entitlement: access, error: error, finished: finished);
