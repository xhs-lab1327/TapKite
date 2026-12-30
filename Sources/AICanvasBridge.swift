// AICanvasBridge.swift — 画布里的页面和卡片之间唯一的桥：注入的脚本 + 消息转发（收到以后放不放行见 AICanvasInbox）
import WebKit

extension AICanvasSandbox {
    /// 页面里唯一的桥 + 报错收集 + 删掉本机接口（页面世界、文档开始前、所有框架）
    static let bridgeScript = """
    (function () {
      'use strict';
      var mh = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.tapkite;
      if (!mh) return;
      var pm = mh.postMessage.bind(mh);
      function post(m) { try { pm(m); } catch (_) {} }
      function str(x) { try { return String(x); } catch (_) { return '?'; } }
      window.addEventListener('error', function (e) {
        if (!(e instanceof ErrorEvent)) return;
        post({ t: 'err', msg: str(e.message || 'Error'), line: e.lineno || 0 });
      }, true);
      window.addEventListener('unhandledrejection', function (e) {
        var r = e.reason;
        post({ t: 'err', msg: '未处理的 Promise 拒绝：' + str(r && r.message ? r.message : r), line: 0 });
      });
      var ce = console.error;
      console.error = function () {
        var a = []; for (var i = 0; i < arguments.length; i++) a.push(str(arguments[i]));
        post({ t: 'console', msg: a.join(' ') });
        try { return ce.apply(console, arguments); } catch (_) {}
      };
      document.addEventListener('securitypolicyviolation', function (e) {
        post({ t: 'csp', uri: str(e.blockedURI || ''), dir: str(e.effectiveDirective || e.violatedDirective || '') });
      });
      // 链接点了什么也不做（导航反正会被取消；不让 WebKit 在问导航策略之前先去连对方）
      function noLink(e) { var t = e.target; if (t && t.closest && t.closest('a[href], a[*|href], area[href]')) e.preventDefault(); }
      window.addEventListener('click', noLink, true);
      window.addEventListener('auxclick', noLink, true);
      var api = Object.freeze({ act: function (id) { post({ t: 'act', id: str(id) }); } });
      try { Object.defineProperty(window, 'tapkite', { value: api, enumerable: true }); } catch (_) {}
      function off(o, k) { try { Object.defineProperty(o, k, { get: function () { return undefined; }, set: function () {}, configurable: false }); } catch (_) {} }
      ['geolocation', 'mediaDevices', 'clipboard', 'credentials', 'share', 'canShare', 'bluetooth', 'usb', 'hid', 'serial', 'xr',
       'requestMIDIAccess', 'wakeLock', 'getUserMedia', 'webkitGetUserMedia', 'requestMediaKeySystemAccess'].forEach(function (k) { off(Navigator.prototype, k); off(navigator, k); });
      ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'RTCSessionDescription', 'Notification', 'speechSynthesis',
       'SpeechSynthesisUtterance', 'AudioContext', 'webkitAudioContext', 'OfflineAudioContext', 'PaymentRequest', 'ApplePaySession',
       'showOpenFilePicker', 'showSaveFilePicker'].forEach(function (k) { off(window, k); });
      try { window.open = function () { post({ t: 'nav', what: 'open' }); return null; }; } catch (_) {}
      try { window.print = function () {}; } catch (_) {}
      try {
        var ex = Document.prototype.execCommand;
        Document.prototype.execCommand = function (c) { return /^(copy|cut|paste)$/i.test(str(c)) ? false : ex.apply(this, arguments); };
      } catch (_) {}
    })();
    """
}

/// 脚本消息转发（WKUserContentController 强引用处理者，中间隔一层免得循环引用）
final class AICanvasMessageProxy: NSObject, WKScriptMessageHandler {
    weak var session: AICanvasSession?
    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        MainActor.assumeIsolated { session?.receive(m) }
    }
}
