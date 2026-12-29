/*
 * SPDX-FileCopyrightText: 2026 Jolla Mobile Ltd
 * SPDX-License-Identifier: MPL-2.0
 */
(function (global) {
  "use strict";
  const Ci = Components.interfaces;
  const Cr = Components.results;
  const states = new WeakMap();
  const browsers = new Set();
  let observerInstalled = false;

  function webURI(uri) {
    return uri && (uri.schemeIs("http") || uri.schemeIs("https")) ? uri : null;
  }
  function sameOrigin(a, b) {
    try { Services.scriptSecurityManager.checkSameOriginURI(a, b, false, false); return true; }
    catch (_) { return false; }
  }
  function emit(browser, name, data) {
    browser.setAttribute("data-embedlite-event-name", name);
    browser.setAttribute("data-embedlite-event-data", JSON.stringify(data || {}));
    try { browser.dispatchEvent(new global.Event("EmbedLiteChromeContentMessage")); }
    finally {
      browser.removeAttribute("data-embedlite-event-name");
      browser.removeAttribute("data-embedlite-event-data");
    }
  }
  function requestOrigin(browser) {
    queueMicrotask(() => {
      if (states.has(browser)) emit(browser, "Sparse:NavigationPolicy", { uri: "" });
    });
  }
  function stateFor(browser) {
    let state = states.get(browser);
    if (state) return state;
    state = { browser, origin: null, ready: false, handshakeRequested: false,
      pending: [], committed: null, blocked: new WeakSet() };
    // This attribute belongs to the chrome element, not the web document.
    const saved = browser.getAttribute("data-embedlite-navigation-origin");
    if (saved) { try { state.origin = Services.io.newURI(saved); } catch (_) {} }
    const progress = {
      QueryInterface: ChromeUtils.generateQI(["nsIWebProgressListener", "nsISupportsWeakReference"]),
      onLocationChange(progress, _request, location, flags) {
        if (!progress.isTopLevel || (flags & (Ci.nsIWebProgressListener.LOCATION_CHANGE_ERROR_PAGE |
            Ci.nsIWebProgressListener.LOCATION_CHANGE_SAME_DOCUMENT))) return;
        state.committed = webURI(location);
        if (state.ready) pinOrigin(state, state.committed);
      },
      onStateChange() {}, onProgressChange() {}, onStatusChange() {},
      onSecurityChange() {}, onContentBlockingEvent() {},
    };
    state.progress = progress;
    states.set(browser, state);
    browsers.add(browser);
    browser.addProgressListener(progress, Ci.nsIWebProgress.NOTIFY_LOCATION);
    return state;
  }
  function channelBrowser(channel) {
    const element = channel.loadInfo?.browsingContext?.top?.embedderElement;
    return element && states.get(element) && element.ownerDocument === global.document
      ? element : null;
  }
  function pinOrigin(state, uri) {
    if (!uri || state.origin) return;
    state.origin = uri;
    state.browser.setAttribute("data-embedlite-navigation-origin", uri.spec);
    emit(state.browser, "Sparse:NavigationPolicy", { uri: uri.spec });
  }
  function principalOrigin(channel, state) {
    const principal = channel.loadInfo.triggeringPrincipal;
    if (principal?.isContentPrincipal) pinOrigin(state, webURI(principal.URI));
  }
  function check(state, channel) {
    const target = webURI(channel.URI);
    if (!target || !state.origin || sameOrigin(state.origin, target)) return true;
    channel.cancel(Cr.NS_BINDING_ABORTED);
    if (!state.blocked.has(channel)) {
      state.blocked.add(channel);
      emit(state.browser, "embed:NavigationBlocked", { uri: target.spec });
    }
    return false;
  }
  function resume(state) {
    const pending = state.pending.splice(0);
    for (const channel of pending) {
      try {
        principalOrigin(channel, state);
        check(state, channel);
      } finally {
        channel.resume();
      }
    }
  }
  function onRequest(subject) {
    let channel;
    try { channel = subject.QueryInterface(Ci.nsIHttpChannel); } catch (_) { return; }
    const info = channel.loadInfo;
    if (info.externalContentPolicyType !== Ci.nsIContentPolicy.TYPE_DOCUMENT) return;
    const browser = channelBrowser(channel); if (!browser) return;
    const state = states.get(browser);
    if (!state.ready) {
      channel.suspend();
      state.pending.push(channel);
      // Tab registration is complete by the first request. Earlier frame-script
      // registration can run before the host knows this tab exists.
      if (!state.handshakeRequested) {
        state.handshakeRequested = true;
        requestOrigin(browser);
      }
      return;
    }
    principalOrigin(channel, state);
    check(state, channel);
  }
  const requestObserver = { observe(subject, topic) { if (topic === "http-on-modify-request") onRequest(subject); } };
  function attach(browser) {
    if (browser?.localName === "browser" && browser.ownerDocument === global.document) {
      stateFor(browser);
    }
  }
  function detach(browser) {
    const state = states.get(browser); if (!state) return;
    for (const channel of state.pending.splice(0)) {
      channel.cancel(Cr.NS_BINDING_ABORTED);
      channel.resume();
    }
    try { browser.removeProgressListener(state.progress); } catch (_) {}
    states.delete(browser); browsers.delete(browser);
  }
  function command(event) {
    const browser = event.target;
    attach(browser);
    const command = browser.getAttribute("data-embedlite-command");
    const name = browser.getAttribute("data-embedlite-command-name");
    const dataAttribute = browser.getAttribute("data-embedlite-command-data");
    const state = states.get(browser); if (!state) return;
    if (command !== "send-message" || name !== "Sparse:NavigationPolicy") return;
    let data; try { data = JSON.parse(dataAttribute || "{}"); } catch (_) { return; }
    state.ready = true;
    if (data.uri && !state.origin) {
      state.origin = Services.io.newURI(data.uri);
      browser.setAttribute("data-embedlite-navigation-origin", data.uri);
    }
    pinOrigin(state, state.committed);
    resume(state);
  }
  function init() {
    if (observerInstalled) return;
    observerInstalled = true; Services.obs.addObserver(requestObserver, "http-on-modify-request");
    global.document.addEventListener("EmbedLiteChromeContentCommand", command, true);
    const mutation = new global.MutationObserver(records => records.forEach(record => {
      record.addedNodes.forEach(node => {
        if (node.localName === "browser") attach(node);
        node.querySelectorAll?.("browser").forEach(attach);
      });
      record.removedNodes.forEach(node => {
        const removed = browser => { if (!browser.isConnected) detach(browser); };
        if (node.localName === "browser") removed(node);
        node.querySelectorAll?.("browser").forEach(removed);
      });
    }));
    mutation.observe(global.document.documentElement, { childList: true, subtree: true });
    global.document.querySelectorAll("browser").forEach(attach);
    global.addEventListener("XULFrameLoaderCreated", e => attach(e.target), true);
    global.addEventListener("DidChangeBrowserRemoteness", e => attach(e.target), true);
    global.addEventListener("unload", () => {
      Services.obs.removeObserver(requestObserver, "http-on-modify-request");
      mutation.disconnect();
      for (const browser of [...browsers]) detach(browser);
      observerInstalled = false;
    }, { once: true });
  }
  global.SparseNavigationPolicy = { init, attach, detach };
  init();
})(this);
