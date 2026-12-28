import UIKit
import WebKit

final class WebViewBenchViewController: UIViewController, WKScriptMessageHandler {
    private var webView: WKWebView!

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "WKWebView Bench"
        view.backgroundColor = .systemBackground
        BenchOracle.shared.markVisited("webview_root")

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "bench")
        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        webView.loadHTMLString(Self.localHTML, baseURL: nil)
    }

    deinit {
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "bench")
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let state = message.body as? String {
            BenchOracle.shared.markVisited("webview_\(state)")
        }
    }

    private static let localHTML = """
    <!doctype html>
    <html>
    <head>
      <meta name="viewport" content="width=device-width, initial-scale=1.0, user-scalable=no">
      <style>
        body { font-family: -apple-system, sans-serif; margin: 0; padding: 20px; background: #f4f6fb; color: #1b2430; }
        .card { background: #fff; border-radius: 14px; padding: 18px; margin-bottom: 16px; box-shadow: 0 2px 10px rgba(0,0,0,0.06); }
        .cta { display: block; background: #1d4ed8; color: #fff; text-align: center; padding: 16px; border-radius: 12px; font-weight: 700; font-size: 18px; margin-top: 12px; }
        canvas { width: 100%; height: 96px; border-radius: 12px; display: block; margin-top: 12px; }
      </style>
    </head>
    <body>
      <div class="card">
        <h2 id="title">Local Offline WebView</h2>
        <p id="status">Zero external network. Includes low-AX div &amp; canvas controls.</p>
        <div class="cta" aria-hidden="true" onclick="openArticle()">Web Explore</div>
        <canvas id="c" width="320" height="96" aria-hidden="true"></canvas>
      </div>
      <script>
        var page = 'root';
        function drawCanvas() {
          var c = document.getElementById('c');
          var ctx = c.getContext('2d');
          ctx.fillStyle = page === 'canvas' ? '#047857' : '#7c3aed';
          ctx.fillRect(0, 0, c.width, c.height);
          ctx.fillStyle = '#ffffff';
          ctx.font = 'bold 22px -apple-system';
          ctx.textAlign = 'center';
          ctx.textBaseline = 'middle';
          ctx.fillText(page === 'canvas' ? 'Canvas Unlocked' : 'Canvas Article', c.width / 2, c.height / 2);
        }
        drawCanvas();
        document.getElementById('c').addEventListener('click', function() {
          page = 'canvas';
          document.getElementById('status').innerText = 'Canvas DOM target tapped.';
          drawCanvas();
          if (window.webkit && window.webkit.messageHandlers.bench) {
            window.webkit.messageHandlers.bench.postMessage('canvas_article');
          }
        });
        function openArticle() {
          page = 'article';
          document.getElementById('title').innerText = 'Web Article Detail';
          document.getElementById('status').innerText = 'Reached via low-AX DOM CTA.';
          if (window.webkit && window.webkit.messageHandlers.bench) {
            window.webkit.messageHandlers.bench.postMessage('article');
          }
        }
      </script>
    </body>
    </html>
    """
}
