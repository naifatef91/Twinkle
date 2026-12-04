# Twinkle for iPhone

<p dir="rtl">نسخة الآيفون، في مرحلتها الأولى: من آيفون إلى آيفون، ومن الآيفون إلى الكمبيوتر عبر Wi-Fi. تُبنى على GitHub Actions، فلا تحتاج جهاز Mac.</p>

First stage scope: iPhone ↔ iPhone (peer-to-peer Wi-Fi, Bonjour, no router) and iPhone ↔ PC over Wi-Fi (browser page, same network or the iPhone's Personal Hotspot). No Android interop yet, but the wire protocol in `Twinkle/Engine` matches the Android app byte for byte so it can be added later.

## Build

The Xcode project is generated from [`project.yml`](project.yml) by [XcodeGen](https://github.com/yonaskolb/XcodeGen); no `.xcodeproj` is committed.

- **CI:** [`.github/workflows/ios.yml`](../.github/workflows/ios.yml) runs on every push touching `ios/`: generates the project, runs the unit tests on a simulator, and uploads an **unsigned** `Twinkle-unsigned.ipa` as a run artifact.
- **On a Mac:** `brew install xcodegen && cd ios && xcodegen generate && open Twinkle.xcodeproj`.

## Install on an iPhone from Windows

<div dir="rtl">

1. افتح صفحة التشغيل في تبويب Actions على GitHub، ونزّل الملف `Twinkle-ios-unsigned-N` من قسم Artifacts، ثم فك الضغط لتحصل على `Twinkle-unsigned.ipa`.
2. ثبّت [Sideloadly](https://sideloadly.io) على ويندوز (يحتاج iTunes وiCloud من موقع Apple، وليس من Microsoft Store).
3. صِل الآيفون بالكابل، واسحب ملف IPA إلى Sideloadly، وأدخل Apple ID الخاص بك فيه بنفسك، ثم Start.
4. على الآيفون: الإعدادات › عام › VPN وإدارة الجهاز › ثق بالمطور. ومع iOS 16 وما بعده فعّل «وضع المطوّر» من الإعدادات › الخصوصية والأمان.

</div>

With a free Apple ID the install expires after 7 days (re-install to renew).

## TestFlight / App Store (paid Apple Developer account)

The `testflight` job in `.github/workflows/ios.yml` archives a signed build and uploads it to App Store Connect. Signing is managed by Apple through an App Store Connect API key, so no certificates or profiles are stored in the repository. The job runs only when started by hand and skips itself while any secret is missing.

<div dir="rtl">

1. **Team ID**: من [developer.apple.com/account](https://developer.apple.com/account) › Membership details، انسخ Team ID (10 أحرف).
2. **معرّف التطبيق**: من Certificates, Identifiers & Profiles › Identifiers › + › App IDs، سجّل `app.twinkle`. إذا كان محجوزًا اختر معرّفًا آخر (مثل `app.kafala.twinkle`) وعدّل `PRODUCT_BUNDLE_IDENTIFIER` في `ios/project.yml`.
3. **سجل التطبيق**: من [App Store Connect](https://appstoreconnect.apple.com) › Apps › + › New App: المنصة iOS، الاسم Twinkle، اللغة الأساسية، ونفس المعرّف، وSKU أي نص (مثل `twinkle-ios`).
4. **مفتاح API**: App Store Connect › Users and Access › Integrations › App Store Connect API › Team Keys › +، بصلاحية **Admin**. انسخ Key ID وIssuer ID، ونزّل ملف `AuthKey_XXXX.p8` (يُنزَّل مرة واحدة فقط، احفظه في مكان آمن).
5. **أسرار GitHub**: في المستودع › Settings › Secrets and variables › Actions › New repository secret، أضف:
   - `APPLE_TEAM_ID` = Team ID
   - `ASC_KEY_ID` = Key ID
   - `ASC_ISSUER_ID` = Issuer ID
   - `ASC_KEY_P8` = محتوى ملف `.p8` كاملًا (افتحه بالمفكرة وانسخ كل الأسطر، بما فيها BEGIN وEND)
6. **التشغيل**: Actions › iOS › Run workflow على الفرع المطلوب. بعد نجاح مهمة `testflight` تظهر النسخة في App Store Connect › TestFlight خلال دقائق (بعد المعالجة).
7. عند أول نسخة يسأل App Store Connect عن **التشفير (Export Compliance)**. التطبيق يستخدم TLS وتشفير AES المضمّنين في iOS فقط؛ الإجابة قرارك أنت.

</div>

The version shown in the store is `MARKETING_VERSION` in `project.yml`; the build number is the workflow run number, so every upload is unique.

## Layout

```
ios/
├── project.yml        XcodeGen spec (targets, Info.plist keys, permissions)
├── Twinkle/App        SwiftUI app entry and screens
├── Twinkle/Engine     wire protocol and messages (port of app/.../engine)
├── Twinkle/Resources  ar / en strings
└── TwinkleTests       unit tests
```

The PC-mode browser page is shared with Android: it is bundled from `app/src/main/assets/pc`.
