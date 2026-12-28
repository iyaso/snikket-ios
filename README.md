# Snikket iOS Client

Modern SwiftUI iOS client for [Snikket](https://snikket.org/) and XMPP (iOS 17.0+, with `#available(iOS 26, *)` Liquid Glass adoption and `.ultraThinMaterial` fallback for iOS 17–18).

## Architecture & Modernization Highlights

- **Platform & Lifecycle**: Deployment target iOS 17.0+ with native SwiftUI `@main struct SnikketApp: App` (UIScene-compliant for iOS 27+) bridging `AppDelegate`, `TigaseSwift` (TLS 1.3 patch preserved), `TigaseSwiftOMEMO`, SQLite (`Shared`), `NotificationService`, and WebRTC (`JingleManager` + `CallManager` + CallKit/PushKit).
- **Reactive State & Guarded Typed Navigation**: `@MainActor @Observable` `SnikketStore` and centralized `AppRouter` (`NavigationStack` on iPhone, `NavigationSplitView` on iPad) with guarded push/pop/reset, deep-link / notification-tap routing, and full state reset on sign-out.
- **Zero Hardcoded Server Domains**: Onboarding (`Welcome → Server Picker → Create Account / Sign In`) supports plain domains, full handles, `xmpp:` QR codes, `https://` invite links (RFC 8288 `Link: <xmpp:...>` header + HTML fallback), and pasted share messages. Uses native iOS Keychain Strong Password AutoFill (`.newPassword`), surfaces exact XMPP registration error messages before friendly fallbacks, and automatically adds the inviter contact/chat after invite sign-up.
- **Silent End-to-End Encryption**: OMEMO is enabled automatically behind the scenes with silent auto-trust and clean fallback when a remote peer advertises no OMEMO devices. Encryption keys and server technical details live inside a collapsed **Advanced** section in Settings.
- **App-Store-Safe Permissions**: First-open dismissible sheet requests Notifications only (with "Not Now" skip); Camera, Microphone, Photos, and Location are requested strictly just-in-time, with live status tracking and an iOS Settings shortcut in Settings. Includes `Snikket/PrivacyInfo.xcprivacy`.
- **Modern Screens & Extensions**: Chats (filter chips, search, swipe actions), Conversation (grouped bubbles, swipe-to-reply, reactions, voice notes, photo/video/file/MapKit location attachments, tap-to-retry), Start Chat, Chat Details, Global Search, Media Viewer (pinch-to-zoom + AVKit video), Dark Telegram/FaceTime-style WebRTC Call Overlay, Invite a Friend QR & Share (server + invite URI with contact-QR fallback), Vision/AVFoundation QR Scanner, Settings, and a modernized SwiftUI `Snikket - Share` extension.

## Command-line development and TestFlight

`./scripts/snikket help` lists all local macOS commands:

```sh
./scripts/snikket run    # build, install, and launch in a simulator
                         # (the first run also downloads dependencies)
./scripts/snikket logs   # stream the app's logs
```

### Remote macOS build, Swift Testing, and Simulator screenshots (from Linux)

`scripts/remote-mac.sh` syncs the workspace over SSH/rsync to a LAN macOS builder (defaults to `MAC_HOST=iyas@MacBookPro.local`), runs builds and Swift Testing (`SnikketTests`), and pulls Simulator screenshots back locally:

```sh
./scripts/remote-mac.sh verify        # full gate: static guardrails + doctor + unit/WebRTC/deadlock + iPhone & iPad UI tests + arm64 device build
./scripts/remote-mac.sh unit          # fast Swift Testing suite (unit + WebRTC 2-peer loopback + concurrency stress)
./scripts/remote-mac.sh uitest        # XCUITest suite on both iPhone and iPad Simulators
./scripts/remote-mac.sh device-build  # arm64 iphoneos physical device compile check
./scripts/remote-mac.sh doctor
./scripts/remote-mac.sh run
./scripts/remote-mac.sh screenshot /tmp/snikket.png --clean-statusbar
```

### Releasing to TestFlight / App Store

The release commands need App Store Connect API credentials: copy `.env.example` to the ignored `.env.local` and fill it in. Shipping a beta:

```sh
./scripts/snikket doctor
./scripts/snikket release status
./scripts/snikket version set 1.2.6
git commit -am "Bump version to 1.2.6" && git push
./scripts/snikket release publish    # requires a clean tree
```

The marketing version lives in `Config/Version.xcconfig`; change it with `version set`, never in Xcode's target editor. Build numbers are picked automatically on release.

## License

Snikket for iOS is based on [Siskin IM](https://siskin.im/) by <a href="https://tigase.net/"><img alt="Tigase Tigase Logo" src="https://github.com/tigase/website-assets/blob/master/tigase/images/tigase-logo.png?raw=true" width="25"/> Tigase</a>.

The official Siskin IM repository is available at: https://github.com/tigase/siskin-im/

Copyright (c) 2004 Tigase, Inc. and Snikket Community Interest Company.

Snikket and the Snikket logo are trademarks of Snikket Community Interest Company.

Licensed under GPL License Version 3.
