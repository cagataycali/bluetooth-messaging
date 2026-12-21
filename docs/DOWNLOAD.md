# Get the Mesh app

Install Mesh on two phones while you’re online. [iPhone](#iphone) and [Android](#android) can exchange messages,
photos and voice over Bluetooth without Wi-Fi or cell service. Mesh is free and needs no account.

## iPhone

[Download on the App Store](https://apps.apple.com/app/mesh-offline-messenger/id6847821756)

**Mesh: Offline Messenger** for iPhone and iPad with iOS 17 or newer. It includes the [Apple Watch](#apple-watch) app.

1. **Open the link above** on your iPhone, or search the App Store for **Mesh: Offline Messenger**.
2. **Open Mesh** and tap **Send demo message** to try a relay on one phone.
3. **Tap Get started**, enter a name, review the terms and allow Bluetooth.
4. **Open Mesh on a second phone.** Keep both apps open a few steps apart, then [start a chat](FIRST_CHAT.md).

To choose Light or Dark, open **You and the mesh**. See [appearance and the iPhone Duo layout](APP.md#make-mesh-easier-to-read).

The App Store does not offer Mesh in mainland China or France.

## Android

[Download for Android](https://cagataycali.github.io/bluetooth-messaging/app/mesh.apk)

Version 0.2.0, 5.3 MB, for Android 10 and newer.

This APK predates the appearance picker and nearby programs. To try those features on Android,
build the [current source](https://github.com/cagataycali/bluetooth-messaging/tree/main/apps/android).

1. **Open the file** when the download has ended.
2. **Allow the installation** when Android asks whether your browser may install apps. You can take the permission away
   again afterwards.
3. **Open Mesh**, enter a name and allow **Nearby devices**. Older Android versions may ask for location access to scan.
4. **Open Mesh on a second phone.** Keep both apps open a few steps apart, then [start a chat](FIRST_CHAT.md).

Google Play Protect may say that it does not know the app, because it is new and not from the Play Store.

Mesh does not update itself. Install new versions from this page over the old one. Your chats stay.

You can verify the APK with its [SHA-256 checksum](#android-checksum).

## Apple Watch

The Watch app comes with Mesh for iPhone and needs watchOS 10 or later. If it doesn’t appear on your Watch, open the
**Watch** app on your iPhone and install Mesh under **Available Apps**. Keep your Watch near its paired iPhone. The
iPhone sends your replies over Bluetooth.

[Set up Apple Watch and send a reply](APPLE_WATCH.md)

## How far it reaches

Walls and crowds can shorten Bluetooth range. We haven’t measured the distance yet. Other phones running Mesh can
pass messages along if they form a connected chain at the time. See [what has been tested](STATUS.md).

By using the app you accept the [terms](TERMS.md). What it stores, and who can see it, is under [Privacy](PRIVACY.md).

## Android checksum

The SHA-256 checksum for the Android 0.2.0 APK is

```text
044a426c785bcf75fd060aee3824e165dccacc5b37b2d22cb66c1ab2209bd767
```
