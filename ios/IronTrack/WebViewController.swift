import UIKit
import WebKit

/// Full-screen WKWebView shell around https://irontrack-bq1.pages.dev
/// Handles sign-in popups, native share sheet for exported files,
/// pull-to-refresh, an offline screen and status-bar/theme syncing.
final class WebViewController: UIViewController {

    // MARK: Dependencies & state

    private var webView: WKWebView!
    private let bootLoader = BootLoaderView(frame: .zero)
    private let errorOverlay = ErrorOverlayView(frame: .zero)
    private let refreshControl = UIRefreshControl()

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
        configureBootLoader()
        configureErrorOverlay()

        lastRequestedURL = SitePolicy.startURL
        loadBundledApp()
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
    }

    private func configureBootLoader() {
        bootLoader.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bootLoader)

        NSLayoutConstraint.activate([
            bootLoader.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bootLoader.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bootLoader.topAnchor.constraint(equalTo: view.topAnchor),
            bootLoader.bottomAnchor.constraint(equalTo: view.bottomAnchor),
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

    /// Loads the journal bundled inside the app: the start is instant and does not
    /// depend on the network. The document keeps the https origin of the site, so the
    /// journal already stored in the web view and the relative `/api/...` sync calls
    /// stay exactly the same as with the hosted version.
    private func loadBundledApp() {
        lastRequestedURL = SitePolicy.startURL
        errorOverlay.hide(animated: false)
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8),
              !html.isEmpty
        else {
            // No bundled copy (should not happen): fall back to the hosted site.
            bootLoader.show(animated: false)
            webView.load(URLRequest(url: SitePolicy.startURL))
            return
        }
        bootLoader.show(animated: false)
        webView.loadHTMLString(html, baseURL: SitePolicy.startURL)
    }

    private func load(_ url: URL) {
        lastRequestedURL = url
        errorOverlay.hide(animated: false)
        bootLoader.show(animated: false)
        webView.load(URLRequest(url: url))
    }

    @objc private func handleRefresh() {
        loadBundledApp()
    }

    private func retryAfterFailure() {
        let target = lastFailedURL ?? SitePolicy.startURL
        errorOverlay.hide(animated: false)
        if target == SitePolicy.startURL {
            loadBundledApp()
        } else {
            load(target)
        }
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
        bootLoader.applyBackground(color)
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
        bootLoader.show(animated: false)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        lastFailedURL = nil
        // The page is rendering now: hand over from the native loader to the in-app splash.
        bootLoader.hide(animated: true)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        bootLoader.hide(animated: true)
        refreshControl.endRefreshing()
        errorOverlay.hide(animated: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        bootLoader.hide(animated: false)
        refreshControl.endRefreshing()
        presentLoadError(for: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        bootLoader.hide(animated: false)
        refreshControl.endRefreshing()
        presentLoadError(for: error)
    }

    /// iOS sometimes kills the web content process under memory pressure; reloading
    /// the bundled journal brings IronTrack back instead of leaving a blank screen.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        refreshControl.endRefreshing()
        loadBundledApp()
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

// MARK: - BootLoaderView

/// Cyclic loading animation shown while a page is being prepared (replaces the old
/// thin progress strip): a gradient arc with a white dot circling around under the
/// IronTrack wordmark. It stops and disappears as soon as the page starts rendering;
/// with Reduce Motion it stays a static frame.
final class BootLoaderView: UIView {
    private let orbit = CALayer()
    private let titleLabel = UILabel()
    private let subLabel = UILabel()

    private static let side: CGFloat = 84
    private static let spinKey = "irontrack.boot.spin"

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

    /// Shows the loader and starts its loop (no loop for Reduce Motion users).
    func show(animated: Bool) {
        layer.removeAllAnimations()
        isHidden = false
        if animated && alpha < 1 {
            alpha = 0
            UIView.animate(withDuration: 0.2) { self.alpha = 1 }
        } else {
            alpha = 1
        }
        startLoop()
    }

    /// Stops the loop and fades the loader out.
    func hide(animated: Bool) {
        stopLoop()
        guard !isHidden else { return }
        if animated {
            UIView.animate(
                withDuration: 0.3,
                delay: 0,
                options: [.beginFromCurrentState, .allowUserInteraction],
                animations: { self.alpha = 0 },
                completion: { [weak self] _ in
                    guard let self = self else { return }
                    // If show() was called while the fade was running, alpha is no longer 0.
                    if self.alpha <= 0.01 { self.isHidden = true }
                }
            )
        } else {
            layer.removeAllAnimations()
            alpha = 0
            isHidden = true
        }
    }

    private func startLoop() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        guard orbit.animation(forKey: BootLoaderView.spinKey) == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0.0
        spin.toValue = Double.pi * 2.0
        spin.duration = 0.95
        spin.repeatCount = .infinity
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        spin.isRemovedOnCompletion = false
        orbit.add(spin, forKey: BootLoaderView.spinKey)
    }

    private func stopLoop() {
        orbit.removeAnimation(forKey: BootLoaderView.spinKey)
    }

    private func setUp() {
        backgroundColor = SitePolicy.darkBackground
        isUserInteractionEnabled = false

        let side = BootLoaderView.side
        let inset: CGFloat = 6
        let radius = (side - inset * 2) / 2
        let center = CGPoint(x: side / 2, y: side / 2)

        let orbitHost = UIView()
        orbitHost.translatesAutoresizingMaskIntoConstraints = false
        orbitHost.isUserInteractionEnabled = false
        addSubview(orbitHost)

        orbit.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        orbit.position = center
        orbit.transform = CATransform3DMakeRotation(-0.62, 0, 0, 1)
        orbitHost.layer.addSublayer(orbit)

        let ring = CAShapeLayer()
        ring.path = UIBezierPath(arcCenter: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: true).cgPath
        ring.fillColor = UIColor.clear.cgColor
        ring.strokeColor = UIColor(white: 1, alpha: 0.13).cgColor
        ring.lineWidth = 3
        orbit.addSublayer(ring)

        // Half-circle arc painted with the brand conic gradient (blue → violet → orange).
        let arcShape = CAShapeLayer()
        arcShape.path = UIBezierPath(arcCenter: center, radius: radius, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: true).cgPath
        arcShape.fillColor = UIColor.clear.cgColor
        arcShape.strokeColor = UIColor.black.cgColor
        arcShape.lineWidth = 4
        arcShape.lineCap = .round
        arcShape.frame = orbit.bounds

        let arc = CAGradientLayer()
        arc.type = .conic
        arc.frame = orbit.bounds
        arc.startPoint = CGPoint(x: 0.5, y: 0.5)
        arc.endPoint = CGPoint(x: 0.5, y: 0)
        arc.colors = [
            UIColor(red: 61.0 / 255.0, green: 123.0 / 255.0, blue: 255.0 / 255.0, alpha: 1).cgColor,
            UIColor(red: 122.0 / 255.0, green: 107.0 / 255.0, blue: 255.0 / 255.0, alpha: 1).cgColor,
            SitePolicy.hotColor.cgColor,
            UIColor(red: 61.0 / 255.0, green: 123.0 / 255.0, blue: 255.0 / 255.0, alpha: 1).cgColor,
        ]
        arc.locations = [0.0, 0.34, 0.67, 1.0]
        arc.mask = arcShape
        orbit.addSublayer(arc)

        // White dot at the end of the arc.
        let dot = CALayer()
        let dotSize: CGFloat = 9
        dot.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
        dot.cornerRadius = dotSize / 2
        dot.backgroundColor = UIColor.white.cgColor
        dot.position = CGPoint(x: center.x, y: center.y + radius)
        orbit.addSublayer(dot)

        titleLabel.text = "IronTrack"
        titleLabel.font = .systemFont(ofSize: 25, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        subLabel.attributedText = NSAttributedString(
            string: "ЖУРНАЛ СИЛЫ",
            attributes: [
                .font: UIFont.systemFont(ofSize: 10.5, weight: .bold),
                .foregroundColor: UIColor(white: 1, alpha: 0.46),
                .kern: 2.4,
            ]
        )
        subLabel.textAlignment = .center
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(subLabel)

        NSLayoutConstraint.activate([
            orbitHost.widthAnchor.constraint(equalToConstant: side),
            orbitHost.heightAnchor.constraint(equalToConstant: side),
            orbitHost.centerXAnchor.constraint(equalTo: centerXAnchor),
            orbitHost.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -38),

            titleLabel.topAnchor.constraint(equalTo: orbitHost.bottomAnchor, constant: 20),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 7),
            subLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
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
        configuration.baseForegroundColor = .white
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
