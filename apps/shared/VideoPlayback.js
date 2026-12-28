/* Copyright (c) 2026 Jolla Mobile Ltd */

/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

(function() {
    // A restored tab can load the script again in the same frame global.
    if (globalThis.sailfishVideoPlaybackInstalled) {
        return;
    }
    globalThis.sailfishVideoPlaybackInstalled = true;

    var power = Components.classes["@mozilla.org/power/powermanagerservice;1"]
                          .getService(Components.interfaces.nsIPowerManagerService);
    var watching = false;

    function wakeLockChanged(topic, state) {
        if (topic === "video-playing") {
            sendAsyncMessage("embed:videoPlayback", { active: state === "locked-foreground" });
        }
    }

    // Wake locks are shared across processes. Only observe them for the
    // visible document, including when returning from the back-forward cache.
    function update(event) {
        if (event && event.target !== content.document) {
            return;
        }
        var visible = !content.document.hidden && (!event || event.type !== "pagehide");
        if (watching === visible) {
            return;
        }
        watching = visible;
        if (watching) {
            power.addWakeLockListener(wakeLockChanged);
            wakeLockChanged("video-playing", power.getWakeLockState("video-playing"));
        } else {
            power.removeWakeLockListener(wakeLockChanged);
            sendAsyncMessage("embed:videoPlayback", { active: false });
        }
    }

    addEventListener("pageshow", update, true);
    addEventListener("pagehide", update, true);
    addEventListener("visibilitychange", update, true);
    addEventListener("unload", function() {
        if (watching) {
            power.removeWakeLockListener(wakeLockChanged);
        }
    });
    update();
})();
