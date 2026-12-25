# عنوان قطر — iOS

تطبيق آيفون عربي للبحث عن عناوين قطر برقم المنطقة والشارع والمبنى (اللوحة الزرقاء)،
ويعرض الموقع على الخريطة مع روابط Apple Maps وGoogle Maps وWaze ومشاركة الموقع.

- SwiftUI + MapKit، iOS 16+
- البيانات: طبقة QARS الرسمية من Qatar GIS
- Bundle ID: `com.omaryakan.qataraddress`

## البناء

GitHub Actions (`.github/workflows/build-ipa.yml`) يبني نسخة غير موقّعة على macOS
ويحزمها في `qatar-address.ipa` كـ artifact. التثبيت على الآيفون يكون عبر
AltStore أو Sideloadly بحساب Apple ID الشخصي.
