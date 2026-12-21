# Mesh on the App Store

The pictures follow a group of friends at a concert. Open a picture at its
native resolution to check the text, the relay path and the controls. All
names and messages come from simulator fixtures.

## iPhone Duo

| Open, light | Open, dark |
| --- | --- |
| [![Chats beside the network. Four neighbors can reach eight more people.](screenshots/duo/1-network.png)](screenshots/duo/1-network.png) | [![Conversation with Kim through a Bluetooth relay.](screenshots/duo/2-chat.png)](screenshots/duo/2-chat.png) |

| Folded, light | Folded, dark |
| --- | --- |
| [![The same chat on the cover display.](screenshots/duo/3-cover.png)](screenshots/duo/3-cover.png) | [![The list of conversations on the cover display.](screenshots/duo/4-inbox.png)](screenshots/duo/4-inbox.png) |

Tap Kim’s name to [see the relay through Nora](screenshots/duo/5-route.png).
At the venue, use a nearby program to [read the concert poster](screenshots/duo/6-program.png)
or [ask when the first band starts](screenshots/duo/7-voice.png).

## Bluetooth chats and programs

| A private chat | A photo question | A voice answer |
| --- | --- | --- |
| ![Kim and Ada agree to meet by the stage.](screenshots/phone/1-chat.png) | ![Tin Station reads a concert poster and formats a list of times.](screenshots/phone/4-program.png) | ![A caption and the Hold to talk button in the voice view.](screenshots/phone/5-voice.png) |

All screenshots by device · [iPhone](screenshots/phone) · [iPhone Duo](screenshots/duo) · [iPad](screenshots/pad) · [Apple Watch](screenshots/watch)

## Capturing the examples

Use the iOS simulator with a fresh installation. For the network, launch
Mesh with `-story YES -concert YES -name Ada -offline YES -silent YES -gallery chats -appearance light`.
For the conversation, switch to `-gallery meetup` and `-appearance dark`.
Give all twelve peers time to appear. On Duo, capture the active display
before and after folding. Check that the most recent bubble is above the
message field. Keep the native dimensions and export opaque RGB PNG files.

`MeshUITests.testConcertProgram` supplies the poster, a simulated relay and a
scripted answer. It exercises photo capture and voice transmission without
contacting a live model. For Watch, run the phone with `-gallery wrist` in place
of `-gallery chats` and run `MeshWatchUITests.testReplyAtConcert` on its pair.

## Checking an existing draft

From the repository root, run `node --test apps/ios/store/*.test.mjs`
to check availability, files and placement logic offline. The order in each folder is
numeric. The two Duo displays share a single group.

With the App Store helper configured in `APPSTORE_HELPER`, the following command
**updates the draft** for the chosen build. It selects **automatic release
after approval** and preserves the existing contact, pricing, availability
and compliance settings.
It checks the current Apple image specifications, uploads changed files and
verifies their order for this version and locale.

Initial setup uses `excludedTerritories` in `listing.json` for mainland China
(`CHN`) and France (`FRA`). Hong Kong and Macao have separate storefronts.
The `--existing` command leaves the current storefront selections in place.

```sh
node apps/ios/store/submit.mjs "$BUILD_NUMBER" --existing
```

Append `--submit` to send the selected version to App Review. For both new and
existing drafts, the script verifies the build and automatic release setting
before submission. TestFlight distribution is separate.
