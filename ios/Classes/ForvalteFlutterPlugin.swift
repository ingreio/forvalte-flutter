import Flutter
import StoreKit
import UIKit

public final class ForvalteFlutterPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "io.ingreio.forvalte/billing", binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(ForvalteFlutterPlugin(), channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        Task { @MainActor in
            do { result(try await dispatch(call)) }
            catch { result(FlutterError(code: "store_error", message: nil, details: nil)) }
        }
    }

    @MainActor private func dispatch(_ call: FlutterMethodCall) async throws -> Any? {
        let unavailable = CocoaError(.featureUnsupported)
        switch call.method {
        case "purchase":
            guard let args = call.arguments as? [String: Any], let id = args["productId"] as? String,
                  let account = args["appAccountToken"] as? String, let token = UUID(uuidString: account),
                  let product = try await Product.products(for: [id]).first else { throw unavailable }
            switch try await product.purchase(options: [.appAccountToken(token)]) {
            case .success(let tx): return transaction(tx) ?? ["result": "store_error"]
            case .userCancelled: return ["result": "cancelled"]
            case .pending: return ["result": "pending"]
            @unknown default: throw unavailable
            }
        case "restore":
            if call.arguments as? Bool == true { try await AppStore.sync() }
            var owned: [String: [String: Any]] = [:]
            for sequence in [Transaction.unfinished, Transaction.currentEntitlements] {
                for await result in sequence {
                    if let tx = transaction(result), let id = tx["finishToken"] as? String { owned[id] = tx }
                }
            }
            return Array(owned.values)
        case "finish":
            for await case let .verified(tx) in Transaction.unfinished where String(tx.id) == call.arguments as? String {
                await tx.finish()
                break
            }
        case "manageSubscriptions":
            guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            else { throw unavailable }
            try await AppStore.showManageSubscriptions(in: scene)
        default: return FlutterMethodNotImplemented
        }
        return nil
    }

    private func transaction(_ result: VerificationResult<Transaction>) -> [String: Any]? {
        guard case .verified(let tx) = result else { return nil }
        return ["result": "purchased", "finishToken": String(tx.id),
                "evidence": ["provider": "apple", "signedTransaction": result.jwsRepresentation]]
    }
}
