import UIKit
import WebKit

/// Full-screen WKWebView shell around https://irontrack-bq1.pages.dev
/// Handles sign-in popups, native share sheet for exported files,
/// pull-to-refresh, an offline screen and status-bar/theme syncing.
final class WebViewController: UIViewController {

    // MARK: Dependencies & state

    private var webView: WKWebView!
    private let progressBar = UIProgressView(progressViewStyle: .bar)
    private let errorOverlay = ErrorOverlayView(frame: .zero)
    private let refreshControl = UIRefreshControl()

    private var progressObservation: NSKeyValueObservation?
    private var popupController: PopupViewController?
    private var popupNavigation: UINavigationController?

    private var lastRequestedURL: URL = SitePolicy.startURL
    private var lastFailedURL: URL?
    private var isDarkTheme = true

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()

        overrideUserInterfaceStyle = .dark
        view.backgroundColor = SitePolicy.darkBackground
        configureWebView()
        configureProgressBar()
        configureErrorOverlay()

        lastRequestedURL = SitePolicy.startURL
        webView.load(URLRequest(url: SitePolicy.startURL))
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        isDarkTheme ? .lightContent : .darkContent
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        // WKWebView keeps its own cache; nothing else stays resident in this controller.
    }

    // MARK: Setup

    private func configureWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        let contentController = WKUserContentController()
        contentController.add(ScriptMessageProxy(target: self), name: "irontrackTheme")
        contentController.add(ScriptMessageProxy(target: self), name: "irontrackDownload")
        contentController.addUserScript(
            WKUserScript(
                source: WebViewController.bridgeScript,
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
        )
        configuration.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.bounces = true
        webView.scrollView.alwaysBounceVertical = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.keyboardDismissMode = .interactive
        webView.scrollView.refreshControl = refreshControl
        webView.underPageBackgroundColor = SitePolicy.darkBackground
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        view.addSubview(webView)

        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        self.webView = webView

        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
            let value = Float(webView.estimatedProgress)
            DispatchQueue.main.async {
                self?.progressBar.setProgress(value, animated: true)
            }
        }
    }

    private func configureProgressBar() {
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.progressTintColor = SitePolicy.accentColor
        progressBar.trackTintColor = .clear
        progressBar.alpha = 0
        progressBar.isUserInteractionEnabled = false
        view.addSubview(progressBar)

        NSLayoutConstraint.activate([
            progressBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            progressBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),
        ])
    }

    private func configureErrorOverlay() {
        errorOverlay.translatesAutoresizingMaskIntoConstraints = false
        errorOverlay.isHidden = true
        errorOverlay.alpha = 0
        errorOverlay.onRetry = { [weak self] in
            self?.retryAfterFailure()
        }
        view.addSubview(errorOverlay)

        NSLayoutConstraint.activate([
            errorOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            errorOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            errorOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            errorOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    // MARK: Loading helpers

    private func load(_ url: URL) {
        lastRequestedURL = url
        errorOverlay.hide(animated: false)
        webView.load(URLRequest(url: url))
    }

    private func setProgressVisible(_ visible: Bool) {
        progressBar.alpha = visible ? 1 : 0
        if !visible {
            progressBar.setProgress(0, animated: false)
        }
    }

    @objc private func handleRefresh() {
        if webView.url != nil {
            webView.reload()
        } else {
            load(SitePolicy.startURL)
        }
    }

    private func retryAfterFailure() {
        let target = lastFailedURL ?? SitePolicy.startURL
        errorOverlay.hide(animated: false)
        load(target)
    }

    /// Opens links that are not part of IronTrack in Safari or the matching app
    /// (Telegram `tg:` / `t.me` links, `mailto:` and so on).
    /// `UIApplication.open` does not require `canOpenURL` or `LSApplicationQueriesSchemes`.
    private func openExternally(_ url: URL) {
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    // MARK: Theme

    private func applyTheme(isDark: Bool) {
        isDarkTheme = isDark
        overrideUserInterfaceStyle = isDark ? .dark : .light
        let color = isDark ? SitePolicy.darkBackground : SitePolicy.lightBackground
        view.backgroundColor = color
        webView.underPageBackgroundColor = color
        errorOverlay.applyBackground(color)
        setNeedsStatusBarAppearanceUpdate()
    }

    // MARK: Exported files (share card, JSON / CSV export)

    private func saveAndShare(name: String, dataURL: String) {
        guard let comma = dataURL.firstIndex(of: ",") else { return }
        let encoded = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: encoded, options: [.ignoreUnknownCharacters]) else { return }

        var fileName = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_")
        if fileName.isEmpty { fileName = "irontrack-export" }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }

        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        guard presentedViewController == nil else { return }
        present(activity, animated: true)
    }

    // MARK: Error screen

    private func presentLoadError(for error: Error) {
        let nsError = error as NSError
        let code = URLError.Code(rawValue: nsError.code)
        let isURLError = nsError.domain == NSURLErrorDomain

        // Cancelled / replaced navigations (redirects, downloads, policy changes) are not failures.
        if isURLError && code == .cancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }

        lastFailedURL = lastRequestedURL

        let offlineCodes: [URLError.Code] = [
            .notConnectedToInternet,
            .networkConnectionLost,
            .timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .dnsLookupFailed,
            .internationalRoamingOff,
            .dataNotAllowed,
        ]
        let isOffline = isURLError && offlineCodes.contains(code)

        if isOffline {
            errorOverlay.show(
                title: "Нет подключения",
                message: "Проверьте подключение к интернету и попробуйте ещё раз.",
                animated: true
            )
        } else {
            errorOverlay.show(
                title: "Не удалось открыть страницу",
                message: "Попробуйте ещё раз. Если ошибка повторяется, проверьте соединение.",
                animated: true
            )
        }
    }

    // MARK: Popups (Telegram Login Widget, VK ID and other sign-in popups)

    private func presentPopup(_ popup: PopupViewController) {
        popup.onClose = { [weak self] in
            self?.dismissPopup(animated: true)
        }
        popup.onClosed = { [weak self, weak popup] in
            guard let self = self, let popup = popup, self.popupController === popup else { return }
            self.popupController = nil
            self.popupNavigation = nil
        }
        popup.onOpenExternal = { [weak self] url in
            self?.openExternally(url)
        }

        let navigation = UINavigationController(rootViewController: popup)
        navigation.modalPresentationStyle = .pageSheet
        navigation.overrideUserInterfaceStyle = isDarkTheme ? .dark : .light
        popup.backgroundColor = isDarkTheme ? SitePolicy.darkBackground : SitePolicy.lightBackground

        popupController = popup
        popupNavigation = navigation

        if let presented = presentedViewController {
            presented.dismiss(animated: false) { [weak self] in
                guard let self = self, self.popupController === popup else { return }
                self.present(navigation, animated: true)
            }
        } else {
            present(navigation, animated: true)
        }
    }

    private func dismissPopup(animated: Bool) {
        popupNavigation?.dismiss(animated: animated, completion: nil)
    }
}

// MARK: - Bridge script

extension WebViewController {

    /// Injected into the page: reports theme changes to native and routes
    /// `<a download>` clicks with blob:/data: URLs to the native share sheet.
    static let bridgeScript = """
    (function () {
      if (window.__irontrackNative) { return; }
      window.__irontrackNative = true;

      function postTheme() {
        try {
          var theme = document.documentElement.getAttribute('data-theme') || '';
          window.webkit.messageHandlers.irontrackTheme.postMessage(theme);
        } catch (e) {}
      }
      try {
        new MutationObserver(postTheme).observe(document.documentElement, {
          attributes: true,
          attributeFilter: ['data-theme']
        });
      } catch (e) {}
      postTheme();

      document.addEventListener('click', function (event) {
        var target = event.target;
        var a = target && target.closest ? target.closest('a[download]') : null;
        if (!a) { return; }
        var href = a.getAttribute('href') || '';
        if (!/^(blob:|data:)/.test(href)) { return; }
        event.preventDefault();
        event.stopPropagation();
        var name = a.getAttribute('download') || 'irontrack-export';
        fetch(href).then(function (r) { return r.blob(); }).then(function (blob) {
          var reader = new FileReader();
          reader.onload = function () {
            try {
              window.webkit.messageHandlers.irontrackDownload.postMessage({
                name: name,
                data: String(reader.result)
              });
            } catch (e) {}
          };
          reader.readAsDataURL(blob);
        }).catch(function () {});
      }, true);
    })();
    """
}

// MARK: - WKScriptMessageHandler

extension WebViewController: WKScriptMessageHandler {

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "irontrackTheme" {
            let theme = (message.body as? String) ?? ""
            let dark = theme != "light"
            if dark != isDarkTheme {
                applyTheme(isDark: dark)
            }
        } else if message.name == "irontrackDownload" {
            guard let body = message.body as? [String: Any],
                  let name = body["name"] as? String,
                  let dataURL = body["data"] as? String else { return }
            saveAndShare(name: name, dataURL: dataURL)
        }
    }
}

// MARK: - WKNavigationDelegate

extension WebViewController: WKNavigationDelegate {

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        progressBar.setProgress(0.05, animated: false)
        progressBar.alpha = 1
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        lastFailedURL = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        progressBar.setProgress(1, animated: false)
        setProgressVisible(false)
        refreshControl.endRefreshing()
        errorOverlay.hide(animated: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        setProgressVisible(false)
        refreshControl.endRefreshing()
        presentLoadError(for: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        setProgressVisible(false)
        refreshControl.endRefreshing()
        presentLoadError(for: error)
    }

    /// iOS sometimes kills the web content process under memory pressure; reloading
    /// brings IronTrack back instead of leaving a blank screen.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        setProgressVisible(false)
        refreshControl.endRefreshing()
        if webView.url != nil {
            webView.reload()
        } else {
            load(SitePolicy.startURL)
        }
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

        // Frames inside the page (login widgets, captcha) are left alone.
        if let targetFrame = navigationAction.targetFrame, !targetFrame.isMainFrame {
            decisionHandler(.allow)
            return
        }

        if scheme == "http" || scheme == "https" {
            if SitePolicy.isInternal(url) {
                lastRequestedURL = url
                decisionHandler(.allow)
            } else {
                openExternally(url)
                decisionHandler(.cancel)
            }
        } else {
            openExternally(url)
            decisionHandler(.cancel)
        }
    }
}

// MARK: - WKUIDelegate

extension WebViewController: WKUIDelegate {

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""

        // `target="_blank"` links in the app itself stay in the main web view;
        // everything else (Telegram, external links) opens in Safari / the matching app.
        if navigationAction.navigationType == .linkActivated, navigationAction.sourceFrame.isMainFrame {
            if scheme == "http" || scheme == "https", SitePolicy.isInternal(url) {
                load(url)
            } else {
                openExternally(url)
            }
            return nil
        }

        if scheme == "http" || scheme == "https" {
            guard SitePolicy.isInternal(url) else {
                openExternally(url)
                return nil
            }
        } else if !SitePolicy.isPassThroughScheme(scheme) {
            openExternally(url)
            return nil
        }

        // `window.open(...)` from sign-in widgets (Telegram Login, VK ID): a real child
        // WKWebView created from WebKit's configuration keeps `window.opener` alive,
        // so the widget can hand the signed-in user back to the page.
        let popup = PopupViewController(configuration: configuration)
        presentPopup(popup)
        return popup.webView
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "ОК", style: .default) { _ in completionHandler() })
        presentJavaScriptDialog(alert, fallback: completionHandler)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "ОК", style: .default) { _ in completionHandler(true) })
        presentJavaScriptDialog(alert, fallback: { completionHandler(false) })
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = defaultText
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "ОК", style: .default) { [weak alert] _ in
            completionHandler(alert?.textFields?.first?.text)
        })
        presentJavaScriptDialog(alert, fallback: { completionHandler(nil) })
    }

    private func presentJavaScriptDialog(_ alert: UIAlertController, fallback: @escaping () -> Void) {
        guard presentedViewController == nil else {
            fallback()
            return
        }
        present(alert, animated: true)
    }
}

// MARK: - ScriptMessageProxy

/// Breaks the retain cycle `WKUserContentController -> handler -> WebViewController`.
private final class ScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - ErrorOverlayView

/// Full-screen offline / load-failure screen with a retry button.
private final class ErrorOverlayView: UIView {
    var onRetry: (() -> Void)?

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let retryButton = UIButton(configuration: .filled())

    override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    func applyBackground(_ color: UIColor) {
        backgroundColor = color
    }

    func show(title: String, message: String, animated: Bool) {
        titleLabel.text = title
        messageLabel.text = message
        guard isHidden else { return }
        isHidden = false
        if animated {
            UIView.animate(withDuration: 0.2) { self.alpha = 1 }
        } else {
            alpha = 1
        }
    }

    func hide(animated: Bool) {
        guard !isHidden else { return }
        if animated {
            UIView.animate(
                withDuration: 0.2,
                animations: { self.alpha = 0 },
                completion: { _ in self.isHidden = true }
            )
        } else {
            alpha = 0
            isHidden = true
        }
    }

    private func setUp() {
        backgroundColor = SitePolicy.darkBackground

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = UIImage(systemName: "wifi.exclamationmark")
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 44, weight: .regular)
        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .scaleAspectFit

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        titleLabel.textColor = .label
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.font = .systemFont(ofSize: 15, weight: .regular)
        messageLabel.textColor = .secondaryLabel
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0

        retryButton.translatesAutoresizingMaskIntoConstraints = false
        var configuration = UIButton.Configuration.filled()
        configuration.title = "Повторить"
        configuration.baseBackgroundColor = SitePolicy.accentColor
        configuration.baseForegroundColor = UIColor(red: 3.0 / 255.0, green: 20.0 / 255.0, blue: 12.0 / 255.0, alpha: 1)
        configuration.cornerStyle = .large
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 28, bottom: 12, trailing: 28)
        retryButton.configuration = configuration
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel, messageLabel, retryButton])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(18, after: messageLabel)
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32),
            messageLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
        ])
    }

    @objc private func retryTapped() {
        onRetry?()
    }
}
