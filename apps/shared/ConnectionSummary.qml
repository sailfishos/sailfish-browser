/*
 * Copyright (c) 2019 Open Mobile Platform LLC.
 * Copyright (c) 2026 Jolla Mobile Ltd
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at http://mozilla.org/MPL/2.0/.
 */

import QtQuick 2.6
import Sailfish.Silica 1.0
import Qt5Mozilla 1.0

Column {
    property QMozSecurity security
    readonly property bool _secure: security && security.allGood

    signal showCertDetail

    spacing: Theme.paddingMedium

    Image {
        source: _secure ? "image://theme/icon-m-device-lock" : "image://theme/icon-m-warning"
        anchors.horizontalCenter: parent.horizontalCenter
    }
    Label {
        width: parent.width - 2 * Theme.horizontalPageMargin
        x: Theme.horizontalPageMargin
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        font.pixelSize: Theme.fontSizeLarge
        color: _secure ? Theme.primaryColor : Theme.errorColor
        text: {
            if (_secure) {
                //: The SSL/TLS connection is good
                //% "Connection is secure"
                return qsTrId("sailfish_browser-la-cert_connection_secure")
            }
            //: Either no SSL/TLS is in use, or the SSL/TLS connection is broken in some way
            //% "Connection is not secure"
            return qsTrId("sailfish_browser-la-cert_connection_insecure")
        }
    }

    DetailItem {
        //: Label for the issuer field of a TLS certificate
        //% "Verified by"
        label: qsTrId("sailfish_browser-la-cert_issuer")
        value: security ? security.issuerDisplayName : ""
        visible: value && value.length > 0
    }

    DetailItem {
        //: Label for the cipher suite field of a TLS certificate
        //% "Cipher suite"
        label: qsTrId("sailfish_browser-la-cipher_suite")
        value: security ? security.cipherName : ""
        visible: value && value.length > 0
    }

    Label {
        width: parent.width - 2 * Theme.horizontalPageMargin
        x: Theme.horizontalPageMargin
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        color: Theme.secondaryHighlightColor
        visible: !_secure
        //% "Do not enter personal data, passwords, card details on this site"
        text: qsTrId("sailfish_browser-sh-do_not-enter_personal_data")
    }

    Button {
        anchors.horizontalCenter: parent.horizontalCenter
        //: Details for certificate info
        //% "Details"
        text: qsTrId("sailfish_browser-sh-details")
        enabled: security && !security.certIsNull
        visible: enabled
        onClicked: showCertDetail()
    }
}
