# VidSaver — Android Video Downloader

YouTube, Facebook, Instagram, TikTok, Threads (ar yt-dlp jei site support kore, 1000+) theke video (MP4) ba audio (MP3) download kore.
Engine: [yt-dlp](https://github.com/yt-dlp/yt-dlp) + ffmpeg, via [youtubedl-android](https://github.com/yausername/youtubedl-android).

## Features
- Quality dropdown: default **Auto** (link-e je resolution ache sheta); chaile 2160p / 1440p / 1080p / 720p / 480p / 360p / 240p
- MP3: **Auto** ba 320 / 256 / 192 / 128 kbps
- **Auto download**: link share ba paste korlei download shuru (switch diye bondho kora jay)
- Download fail korle app nijei ekbar sohoj setting-e abar cheshta kore
- Link paste koro (📋 button) → **Video (MP4)** ba **Audio (MP3)** select → **Download**
- YouTube/FB/Insta/TikTok app-e **Share → VidSaver** dile link auto boshe jay
- Progress bar, ETA, cancel, log
- File save hoy: `Download/VidSaver/`
- Din-e ekbar yt-dlp auto-update hoy; "Update yt-dlp" button-o ache (kono site kaj na korle eta chapo)
- Android 8.0+ (API 26+)

## APK banano — PC chara (GitHub diye)
1. github.com-e ekta notun repository banao (e.g. `VidSaver`).
2. Ei folder-er shob file (`.github` folder shoho) repo-te upload/push koro.
3. Repo-r **Actions** tab → "Build APK" workflow automatic chalbe (~8–12 min). Na challe **Run workflow** chapo.
4. Shesh hole run-e dhuke niche **Artifacts → VidSaver-APKs** download koro (zip).
5. Zip-er moddhe `app-arm64-v8a-debug.apk` phone-e install koro (beshirbhag phone arm64). Purono phone hole `armeabi-v7a` ta.
   Install-er shomoy "Install unknown apps" allow korte hobe.

## Android Studio-te chalano
1. Android Studio (Ladybug 2024.2 ba notun) khulo → **File → Open** → ei `VidSaver` folder bachho → **Open**.
2. "Trust project" ashle **Trust** chapo. Prothom bar Gradle sync-e 5–15 minute lagte pare (SDK ar library download hoy). Niche dane progress dekhabe.
3. SDK Platform 35 chaile Android Studio nijei install-er link dibe → **Install** chapo.
4. Phone USB diye lagao (phone-e **Developer options → USB debugging** on), upore phone-er naam bachho → sobuj **Run ▶** chapo.
   - Run build "**VidSaver Dev**" naam-e alada app hishebe install hoy, GitHub-er asol app-er sathe jhamela hoy na.
5. Signed release APK: **Build → Generate Signed App Bundle / APK** dorkar nei — terminal-e `./gradlew assembleRelease` dile
   `app/build/outputs/apk/release/` e `app-arm64-v8a-release.apk` pabe (project-er key diye sign kora, GitHub-er moto).
6. Version bodlate `gradle.properties`-e `appVersion` bodlao. GitHub-e upload korlei ager motoi auto-release o update hobe.

### Kon file-e ki
| File | Kaj |
|---|---|
| `app/src/main/java/com/vidsaver/app/MainActivity.kt` | Screen, button, dropdown, ad, update dialog |
| `.../DownloadViewModel.kt` | Download-er sob logic (yt-dlp, retry, save) |
| `.../MediaResolver.kt` | Instagram / X / Facebook fallback |
| `.../WebViewExtractor.kt` | Instagram-er lukano browser |
| `.../LoginActivity.kt` | Dorkar holei Instagram login |
| `.../Updater.kt` | App auto-update (GitHub Releases) |
| `app/src/main/res/layout/activity_main.xml` | Screen design |
| `app/src/main/res/values/strings.xml` | Sob lekha |
| `app/src/main/res/values/ads.xml` | AdMob ID |

## Threads
yt-dlp-e Threads nei, tai public-domain [yt-dlp-threads](https://github.com/tribixbite/yt-dlp-threads) plugin `app/src/main/assets/ytdlp-plugins/` e bundle kora ache. Shudhu public video post kaj kore.

## Ads (AdMob)
Main screen-e niche ekta banner ad ache. Ekhon Google-er TEST ID boshano.
Nijer ID dite `app/src/main/res/values/ads.xml` file-e `admob_app_id` ar `admob_banner_id` bodlao, tarpor abar build koro.

## Auto-update system
- GitHub-e protibar push/upload korle notun version toiri hoy: `1.3.<build number>` (versionCode = 100 + build number).
- Boro update-e version bodlate `gradle.properties`-e `appVersion=1.3` ke `2.0` koro.
- Workflow signed APK soho ekta **GitHub Release** banay. Commit message-ta hoy "What's new".
- App khulle (3 ghontay ekbar) ba "Check for app update" chaple Release check kore → **Update now** → download → install.
- Repo **Public** hote hobe (private repo-r Release app dekhte pay na).

### Signing key
Key-ta project-ei ache: `app/keystore/vidsaver-release.jks` (password `app/build.gradle.kts`-e).
Ei file bodlaba na ba muchba na — bodlale ager install kora app ar update nibe na. Ekta backup rekho.

## Site fallbacks
- **Instagram:** (1) app nije Instagram theke link ber kore, (2) lukano browser (WebView) diye reel/embed page theke, (3) yt-dlp. Je reel Instagram shudhu login kora user-ke dekhay, sekhane app ekbar "Log in to Instagram" chaibe; login phone-ei thake.
- **X / Twitter:** yt-dlp → yt-dlp syndication API → fxtwitter / vxtwitter.
- **Facebook:** share link login page-e gele ashol link (`next=`) ber kore download kore. Story login chhara somvob na.

## Limitation
- Kono login lage na. Tobe private account-er video, ba je video site nije login chhara dekhay na, segulo namano jabe na.
- Site-gulo prayi change kore; kaj na korle "Update yt-dlp" chapo.
- Shudhu nijer ba permission ache emon content download koro — platform-er Terms of Service ar copyright mene cholo.

## Branding & Copyright
- App icon: `branding/VidSaver_app_icon.png` (launcher icon `res/mipmap-*/ic_launcher_foreground.png`).
- KKsarkar logo: `branding/KKsarkar_logo.png` (app-er niche dekhay).
- © 2026 KKsarkar. All rights reserved. Details: [NOTICE.md](NOTICE.md)

## Mac ar iPhone version (`apple/` folder)
Ek project-ei **Mac (macOS 13+, M1–M4 / Intel)** ar **iPhone (iOS 16+, iPhone 8 / X theke 17 Pro Max)**.

| | Mac | iPhone |
|---|---|---|
| Engine | yt-dlp + deno + ffmpeg (prothom bar nije namay) | App-er nijer Swift code |
| YouTube | ✅ | ❌ (Apple iOS-e oi engine chalate dey na) |
| Instagram / Facebook / TikTok / X / Threads | ✅ | ✅ |
| Audio | MP3 (320/256/192/128) | M4A |
| Save | Downloads › VidSaver | Photos + Files › On My iPhone › VidSaver |

**Xcode-e chalano (Mac-e Xcode 26 lage, App Store theke free):**
1. `apple/VidSaver.xcodeproj` double-click.
2. **Mac:** upore device "My Mac" → ▶ Run.
3. **iPhone:** iPhone USB-te lagao → Xcode → *Settings → Accounts* e Apple ID add → project-e *Signing & Capabilities → Team* = tomar naam (Personal Team) → device bachho → ▶ Run.
   iPhone-e *Settings → General → VPN & Device Management* e developer-ke **Trust** koro. iOS 16+ e *Settings → Privacy & Security → Developer Mode* on korte hobe.
   Free Apple ID-te app 7 din chole, tarpor Xcode theke abar Run korte hoy ($99/bochor Developer account-e 1 bochor).
4. Share theke sorasori: iPhone **Shortcuts** app-e ekta Shortcut banao — *Receive URLs from Share Sheet → Open URL `vidsaver://download?url=[Shortcut Input]`*. Tarpor Instagram/TikTok-e Share → Shortcut chaple VidSaver nijei download shuru kore.

**GitHub build:** `.github/workflows/apple.yml` protibar upload-e Mac app (`VidSaver-Mac.zip`) ar iPhone-er unsigned IPA banay (Release `apple-v1.0.x`).

App Store-e deya jabe na (Guideline 5.2.3: third-party site theke video download nishiddho).
