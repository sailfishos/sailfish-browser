/****************************************************************************
**
** Copyright (c) 2014 Jolla Ltd.
** Contact: Raine Makelainen <raine.makelainen@jolla.com>
**
****************************************************************************/

/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this file,
 * You can obtain one at http://mozilla.org/MPL/2.0/. */

#include "testobject.h"

#include <QQmlComponent>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickView>
#include <QQuickItem>
#if QT_VERSION >= QT_VERSION_CHECK(5, 10, 0)
#include <QRandomGenerator>
#endif
#include <QSignalSpy>
#include <QStandardPaths>
#include <QTime>
#include <QtTest>

TestObject::TestObject()
    : QObject()
    , running(true)
    , mRootObject(nullptr)
{
#if QT_VERSION < QT_VERSION_CHECK(5, 10, 0)
    QTime time = QTime::currentTime();
    qsrand((uint)time.msec());
#endif

    QStandardPaths::setTestModeEnabled(true);
}

TestObject::TestObject(QByteArray qmlData)
    : QObject()
    , running(true)
    , mRootObject(nullptr)
{
#if QT_VERSION < QT_VERSION_CHECK(5, 10, 0)
    QTime time = QTime::currentTime();
    qsrand((uint)time.msec());
#endif

    setTestData(qmlData);
    mView.showFullScreen();
    (void)QTest::qWaitForWindowExposed(&mView);
}

void TestObject::init(const QUrl &url)
{
    mView.setPersistentOpenGLContext(true);
    mView.setPersistentSceneGraph(true);

    setTestUrl(url);
    mView.showFullScreen();
    (void)QTest::qWaitForWindowExposed(&mView);
}

/*!
    Wait signal of \a spy to be emitted \a expectedSignalCount.

    Note: this might cause indefinite loop, if not used cautiously. Check
    that \a spy is initialized before expected emits can happen.
*/
void TestObject::waitSignals(QSignalSpy &spy, int expectedSignalCount, int timeout) const
{
    QElapsedTimer timer;
    timer.start();
    do {
        QCoreApplication::processEvents(QEventLoop::AllEvents);
        QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
        QTest::qSleep(10);
    } while (timer.elapsed() < timeout && spy.count() < expectedSignalCount);
}

void TestObject::setTestData(QByteArray qmlData)
{
    QQmlComponent component(mView.engine());
    component.setData(qmlData, QUrl());
    mRootObject = component.create(mView.engine()->rootContext());
    mView.setContent(QUrl(""), 0, mRootObject);
}

void TestObject::setTestUrl(const QUrl &url)
{
    mView.setSource(url);
    mRootObject = mView.rootObject();
}

void TestObject::setContextProperty(const QString &name, QObject *value)
{
    mView.rootContext()->setContextProperty(name, value);
}

int TestObject::random(int min, int max)
{
#if QT_VERSION >= QT_VERSION_CHECK(5, 10, 0)
    return QRandomGenerator::global()->bounded(((max + 1) - min) + min);
#else
    return qrand() % ((max + 1) - min) + min;
#endif
}

QObject *TestObject::rootObject() const
{
    return mRootObject;
}

QQuickView *TestObject::quickView()
{
    return &mView;
}
