import SafariServices
import AppKit
import Foundation

/// Bundled Safari Web Extension native handler (`com.prismdrop.app`).
///
/// Forwards messages from Safari's `browser.runtime.sendNativeMessage("com.prismdrop.app", msg)`
/// to the running PrismDrop macOS app over loopback HTTP (`http://127.0.0.1:47821/ipc`),
/// which works reliably inside Safari's App Sandbox with `com.apple.security.network.client`.
/// If PrismDrop is not running on a `grab` or `magnet` intent, launches `/Applications/PrismDrop.app`
/// and retries automatically.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    private let endpoint = URL(string: "http://127.0.0.1:47821/ipc")!

    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let messageObj = item?.userInfo?[SFExtensionMessageKey]

        let response = NSExtensionItem()
        guard let messageObj,
              JSONSerialization.isValidJSONObject(messageObj),
              let payload = try? JSONSerialization.data(withJSONObject: messageObj) else {
            response.userInfo = [SFExtensionMessageKey: ["ok": false, "error": "Invalid message"]]
            context.completeRequest(returningItems: [response])
            return
        }

        if let replyJSON = postToApp(payload) {
            response.userInfo = [SFExtensionMessageKey: replyJSON]
        } else if let dict = messageObj as? [String: Any],
                  let t = dict["type"] as? String, (t == "grab" || t == "magnet") {
            launchHostApp()
            var delivered: Any? = nil
            for _ in 0..<24 {
                usleep(250_000)
                if let replyJSON = postToApp(payload) {
                    delivered = replyJSON
                    break
                }
            }
            response.userInfo = [SFExtensionMessageKey: delivered ?? ["ok": false, "error": "Could not launch PrismDrop"]]
        } else {
            response.userInfo = [SFExtensionMessageKey: ["ok": false, "error": "PrismDrop app is not running"]]
        }
        context.completeRequest(returningItems: [response])
    }

    private func postToApp(_ payload: Data) -> Any? {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 2.0

        let sem = DispatchSemaphore(value: 0)
        var result: Any?
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let http = resp as? HTTPURLResponse, http.statusCode == 200, let data {
                result = try? JSONSerialization.jsonObject(with: data)
            }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 2.5)
        return result
    }

    private func launchHostApp() {
        let appURL = URL(fileURLWithPath: "/Applications/PrismDrop.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
    }
}
