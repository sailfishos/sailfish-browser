/****************************************************************************
**
** Copyright (c) 2016 - 2018 Jolla Ltd.
** Copyright (c) 2020 Open Mobile Platform LLC.
** Contact: Raine Makelainen <raine.makelainen@jolla.com>
**
****************************************************************************/

/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at http://mozilla.org/MPL/2.0/. */

#include "browser.h"
#include "browser_p.h"
#include "declarativewebutils.h"
#include "downloadmanager.h"
#include "settingmanager.h"
#include "browserappinfo.h"

#include <QDir>
#include <QFileInfo>
#include <QGuiApplication>
#include <QMimeDatabase>
#include <QQmlContext>
#include <QQuickView>
#include <QTimer>
#include <QUrl>
#include <QDebug>
#include <webengine.h>
#include <webenginesettings.h>

const auto MOZILLA_DATA_UA_UPDATE = QStringLiteral("ua-update.json");
const auto MOZILLA_DATA_UA_UPDATE_SOURCE = QStringLiteral("/usr/share/sailfish-browser/data/ua-update.json.in");
const auto MOZILLA_DATA_PREFS = QStringLiteral("prefs.js");
const auto MOZILLA_DATA_PREFS_SOURCE = QStringLiteral("/usr/share/sailfish-browser/data/prefs.js");

BrowserPrivate::BrowserPrivate(QQuickView *view)
    : view(view)
{
    initUserData();
}

void BrowserPrivate::initUserData()
{
    QString mozillaDir = QString("%1/.mozilla/").arg(BrowserAppInfo::profileName());
    QDir dir(mozillaDir);
    if (!dir.exists())
        dir.mkpath(dir.path());

    QFile ua(mozillaDir + MOZILLA_DATA_UA_UPDATE);
    if (!ua.exists()) {
        if (ua.open(QIODevice::WriteOnly)) {
            QFile source(MOZILLA_DATA_UA_UPDATE_SOURCE);
            if (source.open(QIODevice::ReadOnly)) {
                QByteArray line;
                while (!source.atEnd()) {
                    line = source.readLine();
                    if (!line.trimmed().startsWith("//"))
                        ua.write(line);
                }
                source.close();
            }
            ua.close();
        } else {
            qWarning() << "Could not open ua-update.json";
        }
    }

    if (!QFile::exists(mozillaDir + MOZILLA_DATA_PREFS))
        QFile::copy(MOZILLA_DATA_PREFS_SOURCE, mozillaDir + MOZILLA_DATA_PREFS);
}

Browser::Browser(QQuickView *view, const QString &dataPath, QObject *parent)
    : QObject(parent)
    , d_ptr(new BrowserPrivate(view))
{
    Q_D(Browser);
    d->m_dataPath = dataPath;

    Q_ASSERT(view);
    Q_ASSERT(qGuiApp);

    const bool sparse = BrowserAppInfo::sparse();
    SailfishOS::WebEngine::initialize(BrowserAppInfo::profileName(), !sparse);
    if (sparse) {
        SailfishOS::WebEngine *engine = SailfishOS::WebEngine::instance();
        engine->addComponentManifest(applicationFilePath()
                + QStringLiteral("shared/sparse/sparse.manifest"));
        QTimer::singleShot(0, engine, [engine]() { engine->runEmbedding(); });
    }
    SailfishOS::WebEngineSettings::initialize();
    SailfishOS::WebEngineSettings::instance()->setPreference(
            QStringLiteral("embedlite.pdfjs.integratedFind"),
            !BrowserAppInfo::captivePortal());

    DeclarativeWebUtils *utils = DeclarativeWebUtils::instance();
    DownloadManager *downloadManager = DownloadManager::instance();

    d->view->rootContext()->setContextProperty("WebUtils", utils);
    d->view->rootContext()->setContextProperty("Settings", SettingManager::instance());
    d->view->rootContext()->setContextProperty("DownloadManager", downloadManager);

    QString mainQml = (BrowserAppInfo::captivePortal() || BrowserAppInfo::sparse()) ? "captiveportal.qml" : "browser.qml";

#ifdef USE_RESOURCES
    d->view->setSource(QUrl(QString("qrc:///") + mainQml));
#else
    d->view->setSource(QUrl::fromLocalFile(Browser::applicationFilePath() + mainQml));
#endif
}

void Browser::load()
{
    Q_ASSERT_X(qGuiApp, Q_FUNC_INFO, "There should always be a QGuiApplication running.");
    const QStringList arguments = qGuiApp->arguments();
    if (BrowserAppInfo::sparse()) {
        for (const QString &argument : arguments.mid(1)) {
            openUrl(argument);
        }
        return;
    }
    if (!arguments.contains(QStringLiteral("-prestart"))) {
        if (arguments.count() > 1 && (arguments.last() != QStringLiteral("-debugMode"))) {
            DeclarativeWebUtils::instance()->openUrl(arguments.last());
        } else {
            DeclarativeWebUtils::instance()->openUrl("");
        }
    }
}

QString Browser::applicationFilePath()
{
    Q_D(Browser);
    Q_ASSERT_X(qGuiApp, Q_FUNC_INFO, "There should always be a QGuiApplication running.");
    if (qGuiApp->arguments().contains("-desktop")) {
        return qGuiApp->applicationDirPath() + QDir::separator();
    } else {
        return QString(d->m_dataPath);
    }
}

void Browser::openUrl(const QString &url)
{
    Q_D(Browser);
    if (BrowserAppInfo::sparse()) {
        QUrl target(url, QUrl::StrictMode);
        if (target.scheme().isEmpty() && !url.startsWith(QLatin1Char('-'))) {
            target = QUrl::fromLocalFile(QFileInfo(url).absoluteFilePath());
        }
        const bool webUrl = !target.host().isEmpty()
                && (target.scheme() == QLatin1String("http")
                    || target.scheme() == QLatin1String("https"));
        const QFileInfo file(target.toLocalFile());
        const bool localPdf = target.isLocalFile()
                && (target.host().isEmpty() || target.host() == QLatin1String("localhost"))
                && file.isFile() && file.isReadable()
                && QMimeDatabase().mimeTypeForFile(file, QMimeDatabase::MatchContent).name()
                    == QLatin1String("application/pdf");
        if (!target.isValid() || (!webUrl && !localPdf)) return;
        DeclarativeWebUtils::instance()->openUrl(target.toString(QUrl::FullyEncoded));
        return;
    }
    DeclarativeWebUtils::instance()->openUrl(url);
}

void Browser::openSettings()
{
    DeclarativeWebUtils::instance()->openSettings();
}

void Browser::openNewTabView()
{
    Q_D(Browser);
    emit DeclarativeWebUtils::instance()->activateNewTabViewRequested();
}

void Browser::showChrome()
{
    Q_D(Browser);
    emit DeclarativeWebUtils::instance()->showChrome();
}

void Browser::cancelDownload(int transferId)
{
    DownloadManager::instance()->cancelTransfer(transferId);
}

void Browser::restartDownload(int transferid)
{
    DownloadManager::instance()->restartTransfer(transferid);
}

void Browser::dumpMemoryInfo(const QString &fileName)
{
    DeclarativeWebUtils::instance()->handleDumpMemoryInfoRequest(fileName);
}
