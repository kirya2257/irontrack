import UIKit
import WebKit

/// In-app popup for `window.open(...)` / `target="_blank"` flows that must keep
/// `window.opener` alive (Telegram Login Widget, VK ID and other sign-in popups).
final class PopupViewController: UIViewController {
    let webView: WKWebView

    /// Background of the popup chrome, matched to the app's current theme.
    var backgroundColor: UIColor = SitePolicy.darkBackground

    /// Called when the page closes the popup itself (`window.close()`).
    var onClose: (() -> Void)?
    /// Called once the popup has actually been dismissed (button, swipe down or `window.close()`).
    var onClosed: (() -> Void)?
    /// Called for links that must leave the app.
    var onOpenExternal: ((URL) -> Void)?

    private let bootLoader = BootLoaderView(frame: .zero)

    init(configuration: WKWebViewConfiguration) {
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        title = "Вход"
        view.backgroundColor = backgroundColor
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "Закрыть",
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )

        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        bootLoader.translatesAutoresizingMaskIntoConstraints = false
        bootLoader.applyBackground(backgroundColor)
        view.addSubview(bootLoader)
        bootLoader.show(animated: false)

        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            bootLoader.leadingAnchor.constraint(equalTo: webView.leadingAnchor),
            bootLoader.trailingAnchor.constraint(equalTo: webView.trailingAnchor),
            bootLoader.topAnchor.constraint(equalTo: webView.topAnchor),
            bootLoader.bottomAnchor.constraint(equalTo: webView.bottomAnchor),
        ])
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed
            || (navigationController?.isBeingDismissed ?? false)
            || navigationController?.presentingViewController == nil {
            onClosed?()
        }
    }

    @objc private func closeTapped() {
        onClose?()
    }
}

// MARK: - WKNavigationDelegate / WKUIDelegate

extension PopupViewController: WKNavigationDelegate, WKUIDelegate {

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        bootLoader.show(animated: false)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        bootLoader.hide(animated: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        bootLoader.hide(animated: false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        bootLoader.hide(animated: false)
    }

    /// `window.close()` from the sign-in callback page.
    func webViewDidClose(_ webView: WKWebView) {
        onClose?()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""

        if SitePolicy.isPassThroughScheme(scheme) {
            decisionHandler(.allow)
            return
        }

        // Frames inside the sign-in page (widgets, captcha) are left alone.
        if let targetFrame = navigationAction.targetFrame, !targetFrame.isMainFrame {
            decisionHandler(.allow)
            return
        }

        if scheme == "http" || scheme == "https" {
            if SitePolicy.isInternal(url) {
                decisionHandler(.allow)
            } else {
                onOpenExternal?(url)
                decisionHandler(.cancel)
            }
        } else {
            onOpenExternal?(url)
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        if SitePolicy.isPassThroughScheme(scheme) || SitePolicy.isInternal(url) {
            webView.load(navigationAction.request)
        } else {
            onOpenExternal?(url)
        }
        return nil
    }
}
