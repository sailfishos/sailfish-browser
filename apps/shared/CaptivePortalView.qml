/*
 * SPDX-FileCopyrightText: 2026 Jolla Mobile Ltd
 * SPDX-License-Identifier: MPL-2.0
 */
import QtQuick 2.6
import Qt5Mozilla 1.0
import Nemo.Configuration 1.0
import Sailfish.Silica 1.0
import Sailfish.Browser 1.0
import Sailfish.Policy 1.0
import Sailfish.WebView.Controls 1.0
import Sailfish.WebView.Pickers 1.0 as Pickers
import Sailfish.WebView.Popups 1.0 as Popups

BrowserContentView {
    id: webPage

    Binding {
        target: webView && webView.nativeWindow ? webPage : null
        property: "presentationWindow"
        value: webView ? webView.nativeWindow : null
    }
    Binding {
        target: webView && webView.nativeWindow ? webPage : null
        property: "surfaceColor"
        value: fullscreen ? "black"
                          : (!webView.displayCutoutAllowed && hasThemeColor
                             ? themeColor : webView._defaultThemeColor)
    }
    property var webView
    // Lets the input method keep the soft key bar visible below its own panel.
    property var __inputMethodExtensions: ({ "softKeyBar": SoftKeys.active })
    property var portalService
    property alias portalFlows: portalFlows
    property var _sparseNavigationOrigins: ({})

    function sparseNavigationOrigin(tabId, uri) {
        var id = String(tabId)
        if (!_sparseNavigationOrigins[id] && /^https?:\/\//.test(uri)) {
            _sparseNavigationOrigins[id] = uri
        }
        if (_sparseNavigationOrigins[id]) {
            sendAsyncMessageToTab(id, "Sparse:NavigationOrigin", {
                "uri": _sparseNavigationOrigins[id]
            })
        }
    }

    function sparseNavigationPolicy(tabId, uri) {
        var id = String(tabId)
        var current = id
        var seen = {}
        var snapshot = tabModel.snapshot()
        // Popups inherit the originating tab's site, even before they commit.
        while (current && !seen[current] && !_sparseNavigationOrigins[id]) {
            seen[current] = true
            if (_sparseNavigationOrigins[current]) {
                _sparseNavigationOrigins[id] = _sparseNavigationOrigins[current]
                break
            }
            var parent = ""
            for (var i = 0; i < snapshot.length; ++i) {
                if (String(snapshot[i].tabId) === current) parent = String(snapshot[i].openerId || "")
            }
            current = parent
        }
        if (!_sparseNavigationOrigins[id] && /^https?:\/\//.test(uri)) {
            _sparseNavigationOrigins[id] = uri
        }
        // An empty reply releases a new tab's initial navigation. Existing tabs
        // must receive their retained origin before a replacement browser loads.
        sendAsyncMessageToTab(id, "Sparse:NavigationPolicy", {
            "uri": _sparseNavigationOrigins[id] || ""
        })
    }

    function retainSparseNavigationOrigins(snapshot) {
        var origins = {}
        for (var i = 0; i < snapshot.length; ++i) {
            var id = String(snapshot[i].tabId)
            if (_sparseNavigationOrigins[id]) origins[id] = _sparseNavigationOrigins[id]
        }
        _sparseNavigationOrigins = origins
    }

    property ConfigurationValue keypadEnabled: ConfigurationValue {
        key: "/sailfish/text_input/keypad_enabled"
        defaultValue: true
    }

    // The keypad deletes with the left key and hands the press back once the field is
    // empty. A web field's content is not visible here, so Clear swallows that press.
    readonly property bool keypadClears: webView.keyboardInset > 0 && keypadEnabled.value

    readonly property bool leftSoftKeyCloses: SoftKeys.active && !keypadClears
                                              && !webView.imOpened && !webView.canGoBack

    // Disabled actions still claim their keys; release the slots for text editing.
    SoftKeys.left: webView.imOpened && !keypadClears ? null : leftAction

    SoftKeyAction {
        id: leftAction

        actionType: keypadClears ? SoftKeyAction.ClearAction : SoftKeyAction.BackAction
        text: webPage.leftSoftKeyCloses
              //% "Close"
              ? qsTrId("sailfish_browser-la-softkey_close") : ""
        onTriggered: {
            if (!keypadClears && !webView.imOpened) {
                if (webView.canGoBack) webView.goBack()
                else browserPage.closePage()
            }
        }
    }

    SoftKeys.right: !webView.imOpened ? navigationAction : null

    SoftKeyAction {
        id: navigationAction

        text: webView.loading
              //% "Stop"
              ? qsTrId("sailfish_browser-la-softkey_stop")
              //% "Refresh"
              : qsTrId("sailfish_browser-la-softkey_refresh")
        onTriggered: {
            if (webView.loading) webView.stop()
            else webView.reload()
        }
    }

    Notice {
        id: blockedLinkNotice

        duration: Notice.Short
        verticalOffset: -Theme.itemSizeMedium
        //: Shown when Sparse prevents navigation to another website
        //% "Navigation to other websites is disabled"
        text: qsTrId("sailfish_browser-la-cross_site_link_blocked")
    }

    privateMode: !WebUtils.sparse
    active: browserPage.active
    orientation: webView._screenOrientation
    clip: true
    property string _qmozChromeInitialUrl: ""
    dynamicToolbarHeight: forcedChrome ? 0 : webView.toolbarHeight
    marginBottom: webView.imOpened
                  ? virtualKeyboardHeight + (webView.keyboardInset > 0 ? webView.toolbarHeight : 0)
                  : (forcedChrome ? webView.toolbarHeight : 0)

    Binding {
        target: webPage.webView
        property: "pendingFlowResults"
        value: webPage.portalService ? webPage.portalService.pendingResults : false
    }

    function syncState() {
        webView.updateHostedState(String(url), title, loading, loadProgress,
                                  canGoBack, canGoForward, security, true)
    }

    HostedTabSession {
        id: viewSession

        model: webView.privateTabModel
        property bool hadFlows
        onSnapshotApplied: {
            webPage.retainSparseNavigationOrigins(snapshot)
            if (snapshot.length > 0) hadFlows = true
        }
        onPairedSnapshotApplied: if (webPage.portalService) portalFlows.applySnapshot(snapshot)
        onEmpty: if (WebUtils.sparse && hadFlows) webView.chromeWindow.close()
        view: webPage
        privateMode: !WebUtils.sparse
    }
    Connections {
        target: webPage.tabModel
        onRevisionChanged: viewSession.applyRuntimeSnapshot(false)
    }
    Connections {
        target: webView
        onApplicationClosing: {
            if (webPage.portalService) portalFlows.cancelAll(DownloadManager.existActiveTransfers())
            if (WebUtils.sparse) {
                externalFlow.cancelAll()
                webView.tabModel.clear()
            }
        }
        onHostedLoadRequested: {
            if (webPage.selectedTabId.length) webPage.load(url, fromExternal)
            else webView.tabModel.newTab(url, fromExternal)
        }
        onHostedReloadRequested: webPage.reload()
        onHostedGoBackRequested: webPage.goBack()
        onHostedGoForwardRequested: webPage.goForward()
    }
    onSelectedTabChanged: syncState()
    onTabCloseResult: viewSession.runtimeTabCloseResult(tabId, closed)
    onLoadingChanged: syncState()
    onUrlChanged: syncState()
    onLoadProgressChanged: syncState()
    onCanGoBackChanged: syncState()
    onCanGoForwardChanged: syncState()
    onSecurityChanged: syncState()
    onLoadedChanged: if (portalService) portalFlows.loadFinished()

    PortalFlowController {
        id: portalFlows

        browserEnabled: AccessPolicy.browserEnabled
        service: webPage.portalService
        webView: webPage.webView
        contentItem: webPage
        onPresent: {
            WebUtils.showChrome()
            window.activate()
        }
        onEmpty: webView.chromeWindow.close()
    }

    property alias flowController: externalFlow

    ExternalUrlFlow {
        id: externalFlow

        contentItem: webPage
        webView: webPage.webView
        pageStack: window.pageStack
        automatic: WebUtils.sparse
        callbackInterceptor: webPage.portalService ? portalFlows.interceptCallback : null
    }

    property Item textSelectionController: null
    readonly property bool activeWebPage: viewSession.selectedPersistentId(webPage) === String(webView.tabId)
    property string metadataTitle
    property var pendingClipboardPasteData
    property QtObject _textZoomController: TextZoomController {
        webPage: webPage
    }

    property QtObject pickerOpener: Pickers.PickerOpener {
        pageStack: window.pageStack
        contentItem: webPage
    }

    property QtObject popupOpener: Popups.PopupOpener {
        pageStack: window.pageStack
        parentItem: browserPage
        contentItem: webPage
        // ContextMenu needs a reference to correct TabModel so that
        // private and public tabs are created to correct model. While context
        // menu is open, tab model cannot change (at least at the moment).
        tabModel: WebUtils.sparse ? null : webView.tabModel
        popupProvider: Popups.PopupProvider {
            passwordManagerPopup: portalFlows.activeFlow ? null : ({"type": "dialog", "component": "PasswordManagerDialog.qml"})
            contextMenu: WebUtils.sparse
                         ? ({"type": "item", "component": Qt.resolvedUrl("SparseContextMenu.qml")})
                         : ({"type": "item", "component": "ContextMenu.qml"})
        }

        onAboutToOpenContextMenu: {
            if (Qt.inputMethod.visible) {
                browserPage.focus = true
                Qt.inputMethod.hide()
            }

            contextMenuRequested(data)
        }

    }

    function effectiveTitle() {
        return metadataTitle || title || String(url)
    }

    signal contextMenuRequested(var data)

    function clearSelection() {
        if (textSelectionController) {
            textSelectionController.clearSelection()
            browserPage.inputRegion.selectionStartHandleMask = Qt.rect(0, 0, 0, 0)
            browserPage.inputRegion.selectionEndHandleMask = Qt.rect(0, 0, 0, 0)
        }
    }

    function sendClipboardPasteResponse(data, accepted) {
        var response = {
            "id": data.id,
            "accepted": accepted
        }
        if (data.winId) {
            response.winId = data.winId
        }
        webPage.sendAsyncMessage("embedui:clipboardreadpasteresponse", response)
    }

    function openPendingClipboardPasteDialog() {
        if (window.pageStack.busy || !pendingClipboardPasteData) {
            return
        }

        window.pageStack.busyChanged.disconnect(openPendingClipboardPasteDialog)
        var data = pendingClipboardPasteData
        pendingClipboardPasteData = null
        openClipboardPasteDialog(data)
    }

    function openClipboardPasteDialog(data) {
        if (window.pageStack.busy) {
            if (pendingClipboardPasteData) {
                sendClipboardPasteResponse(pendingClipboardPasteData, false)
            } else {
                window.pageStack.busyChanged.connect(openPendingClipboardPasteDialog)
            }
            pendingClipboardPasteData = data
            return
        }

        var page = window.pageStack.animatorPush(webView.clipboardPasteDialogComponent, {
            "origin": data.origin || "",
            "delay": Math.max(0, data.delay || 0)
        })
        page.pageCompleted.connect(function(dialog) {
            dialog.accepted.connect(function() {
                sendClipboardPasteResponse(data, true)
            })
            dialog.rejected.connect(function() {
                sendClipboardPasteResponse(data, false)
            })
        })
    }

    property bool fixedToolbar: webView.fixedToolbarConfig.value
    readonly property bool forcedChrome: fixedToolbar || webView.imOpened
    property real toolbarHeight: webView.toolbarHeight
    property int virtualKeyboardHeight
    property string viewportFit: "auto"
    property int safeAreaInsetUsage
    property bool hasThemeColor
    property color themeColor: "white"
    safeAreaInsetTop: webView.displayCutoutAllowed && !webView.headerHeight ? webView._contentCutoutTop : 0
    safeAreaInsetRight: webView.displayCutoutAllowed ? webView._contentCutoutRight : 0
    safeAreaInsetBottom: webView.displayCutoutAllowed ? webView._contentCutoutBottom : 0
    safeAreaInsetLeft: webView.displayCutoutAllowed ? webView._contentCutoutLeft : 0
    throttlePainting: !webView.foreground && !webView.resourceController.videoActive && webView.applicationVisible || !webView.applicationVisible
    enabled: webView.enabled
    chromeGestureThreshold: toolbarHeight / 3
    chromeGestureEnabled: !forcedChrome && enabled && !webView.imOpened && !fixedToolbar

    onTitleChanged: {
        syncState()
        if (title) {
            metadataTitle = title
        }
    }

    onAtYBeginningChanged: {
        if (atYBeginning && activeWebPage && domContentLoaded) {
            chrome = true
        }
    }

    onAtYEndChanged: {
        // Don't hide chrome if content length is short i.e. forcedChrome is enabled.
        if (!atYBeginning && atYEnd && !forcedChrome && !fixedToolbar && chrome
                && activeWebPage && domContentLoaded) {
            chrome = false
        }
    }

    onBackgroundColorChanged: {
        // Update only webPage
        if (webView.contentItem === webPage) {
            sendAsyncMessage("Browser:SelectionColorUpdate",
                             {
                                 "color": Theme.secondaryHighlightColor
                             })
        }
    }

    function openPortalLink(url) {
        if (WebUtils.sparse) {
            // Outside-site links must not reopen through Sparse's default URL
            // handler.
            blockedLinkNotice.show()
            return
        }
        if (portalService && portalFlows.link(url)) return
        webView.linkHandler.handleLink(url)
    }

    onRecvAsyncMessage: {
        if (portalService && portalFlows.activeFlow) {
            if (message === "embed:confirm" && data.inPermitUnload
                    && portalFlows.closingTab(selectedTabId)) {
                sendAsyncMessage("confirmresponse", {
                    "winId": data.winId, "promptId": data.promptId,
                    "requestId": data.requestId, "tabId": data.tabId,
                    "accepted": true, "buttonNumClicked": 0, "checkvalue": false
                })
                return
            }
        }
        if (pickerOpener.message(message, data) || popupOpener.message(message, data)) {
            return
        }

        switch (message) {
        case "embed:viewportfit": {
            viewportFit = data.viewportFit || data.value || "auto"
            hasThemeColor = !!data.themeColor
            if (hasThemeColor) themeColor = data.themeColor
            safeAreaInsetUsage = Number(data.safeAreaInsetUsage || 0)
            break
        }
        case "embed:fullscreenchanged": {
            break
        }
        case "embed:clipboardreadpaste": {
            openClipboardPasteDialog(data)
            break
        }
        case "embed:pageMetadata": {
            if (data.url && data.url !== String(url)) {
                break
            }

            if (data.title) {
                metadataTitle = data.title
            }
            break
        }
        case "Content:SelectionRange": {
            if (textSelectionController === null) {
                textSelectionController = webView.textSelectionControllerComponent.createObject(browserPage,
                                                                                        {"contentItem": webPage, "z": 1})
            }
            textSelectionController.selectionRangeUpdated(data)
            break
        }
        case "Content:SelectionSwap": {
            if (textSelectionController) {
                textSelectionController.swap()
            }

            break
        }
        case "embed:find": {
            // Found, or found wrapped
            if (data.r == 0 || data.r == 2) {
                webView.findInPageHasResult = true
            } else {
                webView.findInPageHasResult = false
            }
            break
        }
        // embed:OpenLink listener is registered only in the captive portal mode
        case "embed:OpenLink": {
            openPortalLink(data.uri)
            break
        }
        case "Link:AddSearch": {
            if (!WebUtils.sparse && !webView.privateMode) {
                // This adds this search as available if not already there
                SearchEngineModel.add(data.engine.title, data.engine.href)
            }
            break
        }
        }
    }
    onRecvAsyncMessageFromTab: {
        if (WebUtils.sparse && message === "Sparse:NavigationPolicy") {
            sparseNavigationPolicy(tabId, data.uri)
        }
        if (WebUtils.sparse && message === "embed:NavigationBlocked") {
            blockedLinkNotice.show()
        }
        if (WebUtils.sparse && message === "Sparse:NavigationOrigin") {
            sparseNavigationOrigin(tabId, data.uri)
        }
        if (portalService && message === "embed:confirm" && data.inPermitUnload
                && portalFlows.closingTab(tabId) && String(tabId) !== selectedTabId) {
            sendAsyncMessageToTab(String(tabId), "confirmresponse", {
                "winId": data.winId, "promptId": data.promptId,
                "requestId": data.requestId, "tabId": data.tabId,
                "accepted": true, "buttonNumClicked": 0, "checkvalue": false
            })
        }
    }
    onRecvSyncMessage: {
        // sender expects that this handler will update `response` argument
        switch (message) {
        case "Content:SelectionCopied": {
            if (data.succeeded && textSelectionController) {
                textSelectionController.showNotification()
                response.message = {"": ""}
            }
            break
        }
        }
    }

    onContextMenuRequested: {
        if (data.types.indexOf("content-text") !== -1 || data.types.indexOf("input-text") !== -1) {
            // we want to select some content text
            webPage.sendAsyncMessage("Browser:SelectionStart", {"xPos": data.xPos, "yPos": data.yPos,
                             "setFocus": data.types.indexOf("input-text") !== -1})
        }
    }

    Component.onCompleted: {
        loadFrameScript(Qt.resolvedUrl("ViewportFit.js"))
        loadFrameScript(Qt.resolvedUrl("PageMetadata.js"))
        if (WebUtils.sparse) {
            addMessageListener("Sparse:NavigationOrigin")
            loadFrameScript(Qt.resolvedUrl("SparseNavigation.js"))
        } else {
            loadFrameScript("file:///usr/share/sailfish-captiveportal/pages/captiveportal.js")
        }
        var listeners = ["Sparse:NavigationPolicy", "embed:NavigationBlocked",
                         "embed:OpenLink", "embed:viewportfit", "embed:pageMetadata",
                         "embed:fullscreenchanged", "embed:alert", "embed:confirm",
                         "embed:prompt", "embed:auth", "embed:login", "embed:permissions",
                         "embed:webrtcrequest", "embed:select", "embed:selectasync",
                         "embed:colorpicker", "embed:datepicker",
                         "embed:datepickerabort", "embed:filepicker", "Content:ContextMenu"]
        for (var i = 0; i < listeners.length; ++i) addMessageListener(listeners[i])
        viewSession.restoreRuntimeTabs(webPage)
        addMessageListener("Content:SelectionRange")
        addMessageListener("Content:SelectionCopied")
        addMessageListener("Content:SelectionSwap")
        addMessageListener("embed:clipboardreadpaste")

        PermissionManager.instance()
    }
}
