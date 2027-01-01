/* 노트픽 앱(안드로이드·아이폰)의 WebView 안에만 심는 작은 다리.
   웹 코드는 그대로 두고, WebView 에 없는 몇 가지를 앱에 잇는다.
   - 내려받기: <a download> 로 blob:·data: 파일을 저장할 때 → 앱이 파일로 저장한다
     (안드로이드: Downloads/NotePic, 아이폰: 공유·'파일에 저장' 창)
   - 공유: navigator.share → 휴대폰 공유 창 (글·주소, 파일 하나)
   - 녹음 중 화면 켜 둠: navigator.wakeLock
   - 목소리 읽기: speechSynthesis 가 없는 WebView 에는 빈 껍데기를 둔다(웹이 "목소리가 없어요"로 안내하게)
   앱과는 JSON 글자로 주고받고, 보낸 부탁마다 번호(id)로 window.__notePicNativeReply(id, ok, why) 를 한 번 돌려받는다. */
(function () {
  "use strict";
  if (window.__notePicShell) return;
  window.__notePicShell = true;

  // ---------------------------------------------------------------- 앱과 주고받기
  function channel() {
    var wm = window.NotePicShell;
    if (wm && typeof wm.postMessage === "function") return function (s) { wm.postMessage(s); };
    var legacy = window.NotePicAndroid;
    if (legacy && typeof legacy.post === "function") return function (s) { legacy.post(s); };
    var h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.NotePicShell;
    if (h) return function (s) { h.postMessage(s); };
    return null;
  }

  var seq = 0, wait = {};
  function call(op, data) {
    return new Promise(function (resolve, reject) {
      var ch = channel();
      if (!ch) { reject(new Error("no-shell")); return; }
      var id = ++seq;
      wait[id] = { resolve: resolve, reject: reject };
      var m = { id: id, op: op };
      if (data) for (var k in data) if (Object.prototype.hasOwnProperty.call(data, k)) m[k] = data[k];
      try { ch(JSON.stringify(m)); } catch (e) { delete wait[id]; reject(e); }
    });
  }
  window.__notePicNativeReply = function (id, ok, why) {
    var w = wait[id];
    if (!w) return;
    delete wait[id];
    if (ok) { w.resolve(true); return; }
    var e = new Error(why || "fail");
    if (why === "cancel") e.name = "AbortError";
    w.reject(e);
  };

  // ---------------------------------------------------------------- 파일 보내기(조각내어)
  // 큰 원음도 한 번에 넘기지 않고 384KB 씩, 앱이 받았다고 답한 뒤 다음 조각을 보낸다.
  var CHUNK = 384 * 1024;
  var chain = Promise.resolve();
  function queue(fn) {
    var run = chain.then(fn);
    chain = run.then(function () {}, function () {});
    return run;
  }
  function readB64(blob) {
    return new Promise(function (resolve, reject) {
      var r = new FileReader();
      r.onload = function () { var s = String(r.result || ""), i = s.indexOf(","); resolve(i >= 0 ? s.slice(i + 1) : ""); };
      r.onerror = function () { reject(r.error || new Error("read")); };
      r.readAsDataURL(blob);
    });
  }
  function stamp() {
    var d = new Date(), p = function (n) { return (n < 10 ? "0" : "") + n; };
    return d.getFullYear() + p(d.getMonth() + 1) + p(d.getDate()) + "-" + p(d.getHours()) + p(d.getMinutes());
  }
  function cleanName(name, mime) {
    var n = String(name || "").replace(/[\\/:*?"<>|]/g, " ").replace(/\s+/g, " ").trim().slice(0, 180);
    if (!n) n = "노트픽 " + stamp() + (extOf(String(mime || "").split(";")[0].trim().toLowerCase()) || "");
    return n;
  }
  function transfer(mode, blob, name) {
    var mime = String(blob.type || "").split(";")[0].trim().slice(0, 100) || "application/octet-stream";
    return queue(async function () {
      await call("begin", { mode: mode, name: cleanName(name, mime), mime: mime, size: blob.size });
      for (var off = 0; off < blob.size; off += CHUNK) {
        var b64 = await readB64(blob.slice(off, Math.min(off + CHUNK, blob.size)));
        await call("chunk", { b64: b64 });
      }
      return call("end", {});
    });
  }

  // ---------------------------------------------------------------- 내려받기 (blob: · data:)
  function extOf(mime) {
    return {
      "application/vnd.openxmlformats-officedocument.wordprocessingml.document": ".docx",
      "application/msword": ".doc",
      "application/zip": ".zip",
      "text/markdown": ".md",
      "text/plain": ".txt",
      "text/csv": ".csv",
      "text/calendar": ".ics",
      "application/json": ".json",
      "application/pdf": ".pdf",
      "image/png": ".png",
      "image/jpeg": ".jpg",
      "audio/webm": ".webm",
      "audio/mp4": ".m4a",
      "audio/mpeg": ".mp3",
      "audio/wav": ".wav",
      "audio/x-wav": ".wav",
      "audio/ogg": ".ogg"
    }[mime] || "";
  }

  // 웹이 URL.createObjectURL 로 만든 blob: 주소 → Blob 을 기억해 둔다(fetch 없이 바로 꺼내려고)
  var blobs = new Map();
  var createURL = URL.createObjectURL, revokeURL = URL.revokeObjectURL;
  URL.createObjectURL = function (o) {
    var u = createURL.call(URL, o);
    try { if (o && typeof o.size === "number") blobs.set(u, o); } catch (e) {}
    return u;
  };
  URL.revokeObjectURL = function (u) {
    try { blobs.delete(u); } catch (e) {}
    return revokeURL.call(URL, u);
  };

  function dataBlob(href) {
    var i = href.indexOf(",");
    if (i < 0) return null;
    var head = href.slice(5, i), body = href.slice(i + 1), mime = (head.split(";")[0] || "application/octet-stream").trim();
    try {
      if (/;base64/i.test(head)) {
        var bin = atob(body), n = bin.length, a = new Uint8Array(n);
        for (var k = 0; k < n; k++) a[k] = bin.charCodeAt(k);
        return new Blob([a], { type: mime });
      }
      return new Blob([decodeURIComponent(body)], { type: mime });
    } catch (e) { return null; }
  }

  function blobFor(href) {
    if (blobs.has(href)) return Promise.resolve(blobs.get(href));
    if (href.indexOf("data:") === 0) return Promise.resolve(dataBlob(href));
    return fetch(href).then(function (r) { return r.blob(); });
  }

  function save(href, name) {
    return blobFor(href).then(function (blob) {
      if (!blob) throw new Error("read");
      return transfer("save", blob, name);
    });
  }

  function grab(a) {
    if (!a || !a.getAttribute) return false;
    var href = a.getAttribute("href") || "";
    if (href.indexOf("blob:") !== 0 && href.indexOf("data:") !== 0) return false;
    save(href, a.getAttribute("download") || "").catch(function () {});
    return true;
  }

  // 웹의 내보내기는 <a download> 를 만들어 a.click() 을 부른다. WebView 는 blob: 내려받기를 못 하므로 여기서 앱으로 넘긴다.
  var click = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function () {
    if (this.hasAttribute && this.hasAttribute("download") && grab(this)) return;
    return click.apply(this, arguments);
  };
  document.addEventListener("click", function (e) {
    var t = e.target, a = t && t.closest ? t.closest("a[download]") : null;
    if (a && grab(a)) { e.preventDefault(); e.stopPropagation(); }
  }, true);

  // WebView 의 DownloadListener 가 blob: 주소를 넘겼을 때
  window.__notePicSaveUrl = function (href, name) { return save(href, name).catch(function () {}); };

  // ---------------------------------------------------------------- 공유 (navigator.share)
  function share(data) {
    return new Promise(function (resolve, reject) {
      if (!data || typeof data !== "object") { reject(new TypeError("share data")); return; }
      var files = data.files ? Array.prototype.slice.call(data.files) : [];
      var title = String(data.title || "").slice(0, 300);
      var text = String(data.text || "").slice(0, 2000);
      var url = String(data.url || "").slice(0, 8000);
      if (files.length > 1) { reject(new TypeError("한 번에 하나만 보낼 수 있어요")); return; }
      if (files.length === 1) {
        var f = files[0];
        transfer("share", f, (f && f.name) || "").then(function () { resolve(); }, reject);
        return;
      }
      if (!title && !text && !url) { reject(new TypeError("share data")); return; }
      call("share", { title: title, text: text, url: url }).then(function () { resolve(); }, reject);
    });
  }
  function canShare(data) {
    if (!data || typeof data !== "object") return false;
    var f = data.files || [];
    return f.length <= 1;
  }
  try { Object.defineProperty(navigator, "share", { configurable: true, writable: true, value: share }); } catch (e) {}
  try { Object.defineProperty(navigator, "canShare", { configurable: true, writable: true, value: canShare }); } catch (e) {}

  // ---------------------------------------------------------------- 녹음 중 화면 켜 둠 (navigator.wakeLock)
  var awake = false;
  var lock = {
    request: function (type) {
      if (type !== "screen") return Promise.reject(new DOMException("unsupported", "NotSupportedError"));
      if (!awake) { awake = true; call("awake", { on: true }).catch(function () {}); }
      var sentinel = {
        released: false,
        release: function () {
          if (sentinel.released) return Promise.resolve();
          sentinel.released = true;
          awake = false;
          return call("awake", { on: false }).then(function () {}, function () {});
        },
        addEventListener: function () {},
        removeEventListener: function () {},
        onrelease: null
      };
      return Promise.resolve(sentinel);
    }
  };
  try { Object.defineProperty(navigator, "wakeLock", { configurable: true, value: lock }); } catch (e) {}

  // ---------------------------------------------------------------- 목소리 읽기
  // 안드로이드 WebView 에는 speechSynthesis 가 없다. 웹이 "이 기기에 읽어 줄 목소리가 없어요"로 안내하도록 빈 껍데기를 둔다.
  try {
    if (!window.speechSynthesis) {
      var none = {
        speaking: false, pending: false, paused: false,
        getVoices: function () { return []; },
        speak: function () {}, cancel: function () {}, pause: function () {}, resume: function () {},
        addEventListener: function () {}, removeEventListener: function () {}
      };
      Object.defineProperty(window, "speechSynthesis", { configurable: true, value: none });
    }
    if (typeof window.SpeechSynthesisUtterance === "undefined") {
      window.SpeechSynthesisUtterance = function (t) { this.text = t; };
    }
  } catch (e) {}
})();
