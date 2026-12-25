import Foundation
import SafariServices

/// Passes messages from the Safari extension on to the app, for when Safari does not let it reach the app itself.
final class SafariHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let message = (context.inputItems.first as? NSExtensionItem)?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        func answer(_ fields: [String: Any]) {
            let item = NSExtensionItem()
            item.userInfo = [SFExtensionMessageKey: fields]
            context.completeRequest(returningItems: [item])
        }
        guard let path = message?["path"] as? String, path.hasPrefix("/"), let url = URL(string: "http://127.0.0.1:47813" + path) else { return answer(["error": "bad message"]) }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("null", forHTTPHeaderField: "Origin")
        request.setValue(message?["seq"] as? String ?? "0", forHTTPHeaderField: "X-Seq")
        request.httpBody = (message?["body"] as? String).flatMap { Data(base64Encoded: $0) }
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { return answer(["error": error.localizedDescription]) }
            answer(["status": (response as? HTTPURLResponse)?.statusCode ?? 0, "text": String(decoding: data ?? Data(), as: UTF8.self)])
        }.resume()
    }
}
