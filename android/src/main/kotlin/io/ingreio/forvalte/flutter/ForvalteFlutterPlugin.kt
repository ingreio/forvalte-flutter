package io.ingreio.forvalte.flutter

import android.app.Activity
import android.content.Intent
import android.net.Uri
import com.android.billingclient.api.*
import com.android.billingclient.api.BillingClient.BillingResponseCode.*
import com.android.billingclient.api.BillingClient.ProductType.*
import com.android.billingclient.api.BillingFlowParams.SubscriptionUpdateParams
import com.android.billingclient.api.BillingFlowParams.SubscriptionUpdateParams.ReplacementMode.*
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.*

class ForvalteFlutterPlugin : FlutterPlugin, ActivityAware {
    private lateinit var channel: MethodChannel
    private lateinit var billing: BillingClient
    private lateinit var scope: CoroutineScope
    private var activity: Activity? = null
    private var setup: CompletableDeferred<BillingResult>? = null
    private var purchase: CompletableDeferred<Pair<BillingResult, List<Purchase>?>>? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        billing = BillingClient.newBuilder(binding.applicationContext)
            .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
            .enableAutoServiceReconnection().setListener { response, items -> purchase?.complete(response to items) }.build()
        channel = MethodChannel(binding.binaryMessenger, "io.ingreio.forvalte/billing")
        channel.setMethodCallHandler { call, reply -> scope.launch {
            try {
                val value = when (call.method) {
                    "purchase" -> buy(call.arguments as Map<*, *>)
                    "restore" -> owned()
                    "finish" -> {
                        val token = call.arguments as String
                        if (token.isNotEmpty()) connected().acknowledgePurchase(AcknowledgePurchaseParams.newBuilder().setPurchaseToken(token).build()).check()
                        null
                    }
                    "manageSubscriptions" -> {
                        requireNotNull(activity).startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://play.google.com/store/account/subscriptions")))
                        null
                    }
                    else -> return@launch reply.notImplemented()
                }
                reply.success(value)
            } catch (error: Exception) {
                if (error is CancellationException) throw error
                reply.error("store_error", null, null)
            }
        } }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        scope.cancel()
        setup = null
        billing.endConnection()
    }
    override fun onAttachedToActivity(binding: ActivityPluginBinding) { activity = binding.activity }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)
    override fun onDetachedFromActivityForConfigChanges() { activity = null }
    override fun onDetachedFromActivity() {
        activity = null
        purchase?.completeExceptionally(IllegalStateException("Activity detached"))
    }

    private suspend fun connected(): BillingClient {
        if (billing.isReady) return billing
        val ready = setup ?: CompletableDeferred<BillingResult>().also {
            setup = it
            billing.startConnection(object : BillingClientStateListener {
                override fun onBillingSetupFinished(response: BillingResult) { it.complete(response) }
                override fun onBillingServiceDisconnected() { it.completeExceptionally(IllegalStateException("Play disconnected")) }
            })
        }
        try { ready.await().check() } finally { if (setup === ready) setup = null }
        return billing
    }

    @Suppress("DEPRECATION") // Forvalte identifies the replacement by its old purchase token.
    private suspend fun buy(context: Map<*, *>): Map<String, Any> {
        val client = connected()
        val id = context["productId"] as String
        val base = context["basePlanId"] as? String
        val offer = context["offerId"] as? String
        val product = QueryProductDetailsParams.Product.newBuilder().setProductId(id)
            .setProductType(if (base == null) INAPP else SUBS).build()
        val details = client.queryProductDetails(QueryProductDetailsParams.newBuilder().setProductList(listOf(product)).build())
        details.billingResult.check()
        val item = details.productDetailsList.orEmpty().firstOrNull() ?: return state("offer_unavailable")
        val token = if (base == null) item.oneTimePurchaseOfferDetails?.offerToken else
            item.subscriptionOfferDetails?.firstOrNull { it.basePlanId == base && it.offerId == offer }?.offerToken
                ?: return state("offer_unavailable")
        val params = BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(item)
        token?.let(params::setOfferToken)
        val flow = BillingFlowParams.newBuilder().setProductDetailsParamsList(listOf(params.build()))
            .setObfuscatedAccountId(context["appAccountToken"] as String)
        val replacement = context["replacement"] as? Map<*, *>
        val oldToken = replacement?.get("oldPurchaseToken") as? String
        if (oldToken != null) {
            val mode = when (replacement["replacementMode"]) {
                "CHARGE_PRORATED_PRICE" -> CHARGE_PRORATED_PRICE
                "DEFERRED" -> DEFERRED
                else -> error("Unknown Play replacement mode")
            }
            flow.setSubscriptionUpdateParams(SubscriptionUpdateParams.newBuilder()
                .setOldPurchaseToken(oldToken).setSubscriptionReplacementMode(mode).build())
        }
        check(purchase == null)
        val result = CompletableDeferred<Pair<BillingResult, List<Purchase>?>>()
        purchase = result
        try {
            val launch = client.launchBillingFlow(requireNotNull(activity), flow.build())
            if (launch.responseCode == ITEM_UNAVAILABLE && offer != null) return state("offer_unavailable")
            launch.check()
            val (response, items) = result.await()
            if (response.responseCode == USER_CANCELED) return state("cancelled")
            response.check()
            val owned = items.orEmpty().firstOrNull { id in it.products && it.purchaseToken != oldToken }
            if (owned == null && replacement?.get("replacementMode") == "DEFERRED") return state("pending")
            return if (requireNotNull(owned).purchaseState == Purchase.PurchaseState.PURCHASED) transaction(owned) else state("pending")
        } finally { purchase = null }
    }

    private suspend fun owned() = listOf(SUBS, INAPP).flatMap { type ->
        val result = connected().queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(type).build())
        result.billingResult.check()
        result.purchasesList.filter { it.purchaseState == Purchase.PurchaseState.PURCHASED }.map(::transaction)
    }
    private fun BillingResult.check() = check(responseCode == OK)
    private fun state(result: String) = mapOf("result" to result)
    private fun transaction(item: Purchase) = state("purchased") + mapOf(
        "finishToken" to if (item.isAcknowledged) "" else item.purchaseToken,
        "evidence" to mapOf("provider" to "google", "purchaseToken" to item.purchaseToken))
}
