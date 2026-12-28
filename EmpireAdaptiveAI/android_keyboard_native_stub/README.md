# Android custom keyboard - native implementation notes

Flutter cannot host an `InputMethodService` itself - it's a separate
Android service that runs outside the Flutter engine, the same mechanism
Gboard/SwiftKey use. To add it to this project:

1. Create `android/app/src/main/kotlin/.../EmpireKeyboardService.kt` extending
   `InputMethodService`, with your keyboard layout and key-handling logic.
2. Declare it in `AndroidManifest.xml`:

```xml
<service
    android:name=".EmpireKeyboardService"
    android:permission="android.permission.BIND_INPUT_METHOD"
    android:exported="true">
    <intent-filter>
        <action android:name="android.view.InputMethod" />
    </intent-filter>
    <meta-data
        android:name="android.view.im"
        android:resource="@xml/method" />
</service>
```

3. Add `android/app/src/main/res/xml/method.xml` describing the input method.
4. The user enables it manually: Settings > System > Languages & input >
   On-screen keyboard > Manage keyboards - same as any third-party keyboard.
   This is deliberately not automatable; Android does not allow an app to
   silently enable itself as the active keyboard.
5. To feed typed text back into this app's style profile, have the service
   write accepted compositions to a shared local file or a `MethodChannel`
   call into the Flutter side, then call `StyleProfileService.updateFromText()`.

No stub Kotlin file is included here since the layout/behavior is specific
to your design - this folder is a placeholder for where it goes.
