# iOS custom keyboard - native implementation notes

iOS keyboard extensions are a separate app extension target, not something
Flutter or a Flutter plugin can generate. Steps, in Xcode:

1. File > New > Target > Custom Keyboard Extension. Xcode scaffolds a
   `KeyboardViewController: UIInputViewController` for you.
2. Build your keyboard UI in Swift (UIKit or SwiftUI) inside that target.
3. By default the extension has **no network access and no access to the
   main app's data container** unless you enable "Full Access" - the user
   sees Apple's system warning ("Allow Full Access... may collect everything
   you type") and must approve it explicitly in Settings > Keyboards.
   Keep personalization on-device and skip requesting Full Access unless
   you have a concrete reason the keyboard needs network/shared storage.
4. To share data with the main app without Full Access, use an App Group
   (shared container) - both targets opt into the same App Group ID in
   their entitlements, and you read/write a shared file or
   `UserDefaults(suiteName:)` there.
5. The user enables the keyboard manually in Settings - same as Gmoji,
   SwiftKey, etc. This cannot be done programmatically by the app.

No stub Swift file is included here since the keyboard UI is specific to
your design - this folder is a placeholder for where that Xcode target goes.
