import Foundation
import SystemExtensions

/// Activates or removes the bundled camera extension.
final class ExtensionInstaller: NSObject, OSSystemExtensionRequestDelegate {
    enum State: Equatable {
        case checking
        case needsApproval
        case installed
        case needsRestart
        case wrongFolder   // macOS only installs extensions from apps in /Applications
        case failed(String)
    }

    var onState: ((State) -> Void)?

    private var extensionIdentifier: String {
        Bundle.main.bundleIdentifier! + ".Extension"
    }

    func activate() {
        onState?(.checking)
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: extensionIdentifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func deactivate() {
        onState?(.checking)
        let request = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: extensionIdentifier, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        onState?(.needsApproval)
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        switch result {
        case .completed: onState?(.installed)
        case .willCompleteAfterReboot: onState?(.needsRestart)
        @unknown default: onState?(.installed)
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let code = (error as? OSSystemExtensionError)?.code
        onState?(code == .unsupportedParentBundleLocation ? .wrongFolder : .failed(error.localizedDescription))
    }
}
