FAIRY TAIL USER APP v1 — বাংলা নির্দেশনা

এই ZIP-টি Android App-এর Flutter SOURCE PROJECT। এটি এখনো APK নয়।
আগের Bot-Hosting ওয়েবসাইট বা ফাইলের কোনো পরিবর্তন করে না।

এই প্রথম সংস্করণে আছে:
- Liquid Glass Login screen
- Registration screen (৩টি ইনপুট)
- Admin Approval অপেক্ষার স্ক্রিন
- প্রাথমিক Home screen
- Logout
- APK বানানোর GitHub Actions workflow

গুরুত্বপূর্ণ:
বর্তমান Bot-Hosting সার্ভারে /api/health আছে, কিন্তু Login/Registration API এখনো নেই।
তাই APK তৈরি হলেও এখনই আসল অ্যাকাউন্ট খোলা বা Login কাজ করবে না।
পরের ধাপে পুরোনো ওয়েবসাইট অক্ষত রেখে backend-এ প্রয়োজনীয় API যোগ করতে হবে।
Admin-এর WhatsApp নম্বর না পাওয়ায় Contact Admin বাটন আপাতত placeholder।

APK বানানোর সহজ পদ্ধতি:
১) ZIP Extract করো।
২) GitHub-এ নতুন repository বানাও: fairy-tail-user-app
৩) Extract করা ফোল্ডারের ভেতরের সব ফাইল repository-তে upload করো।
   .github ফোল্ডারটিও upload করতে হবে।
৪) GitHub repository → Actions খুলো।
৫) Build FAIRY TAIL APK workflow চালু/Run workflow করো।
৬) Build শেষ হলে workflow run-এর নিচে Artifacts থেকে
   fairy-tail-user-app-v1-apk ডাউনলোড করো।
৭) ZIP extract করলে app-release.apk পাবে।

মোবাইল থেকে GitHub-এ ফাইল upload করা যাবে। PC লাগবে না।
প্রথমবার GitHub-এ ফাইল আপলোডে সমস্যা হলে স্ক্রিনশট পাঠাও।

সার্ভার ঠিকানা:
https://ayangloryhub.apps.bot-hosting.cloud

নিরাপত্তা:
- আসল Admin API যুক্ত না হওয়া পর্যন্ত এটি production-ready নয়।
- APK signing key ও server secret কখনো প্রকাশ্যে দেবে না।
- App-এর package ID ও signing key ভবিষ্যৎ update-এর সময় একই রাখতে হবে।


নতুন আপডেট:
- অ্যাপের নাম FAIRY TAIL করা হয়েছে।
- আপনার দেওয়া F লোগো launcher icon হিসেবে যোগ করা হয়েছে।
- Registration সফল হলে সঙ্গে সঙ্গে Home পেজে যাবে।
- Admin approval/Pending screen বাদ দেওয়া হয়েছে।
- Login ও Registration API থেকে access_token ফেরত আসা বাধ্যতামূলক।
- পুরোনো অ্যাপ আপডেট করতে একই Android application ID এবং signing key প্রয়োজন।
- এই ZIP হলো Flutter source project; এটি নিজে থেকে APK নয়।

নতুন Website/API Base URL:
https://ayangloryhub.apps.bot-hosting.cloud
অ্যাপের API এখন এই নতুন ঠিকানায় যুক্ত করা হয়েছে।
