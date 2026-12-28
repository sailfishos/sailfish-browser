/****************************************************************************
**
** Copyright (c) 2013 - 2021 Jolla Ltd.
** Copyright (c) 2026 Jolla Mobile Ltd
**
****************************************************************************/

/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at http://mozilla.org/MPL/2.0/. */

#include "downloadmanager.h"
#include "browserpaths.h"
#include "browserappinfo.h"
#include "logging.h"

#include <transferengineinterface.h>
#include <transfertypes.h>
#include <QDir>
#include <QDBusPendingCallWatcher>
#include <QFile>
#include <QDebug>

#include <webengine.h>
#include <webenginesettings.h>

static DownloadManager *gSingleton = 0;

DownloadManager::DownloadManager()
    : QObject(),
      m_pdfPrinting(false)
{
    m_transferClient = new TransferEngineInterface("org.nemo.transferengine",
                                                   "/org/nemo/transferengine",
                                                   QDBusConnection::sessionBus(),
                                                   this);
    setPreferences();
    SailfishOS::WebEngine *webEngine = SailfishOS::WebEngine::instance();
    connect(webEngine, &SailfishOS::WebEngine::recvObserve,
            this, &DownloadManager::recvObserve);

    // Ignore the download info argument of the downloadStatusChanged signal.
    connect(this, &DownloadManager::downloadStatusChanged, [=](int downloadId, int status) {
        m_statusCache.insert(downloadId, static_cast<DownloadStatus::Status>(status));
    });
}

DownloadManager::~DownloadManager()
{
    gSingleton = 0;
}

void DownloadManager::recvObserve(const QString message, const QVariant data)
{
    if (message != "embed:download") {
        // here we are interested in download messages only
        return;
    }

    QVariantMap dataMap(data.toMap());
    QString msg = dataMap.value(QStringLiteral("msg")).toString();
    QString targetPath = dataMap.value(QStringLiteral("targetPath")).toString();
    bool isSaveAsPdf = dataMap.value(QStringLiteral("saveAsPdf")).toBool();
    qulonglong downloadId(dataMap.value(QStringLiteral("id")).toULongLong());

    if (m_pendingTransferCreations.contains(downloadId)) {
        if (msg != QLatin1Literal("dl-start")) {
            m_pendingTransferMessages[downloadId].append(dataMap);
        }
        return;
    }

    qCInfo(lcDownloadLog) << "Browser received embed:download message:" << msg
                          << "target path:" << targetPath
                          << "existing transfer:" << m_download2transferMap.contains(downloadId);

    if (isSaveAsPdf) {
        if (msg == QLatin1Literal("dl-start")) {
            setPdfPrinting(true);
        } else if (msg == QLatin1Literal("dl-done") ||
                  msg == QLatin1Literal("dl-fail") ||
                  msg == QLatin1Literal("dl-cancel")) {
            setPdfPrinting(false);
        }
    }

    if (msg == QLatin1Literal("dl-start")
            && m_download2transferMap.contains(downloadId)) { // restart existing transfer
        m_transferClient->startTransfer(m_download2transferMap.value(downloadId));
        emit downloadStatusChanged(downloadId, DownloadStatus::Started, data);
    } else if (msg == QLatin1Literal("dl-start")) { // create new transfer
        emit downloadStarted();
        m_pendingTransferCreations.insert(downloadId);

        const QString browserInterface = BrowserAppInfo::captivePortal()
                ? QStringLiteral("org.sailfishos.captiveportal")
                : QStringLiteral("org.sailfishos.browser");
        QStringList callback;
        callback << browserInterface << QLatin1Literal("/") << browserInterface;
        QDBusPendingReply<int> reply = m_transferClient->createDownload(dataMap.value("displayName").toString(),
                                                                        QString("image://theme/icon-launcher-browser"),
                                                                        QString("image://theme/icon-launcher-browser"),
                                                                        targetPath,
                                                                        dataMap.value("mimeType").toString(),
                                                                        dataMap.value("size").toULongLong(),
                                                                        callback,
                                                                        QString("cancelTransfer"),
                                                                        QString("restartTransfer"));
        QDBusPendingCallWatcher *watcher = new QDBusPendingCallWatcher(reply, this);
        connect(watcher, &QDBusPendingCallWatcher::finished,
                this, [this, downloadId, data](QDBusPendingCallWatcher *watcher) {
            QDBusPendingReply<int> reply = *watcher;
            watcher->deleteLater();
            m_pendingTransferCreations.remove(downloadId);

            if (reply.isError()) {
                m_pendingTransferMessages.remove(downloadId);
                qWarning() << "DownloadManager::recvObserve: failed to get transfer ID!"
                           << reply.error();
                checkAllTransfers();
                return;
            }

            const int transferId = reply.value();
            m_download2transferMap.insert(downloadId, transferId);
            m_transfer2downloadMap.insert(transferId, downloadId);
            m_transferClient->startTransfer(transferId);
            emit downloadStatusChanged(downloadId, DownloadStatus::Started, data);

            const QList<QVariantMap> pendingMessages = m_pendingTransferMessages.take(downloadId);
            for (const QVariantMap &pendingMessage : pendingMessages) {
                recvObserve(QStringLiteral("embed:download"), pendingMessage);
            }
        });
    } else if (msg == QLatin1Literal("dl-progress")) {
        const int transferId = m_download2transferMap.value(downloadId);
        const double progress = dataMap.value(QStringLiteral("percent")).toDouble() / 100.0;
        qCInfo(lcDownloadLog) << "Browser update download progress:" << progress;
        // A completed stream can reach 100% without ever reporting a total.
        if (m_percentageOnly || progress == 1.0 || !dataMap.contains(QStringLiteral("currentBytes"))) {
            m_transferClient->updateTransferProgress(transferId, progress);
        } else {
            // Call by name so Browser also builds with older transfer engine headers.
            const qlonglong currentBytes = dataMap.value(QStringLiteral("currentBytes")).toLongLong();
            const qlonglong totalBytes = dataMap.value(QStringLiteral("totalBytes")).toLongLong();
            QDBusPendingCall call = m_transferClient->asyncCall(QStringLiteral("updateDownloadProgress"),
                                                               transferId, currentBytes, totalBytes);
            auto *watcher = new QDBusPendingCallWatcher(call, this);
            connect(watcher, &QDBusPendingCallWatcher::finished, this,
                    [this, downloadId, transferId, progress](QDBusPendingCallWatcher *watcher) {
                watcher->deleteLater();
                if (watcher->error().type() == QDBusError::UnknownMethod) {
                    m_percentageOnly = true;
                    if (m_statusCache.value(downloadId) == DownloadStatus::Started
                            && m_download2transferMap.value(downloadId) == transferId) {
                        m_transferClient->updateTransferProgress(transferId, progress);
                    }
                }
            });
        }
    } else if (msg == QLatin1Literal("dl-done")) {
        qCInfo(lcDownloadLog) << "Browser download done.";
        m_transferClient->finishTransfer(m_download2transferMap.value(downloadId),
                                         TransferEngineData::TransferFinished,
                                         QString("success"));
        emit downloadStatusChanged(downloadId, DownloadStatus::Done, data);
        checkAllTransfers();
    } else if (msg == QLatin1Literal("dl-fail")) {
        m_transferClient->finishTransfer(m_download2transferMap.value(downloadId),
                                         TransferEngineData::TransferInterrupted,
                                         QString("browser failure"));
        emit downloadStatusChanged(downloadId, DownloadStatus::Failed, data);
        checkAllTransfers();
    } else if (msg == QLatin1Literal("dl-cancel")) {
        m_transferClient->finishTransfer(m_download2transferMap.value(downloadId),
                                         TransferEngineData::TransferCanceled,
                                         QString("download canceled"));
        emit downloadStatusChanged(downloadId, DownloadStatus::Canceled, data);
        checkAllTransfers();
    }
}

void DownloadManager::cancel(int downloadId)
{
    QVariantMap data;
    data.insert("msg", "cancelDownload");
    data.insert("id", downloadId);
    SailfishOS::WebEngine *webEngine = SailfishOS::WebEngine::instance();
    webEngine->notifyObservers(QString("embedui:download"), QVariant(data));
}

void DownloadManager::cancelTransfer(int transferId)
{
    if (m_transfer2downloadMap.contains(transferId)) {
        cancel(m_transfer2downloadMap.value(transferId));
    } else {
        m_transferClient->finishTransfer(transferId,
                                         TransferEngineData::TransferInterrupted,
                                         QString("Transfer got unavailable"));
    }
}

void DownloadManager::restartTransfer(int transferId)
{
    if (m_transfer2downloadMap.contains(transferId)) {
        QVariantMap data;
        data.insert("msg", "retryDownload");
        data.insert("id", m_transfer2downloadMap.value(transferId));
        SailfishOS::WebEngine *webEngine = SailfishOS::WebEngine::instance();
        webEngine->notifyObservers(QString("embedui:download"), QVariant(data));
    } else {
        m_transferClient->finishTransfer(transferId,
                                         TransferEngineData::TransferInterrupted,
                                         QString("Transfer got unavailable"));
    }
}

void DownloadManager::setPreferences()
{
    SailfishOS::WebEngineSettings *webEngineSettings = SailfishOS::WebEngineSettings::instance();
    webEngineSettings->setPreference(QString("browser.download.useJSTransfer"), QVariant(true));
    // see https://developer.mozilla.org/en-US/docs/Download_Manager_preferences

    // NS_PREF_DOWNLOAD_FOLDERLIST of nsExternalHelperAppService
    webEngineSettings->setPreference(QString("browser.download.folderList"), QVariant(2));
}

void DownloadManager::setPdfPrinting(const bool pdfPrinting)
{
    if (m_pdfPrinting != pdfPrinting) {
        m_pdfPrinting = pdfPrinting;
        emit pdfPrintingChanged();
    }
}

DownloadManager *DownloadManager::instance()
{
    if (!gSingleton) {
        gSingleton = new DownloadManager();
    }
    return gSingleton;
}

bool DownloadManager::existActiveTransfers()
{
    if (!m_pendingTransferCreations.isEmpty()) {
        return true;
    }

    bool exists(false);

    for (DownloadStatus::Status status : m_statusCache) {
        if (status == DownloadStatus::Started) {
            exists = true;
            break;
        }
    }
    return exists;
}

bool DownloadManager::pdfPrinting() const
{
    return m_pdfPrinting;
}

void DownloadManager::checkAllTransfers()
{
    if (!existActiveTransfers()) {
        emit allTransfersCompleted();
    }
}
