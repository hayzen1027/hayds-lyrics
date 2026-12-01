<p align="center">
  <img src="ios/CarPlayLyricsApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="116" alt="Hayd's Lyrics App Icon" />
</p>

<h1 align="center">Hayd's Lyrics</h1>

<p align="center">
  <strong>Real-time, time-synced multilingual Spotify lyrics for iOS 26+ CarPlay Dashboard &amp; iPhone.</strong><br/>
  Works with a Free Apple ID · Zero Spotify Cloud Rate Limits · On-Device Apple Translation
</p>

---

## What Is Hayd's Lyrics?

Apple CarPlay does not include a built-in lyrics screen, and building a traditional CarPlay Audio app requires a restricted Apple entitlement that regular developers cannot get.

**Hayd's Lyrics** is a native Swift 6 iPhone & CarPlay companion app that solves this using standard iOS features anyone can install on their own iPhone for free:
- **Live CarPlay Dashboard Lyrics**: Mirrors the currently sung lyric line (and optional translation) onto your **iOS 26+ CarPlay Dashboard**, iPhone Lock Screen, and Dynamic Island via `ActivityKit` Live Activities (`.supplementalActivityFamilies([.small])`).
- **Direct On-Device Spotify Link**: Talks directly to the Spotify app installed on your iPhone over local IPC (`SpotifyiOS` / `SPTAppRemote`) — meaning **instant track changes, live album artwork, tap-any-lyric-to-seek, playback controls, and zero `HTTP 429` cloud rate limits**.
- **Every Language & Script**: Pulls time-synced `.lrc` lyrics from **LRCLIB**, automatically aligns right-to-left (`Arabic`, `Hebrew`) and left-to-right (`Japanese`, `Korean`, `Chinese`, `Hindi`, `Cyrillic`, `Latin`) scripts, and translates lyrics on-device using Apple's **Translation** framework.
- **Bluetooth Audio Lag Tuning**: Includes a per-song **Sync Offset** slider (`-2000 ms` to `+2000 ms`) to match wireless CarPlay or Bluetooth speaker delay.

---

## Requirements (What You Need Before Starting)

Check that you have all of the following before beginning:

### Hardware & Software
- [ ] **iPhone running iOS 18.0 or newer**
  - **iOS 26.0+** is required on your iPhone for Live Activities and Widgets to appear on your **CarPlay Dashboard** (iOS 18+ still works on the iPhone screen, Lock Screen, and Dynamic Island).
  - Must be a **real physical iPhone** (Spotify's local app-to-app connection does not run inside the Mac iOS Simulator).
- [ ] **CarPlay-compatible car or head unit** (wired or wireless).
- [ ] **Mac running macOS 15+ with Xcode 16+ installed** (free from the Mac App Store) + a **USB cable** to connect your iPhone to your Mac.
  - *Don't have a Mac?* Jump to [Alternative Setup: Windows / Linux (No Mac)](#alternative-setup-windows--linux-no-mac) at the bottom.

### Accounts & Apps (All Free to Set Up)
- [ ] **Apple ID**: A **free personal Apple ID** works — you do **not** need the \$99/year Apple Developer Program. *(Note: apps installed with a free Apple ID expire after 7 days and just need a quick 10-second re-run from Xcode or SideStore.)*
- [ ] **Spotify App on your iPhone**: Installed from the App Store and signed into your Spotify account (**Spotify Premium** is required by Spotify's iOS SDK for full App Remote support).
- [ ] **Spotify Developer Dashboard access**: Free using your normal Spotify login at [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard).
  - *Why is this needed if the app connects locally?* On iOS, apps are sandboxed and cannot read another app's state without permission. Spotify's iPhone app checks once during initial linking that your app's **Bundle ID + Client ID** match an entry on your Spotify Dashboard. After that one-time handshake, all song & timestamp updates stay **100% local on your iPhone** with zero cloud API polling.

---

## Complete Step-by-Step Setup Guide (Mac + iPhone)

### Step 1: Prepare Your Mac Tools (One-Time Setup)

1. Install **Xcode** from the Mac App Store if you haven't already.
2. Open the **Terminal** app on your Mac (`Cmd + Space`, type `Terminal`, press **Return**) and point your system tools to Xcode + accept the license:
   ```bash
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   sudo xcodebuild -license accept
   sudo xcodebuild -runFirstLaunch
   ```
   *(Type your Mac login password when prompted — characters won't show on screen while typing — and press **Return**.)*
3. Install **Homebrew** (skip to #4 if `brew --version` already works on your Mac):
   ```bash
   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
   ```
   If you are on an Apple Silicon Mac (M1/M2/M3/M4), run these two lines right after so Terminal can find `brew`:
   ```bash
   echo 'eval "$(/opt/homebrew/bin/brew shellenv)"' >> ~/.zprofile
   eval "$(/opt/homebrew/bin/brew shellenv)"
   ```
4. Install **XcodeGen** (which generates the Xcode project cleanly):
   ```bash
   brew install xcodegen
   ```

---

### Step 2: Register Your Personal Bundle ID with Spotify (2 Minutes)

Apple requires every person building an iPhone app to use their **own unique Bundle ID** (for example, `com.alexsmith.carplaylyrics` — replace `alexsmith` with your own name/handle, lowercase with no spaces).

1. Open [https://developer.spotify.com/dashboard](https://developer.spotify.com/dashboard) in your browser and log in with your Spotify account.
2. Click **Create app**:
   - **App name**: `Hayd's Lyrics` (or anything you like)
   - **App description**: `Personal CarPlay lyrics companion`
   - **Redirect URIs**: Type the following exact URI and click **Add**:
     ```text
     carplaylyrics://callback
     ```
   - **Bundle IDs**: Type your chosen Bundle ID (for example `com.alexsmith.carplaylyrics`) and click **Add**.
   - Under *"Which API/SDKs are you planning to use?"*, check **iOS** (if shown), accept the terms, and click **Save**.
3. On your newly created Spotify app page, click **Settings** and copy the **Client ID** (a 32-character string of letters and numbers). Keep it handy for Step 3.

---

### Step 3: Download & Configure the Project

1. In **Terminal**, clone this repository and move into the folder:
   ```bash
   git clone https://github.com/hayzen1027/hayds-lyrics.git
   cd hayds-lyrics
   ```
2. Create your private local configuration file from the example template:
   ```bash
   cp ios/LocalConfig.example.xcconfig ios/LocalConfig.xcconfig
   ```
   *(Note: `ios/LocalConfig.xcconfig` is listed in `.gitignore`, so your personal IDs will never be uploaded to Git.)*
3. Open `ios/LocalConfig.xcconfig` in TextEdit (or any editor):
   ```bash
   open -e ios/LocalConfig.xcconfig
   ```
   Fill in your values so `BUNDLE_ID_PREFIX` matches the prefix you picked in Step 2:
   ```ini
   SPOTIFY_CLIENT_ID = paste_your_32_char_spotify_client_id_here
   DEVELOPMENT_TEAM =
   BUNDLE_ID_PREFIX = com.alexsmith
   ```
   *(Save the file with `Cmd + S`. With `BUNDLE_ID_PREFIX = com.alexsmith`, Xcode automatically sets the app's Bundle ID to `com.alexsmith.carplaylyrics` and the widget's Bundle ID to `com.alexsmith.carplaylyrics.widget`!)*
4. Generate and open the Xcode project:
   ```bash
   cd ios
   xcodegen generate
   open CarPlayLyrics.xcodeproj
   ```

---

### Step 4: Prepare Your iPhone & Install from Xcode

1. **Enable Developer Mode on your iPhone** (one-time iOS setting):
   - Plug your iPhone into your Mac with a USB cable and tap **Trust** on your iPhone if asked.
   - On your iPhone, open **Settings → Privacy & Security → Developer Mode** (scroll near the bottom), toggle it **ON**, and let your iPhone restart.
2. **Select your Apple ID Team in Xcode**:
   - In Xcode's left sidebar, click **`CarPlayLyrics`** (the blue project icon at the very top).
   - Under **TARGETS**, click **`CarPlayLyricsApp`** → click the **Signing & Capabilities** tab at the top:
     - Check **Automatically manage signing**.
     - Click the **Team** dropdown → select your Apple ID *(if you haven't added yours yet, click **Add an Account…** and sign in with your regular Apple ID)*.
   - Under **TARGETS**, click **`CarPlayLyricsWidgetExtension`** right below it → **Signing & Capabilities**:
     - Select the **exact same Team** here too.
3. **Build & Install onto your iPhone**:
   - At the top bar of Xcode (next to `CarPlayLyricsApp`), click the device menu and choose **your physical iPhone** (not a Simulator).
   - Press **`Cmd + R`** (or click the **Play `▶`** button in the top-left corner). Wait ~30 seconds while Xcode downloads the Spotify iOS SDK, compiles, and installs **Hayd's Lyrics** onto your iPhone.
4. **Trust your Developer Certificate on your iPhone** (one-time step for free Apple IDs):
   - If Xcode or iOS shows an *"Untrusted Developer"* message on first launch, open **Settings → General → VPN & Device Management** on your iPhone.
   - Under **Developer App**, tap your Apple ID email → tap **Trust** → confirm **Trust**.

---

### Step 5: Link Spotify & Use with CarPlay

1. Open the **Spotify** app on your iPhone and **start playing any song**.
2. Open **Hayd's Lyrics** on your iPhone and tap **`Link Spotify App`**:
   - Your iPhone will briefly switch to Spotify → tap **Agree** → it automatically returns to **Hayd's Lyrics** and begins streaming live album artwork and synced lyrics!
   - *(Tip: If you skipped editing `LocalConfig.xcconfig` in Step 3, just tap the top-right Settings icon in the app, paste your Spotify Client ID there, and tap **Link Spotify App**.)*
3. **Using Features**:
   - **Translations**: Tap the bottom-left language pill (`EN`, `ES`, `JA`, `KO`, `ZH`, `繁中`, `AR`, `HI`, `FR`, `DE`, `PT`, or `Off`) to translate lyrics on-device. If iOS prompts you to download an offline Apple Translation language pack, tap **Download**.
   - **Tap-to-Seek**: Tap any lyric line on screen to jump Spotify directly to that moment in the song.
   - **Bluetooth Delay Offset**: Tap the bottom-right **`Sync`** pill in the car to adjust lyric timing (`-2000 ms` to `+2000 ms`) if your car's Bluetooth audio has slight speaker lag. Each song remembers its own offset.
   - **CarPlay Dashboard (iOS 26+)**: Connect your iPhone to CarPlay while a song is playing and **Hayd's Lyrics** is open—the **CarPlay Live** icon (top-right car badge) lights up and mirrors your live lyrics directly onto your **CarPlay Dashboard**!

---

## Alternative Setup: Windows / Linux (No Mac)

If you don't own a Mac, GitHub Actions can compile the unsigned `.ipa` in the cloud for you:
1. Fork this repository on GitHub.
2. Go to the **Actions** tab in your fork → select **Build Unsigned iOS IPA** → click **Run workflow**, then download the `HaydsLyrics-unsigned` `.ipa` artifact when it finishes.
3. Sideload `HaydsLyrics-unsigned.ipa` onto your iPhone using **SideStore**, **AltStore**, or **Feather**.
4. Open **Hayd's Lyrics** on your iPhone → tap the top-right **Settings** button to view the exact **Your Bundle ID** assigned by your sideloader (e.g. `com.carplaylyrics.XXXXXXXX`).
5. Add that exact Bundle ID + `carplaylyrics://callback` in your [Spotify Developer Dashboard](https://developer.spotify.com/dashboard), paste your **Spotify Client ID** into the app's Settings screen, and tap **Link Spotify App**.

---

## Troubleshooting

- **`brew: command not found` in Terminal**: Make sure you ran the two `eval "$(/opt/homebrew/bin/brew shellenv)"` commands at the end of Step 1.3 on Apple Silicon Macs, or open a fresh Terminal window.
- **Clicking "Link Spotify App" doesn't connect**:
  1. Make sure a song is **actively playing** inside the Spotify iPhone app first.
  2. Double-check in your Spotify Developer Dashboard (**Settings → Bundle IDs**) that the Bundle ID saved there matches your app's exact Bundle ID (`com.yourprefix.carplaylyrics` — no trailing spaces, exact lowercase/uppercase match) and `carplaylyrics://callback` is listed under **Redirect URIs**.
- **Lyrics aren't showing on CarPlay Dashboard**:
  - Make sure your iPhone is running **iOS 26.0+**, **Settings → Apps → Hayd's Lyrics → Live Activities** is enabled on your iPhone, and the car icon in the top-right corner of **Hayd's Lyrics** is highlighted green/cyan.

---

## Project Structure

```text
ios/
├── project.yml                               # XcodeGen project specification (Swift 6.0)
├── BaseConfig.xcconfig                       # Public default settings + optional LocalConfig include
├── LocalConfig.example.xcconfig              # Template for private Client ID & Bundle ID overrides
├── Shared/
│   ├── LyricsModels.swift                    # ScriptDirection (RTL/LTR), LyricLine, ActivityAttributes
│   ├── LRCParser.swift                       # LRC + [offset:] + <word> parser & O(log n) binary search
│   └── SharedStore.swift                     # Snapshot & per-track audio offset storage
├── CarPlayLyricsApp/
│   ├── Assets.xcassets/                      # 1024×1024 Liquid Glass AppIcon
│   ├── CarPlayLyricsApp.swift                # App entry & Spotify URL callback router
│   ├── ContentView.swift                     # Ambient album-art UI, tap-to-seek lyrics & glass dock
│   ├── SpotifyLocalBridge.swift              # On-device SPTAppRemote IPC, artwork & playback controls
│   ├── SpotifyPlaybackSync.swift             # 120ms lyric clock, Live Activity & WidgetKit coordinator
│   └── LRCLIBClient.swift                    # Actor client for LRCLIB /api/get & /api/search
└── CarPlayLyricsWidget/
    ├── CarPlayLyricsWidgetBundle.swift
    ├── CarPlayLyricsWidget.swift             # 25-entry pre-scheduled WidgetKit TimelineProvider
    └── CarPlayLyricsWidgetLiveActivity.swift # CarPlay .small family, Lock Screen & Dynamic Island views
```

---

## License

Released under the [MIT License](LICENSE).
