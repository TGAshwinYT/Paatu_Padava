import Flutter
import UIKit
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var poTokenBridge: ApplePoTokenBridge?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "com.tamilgaming.paatupadava/potoken",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    let bridge = ApplePoTokenBridge()
    poTokenBridge = bridge
    channel.setMethodCallHandler { call, result in
      bridge.handleMethodCall(call, result: result)
    }

    let batteryChannel = FlutterMethodChannel(
      name: "com.tamilgaming.paatupadava/battery",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    batteryChannel.setMethodCallHandler { call, result in
      if call.method == "setKeepScreenOn" {
        let args = call.arguments as? [String: Any]
        let enabled = args?["enabled"] as? Bool ?? false
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = enabled
        }
        result(true)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }
}

private final class ApplePoTokenBridge: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
  private var webView: WKWebView?
  private var pendingResult: FlutterResult?
  private var timeoutWorkItem: DispatchWorkItem?

  func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "generatePoToken" else {
      result(FlutterMethodNotImplemented)
      return
    }
    let args = call.arguments as? [String: Any]
    let rawId = args?["videoId"] as? String ?? ""
    let videoId = rawId.count == 11 ? rawId : "dQw4w9WgXcQ"
    generatePoToken(videoId: videoId, result: result)
  }

  private func generatePoToken(videoId: String, result: @escaping FlutterResult) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        result(nil)
        return
      }
      self.finish(with: nil)
      self.pendingResult = result

      let config = WKWebViewConfiguration()
      config.mediaTypesRequiringUserActionForPlayback = [.all]
      let contentController = WKUserContentController()
      contentController.add(self, name: "paatuPot")
      contentController.addUserScript(
        WKUserScript(source: Self.hookScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
      )
      config.userContentController = contentController

      let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 180), configuration: config)
      wv.navigationDelegate = self
      self.webView = wv

      let timeout = DispatchWorkItem { [weak self] in
        self?.finish(with: nil)
      }
      self.timeoutWorkItem = timeout
      DispatchQueue.main.asyncAfter(deadline: .now() + 11.0, execute: timeout)

      if let url = URL(string: "https://www.youtube.com/embed/\(videoId)?autoplay=0&controls=0") {
        wv.load(URLRequest(url: url))
      } else {
        self.finish(with: nil)
      }
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak webView] in
      webView?.evaluateJavaScript(
        "(function(){var b=document.querySelector('.ytp-large-play-button');if(b)b.click();})();",
        completionHandler: nil
      )
    }
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard message.name == "paatuPot",
          let dict = message.body as? [String: Any],
          let bodyJson = dict["body"] as? String,
          let data = bodyJson.data(using: .utf8),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let sid = json["serviceIntegrityDimensions"] as? [String: Any],
          let poToken = sid["poToken"] as? String,
          !poToken.isEmpty else {
      return
    }
    let client = (json["context"] as? [String: Any])?["client"] as? [String: Any]
    let visitorData = (client?["visitorData"] as? String) ?? (dict["visitor"] as? String) ?? ""
    finish(with: ["poToken": poToken, "visitorData": visitorData])
  }

  private func finish(with payload: [String: String]?) {
    timeoutWorkItem?.cancel()
    timeoutWorkItem = nil
    if let cb = pendingResult {
      pendingResult = nil
      cb(payload)
    }
    if let wv = webView {
      wv.stopLoading()
      wv.configuration.userContentController.removeScriptMessageHandler(forName: "paatuPot")
      webView = nil
    }
  }

  private static let hookScript = """
    (function() {
      if (window.__paatuPotHooked) return;
      window.__paatuPotHooked = true;
      function getVisitor() {
        try { return (window.ytcfg && window.ytcfg.get && window.ytcfg.get('VISITOR_DATA')) || ''; } catch (e) { return ''; }
      }
      function inspectBody(body) {
        if (typeof body === 'string' && body.indexOf('poToken') !== -1) {
          try { window.webkit.messageHandlers.paatuPot.postMessage({ body: body, visitor: getVisitor() }); } catch (e) {}
        }
      }
      var origFetch = window.fetch;
      if (origFetch) {
        window.fetch = function(input, init) {
          try { if (init && init.body) inspectBody(init.body); } catch (e) {}
          return origFetch.apply(this, arguments);
        };
      }
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.send = function(body) {
        try { inspectBody(body); } catch (e) {}
        return origSend.apply(this, arguments);
      };
      setInterval(function() {
        try {
          var vids = document.querySelectorAll('video,audio');
          for (var i = 0; i < vids.length; i++) { vids[i].muted = true; vids[i].volume = 0; }
        } catch (e) {}
      }, 250);
    })();
  """
}
