import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What opens when "Screen to TV" is picked in another app's share sheet, such as Google Photos.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let label = UILabel(), spinner = UIActivityIndicatorView(style: .large)
    private lazy var button = UIButton(configuration: .filled(), primaryAction: UIAction(title: "Done") { [weak self] _ in
        self?.extensionContext?.completeRequest(returningItems: nil)
    })

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        label.font = .preferredFont(forTextStyle: .title3); label.numberOfLines = 0; label.textAlignment = .center
        button.isHidden = true; spinner.startAnimating()
        let stack = UIStackView(arrangedSubviews: [spinner, label, button])
        stack.axis = .vertical; stack.spacing = 20; stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                                     stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
                                     stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor)])
        Task { await receive() }
    }

    private func receive() async {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        do {
            let batch = try SharedPhotos.newBatch()
            var saved = 0
            for (i, provider) in providers.enumerated() {
                label.text = "Getting photo \(i + 1) of \(providers.count)…"
                if await copy(provider, to: batch, number: i) { saved += 1 }
            }
            guard saved > 0 else { return finish("No photos came through. Try sharing them again.") }
            try SharedPhotos.send(batch)
            finish("\(saved == 1 ? "1 photo is" : "\(saved) photos are") ready.\nOpen the Screen to TV app to show \(saved == 1 ? "it" : "them").")
            openApp()
        } catch { finish("Could not save the photos: \(error.localizedDescription)") }
    }

    /// Copies the file as it was handed over, without reading it into this extension's small memory.
    private func copy(_ provider: NSItemProvider, to batch: URL, number: Int) async -> Bool {
        guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { return false }
        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { file, _ in
                guard let file else { return done.resume(returning: false) }
                let ending = UTType(type)?.preferredFilenameExtension ?? file.pathExtension
                let place = batch.appendingPathComponent(String(format: "%04d.", number) + ending)
                done.resume(returning: (try? FileManager.default.copyItem(at: file, to: place)) != nil)
            }
        }
    }

    private func finish(_ text: String) {
        spinner.stopAnimating(); spinner.isHidden = true
        label.text = text; button.isHidden = false
    }

    /// iOS may not allow this from a share sheet; the text above says what to do if nothing happens.
    private func openApp() {
        guard let scheme = Bundle.main.object(forInfoDictionaryKey: "AppScheme") as? String, let url = URL(string: scheme + "://photos") else { return }
        var next: UIResponder? = self
        while let responder = next {
            if let app = responder as? UIApplication {
                app.open(url, options: [:]) { [weak self] opened in if opened { self?.extensionContext?.completeRequest(returningItems: nil) } }
                return
            }
            next = responder.next
        }
    }
}
