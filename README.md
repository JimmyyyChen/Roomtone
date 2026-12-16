# Roomtone

One iPhone is the live karaoke mic. Your Mac plays both the backing track and your voice through its selected audio output.

Choose **繁中** or **EN** in the upper right. The Mac and iPhone remember their languages separately. Switching languages keeps your current song, queue, and mic connection.

## First sing-through

1. Open **Roomtone.app** on the Mac. If you’re working from source, open **Roomtone.xcodeproj** in Xcode and run the **Roomtone Host** scheme.
2. Connect your iPhone to Xcode. Choose the **Roomtone Mic** scheme and your iPhone. In **Signing & Capabilities**, choose your Apple developer or Personal Team. Run the scheme to install the app. Xcode may ask you to trust the Mac or enable Developer Mode on the iPhone.
3. Put the Mac and iPhone on the same Wi‑Fi network. Allow local network access if prompted. On the iPhone, open **Roomtone Mic**, tap **Scan room code**, and scan the QR code on the Mac. Scan the QR stand on the coffee table or beside the TV, or click the stand to enlarge it. During full-screen video, move the pointer to show the code. Keep the pointer over it to leave it visible while you scan. Press ⌘J to open the larger code anywhere. It stays open until you close it. To pair manually, open **Pair & mix** (配對與混音), click **Copy code** on the amp, paste it on the phone, and tap **Join**.
4. Start with low speaker and mic levels. Tap **Mic** on the remote, then tap the switch or slide it up and allow microphone access. Tap **Remote** to pick a song while keeping the mic on.
5. Try the Mac’s built-in speakers first. To send the music and live vocals to a TV over HDMI, select the TV in **System Settings → Sound → Output**.

Drag a dial up or down, scroll over it, or use the − and + buttons below it. Balance **Music** and **Mic** first. Choose **KTV**, **Studio**, **Concert**, **Shower**, or **Church**. Each sound has its own mix of echo and reverb. **Effect** turns that mix up or down, and 0% turns it off. Your direct voice stays at the same level as you add effect. Roomtone also shapes the mic tone with a low cut and a presence lift, evens out quiet and loud singing so high notes stay clean, and adds a light stereo double that widens the voice. The host can mute the mic output at any time. Use **Disconnect iPhone** before handing the room to a different phone. Roomtone sends live mic audio over the local network and saves no recordings.

To fine-tune, open **Roomtone › Settings** (⌘,), the **Voice** menu, or **Fine-tune** on the amplifier. **Echo** and **Reverb** set the current sound's mix. Choosing a sound, or choosing the same sound again, resets them. The **Voice** menu also switches sounds and has **Mute Mic Output** (⇧⌘M).

**Breath & clicks**, in Settings, adjusts live mic cleanup before the echo and reverb. It starts at 45%. Set it to 0% to turn off cleanup. Quiet breaths between phrases and isolated mouth clicks are reduced gently. Voiced notes and their fades get priority, so some mouth noise can remain during the singing itself.

The native and browser remotes start on **Songs** (點歌). Search by song, artist, number or YouTube link. Tap **Add to queue** (加入待播) on a result from YouTube or My songs. The result shows its position after the Mac adds it. The remote shows the current and next songs together, with **Skip** (切歌) next to the song it will play.

In **Queue** (待播), choose a song to move it up (插播) or remove it. **Playback** (播放) has seek, start over, key, lyric size and full screen. **Sound** (音效) has music and mic volume, echo, reverb, voice presets, effect amount, cleanup and **Mute voice on Mac**. On the iPhone remote, **Hide keyboard** puts the keyboard away, and the mic button shows whether you’re live or muted on the Mac.

**原唱/伴唱** shows what you hear and whether the karaoke version is ready. If it isn't, the phone and the TV say so, start making it, give the time left, and switch by themselves when it's done. A backing track, a YouTube stream, or a Mac without the vocal remover can't switch, and the phone says why.

The big round **MIC** key turns the mic on and turns the phone into the mic. The mic is drawn upside down so its head sits at the iPhone's own microphone, at the bottom edge: turn the phone over and sing into that end. Slide the switch or tap the mic head to turn it on or off. If the Mac has muted your voice, the mic shows **Tap to unmute**.

On the same Wi‑Fi, scan the **same room QR code** with your phone’s camera for **Web remote** (網頁遙控) or inside **Roomtone Mic** for **Pair iPhone** (掃描配對). The browser controls songs, queue, playback and sound without the app. Only the app can act as a microphone. Right-click the room code to copy a web-only link. If the web remote is unavailable, the code still pairs the app.

## 乾杯

Open **乾杯** on either remote, then choose **Raise glass** (舉杯). In Roomtone Mic, you can also lift the phone to join. Roomtone gives friends a moment to raise theirs, then shows one glass on the TV for each guest who joined. Clicking a drink on the Mac’s coffee table adds the host to the toast. Once the glasses touch, tilt the iPhone to take a virtual sip, or tap **Take a sip** (喝一口) on either remote.

In **客廳**, click the **彩燈** switch on the wall beside the TV to switch between warm room light and stronger KTV colors.

## Songs on the Mac

Click **Pick a song** (點歌) or press ⌘F to open the song book. Choose **My songs** or **Search YouTube**. Search by song or artist, or paste a YouTube link. **+ Queue** adds a song to the end of the list. **插播** (Next) puts it first in line, so it plays after the current song. **Play now** replaces the song you’re singing. Use **Queue** to check the order, start the first song, skip, move a song to the front, or remove an entry.

Press ⌘1 for the room, ⌘2 for the TV, or ⌘3 for the mixer. Music videos automatically fill the screen when playback starts at the TV. Move the pointer to reveal the transport, **Queue**, **Playback settings**, and **Join room**. Choose **Back to TV** or press Esc to return to the TV, or choose **Back to room** to keep watching from the sofa. The next queued song starts automatically.

### My songs

Songs download by themselves when you play them or add them to the queue. Roomtone saves the video and any subtitles the uploader added to **Movies › Roomtone**, and the song stays in My songs between launches.

Two songs save at a time, or one while YouTube is playing. The current song gets priority, followed by queued songs in order. If a download fails, choose **Try again**.

When a song finishes saving, Roomtone starts making its Fast karaoke version.

Select a song in My songs to play it. Saved YouTube songs also have a button that adds them to the queue, so they show on the iPhone like any other song. A saved song in the queue plays from the saved copy, not from YouTube. **Add file** adds a WAV, MP3, M4A, AAC, or MP4 file from your Mac, and the file stays where it is. Control-click a song to remove it. Removing a saved YouTube song deletes its folder for good, not to the Trash, along with its karaoke versions. This can't be undone. For an added file, only its karaoke versions are deleted.

Two example music videos are built into the Mac app: 我是機車少女 – Last Summer (月亮惹的禍) and 海豚刑警 – 安平之光. They show in My songs like any other song, and you can remove them. The files are in `Host/Resources`. They add about 108 MB to the app and to the source folder, so don’t share the app or the archive with them inside.

Saving uses [yt-dlp](https://github.com/yt-dlp/yt-dlp) and ffmpeg. Install them with `brew install yt-dlp ffmpeg`.

### Key, video, and lyrics

For a saved song, click the progress bar at the bottom of the TV screen to jump to a time, or drag to preview the time and release to seek. Press Space to play or pause. The same controls appear in the room. During a full-screen MV, move the mouse to show the progress bar and the song machine's keys: **Up next** (with 插播 and Remove), skip, key, vocals, lyrics, and lyric size. They hide again when the mouse rests. YouTube streams use the embedded player's own progress bar.

Use **Key −** and **Key +** under the TV to move the song one semitone at a time, up to six in either direction. The tempo stays the same.

Videos play muted and follow the song, so key changes and vocal removal still apply. Subtitles show as lyrics over the stage. Press **Lyrics** to toggle subtitles. Control-click it to select a language, adjust timing, or change the lyric size. ⌘+ and ⌘− also make the lyrics bigger or smaller, and ⌘0 puts them back. Roomtone also reads `.vtt`, `.srt`, and `.lrc` files saved next to any song with the same name, such as `Song.mp3` and `Song.lrc` or `Song.zh-TW.vtt`. Saving keeps only the uploader’s subtitles, not YouTube’s automatic captions.

When a song is played, Roomtone also looks up timed lyrics on [LRCLIB](https://lrclib.net), a free lyrics library, and saves them as `Song.lrc`. Each song is looked up once. Lyrics in the song’s own language show first. Online lyrics are often timed to the album version, so once the instrumental is made Roomtone lines them up with the singing in the video by itself. If they are still early or late, drag them into line: on the TV or over the full-screen video, drag the lyrics up or down (or swipe with two fingers). They open into a short list with ▶ ◀ marks; move the line being sung between the marks and let go. The TV says how much earlier or later they now show, and **Undo** (復原) puts them back. On the iPhone, hold **Lyrics** (歌詞), or open **⋯ › Line up lyrics** (歌詞對時): the lyrics scroll along with the song on the green screen, and dragging them works the same way, with **Sooner** and **Later** keys for 0.2-second steps. **Show Lyrics Earlier** and **Show Lyrics Later** in the lyrics menu still work too. Roomtone remembers the timing for each song.

### Remove the singer

The button under the TV switches between **Vocals** and **Karaoke**. Vocals plays the original recording. Karaoke removes the singer with the Demucs AI model. On an M1 Pro that takes about a third of the song's length. New songs follow the last choice you made. Karaoke is the default.

A song you add to the queue starts downloading right away, and its instrumental is always made after it downloads, whichever choice you use. When a song's turn comes and it hasn't finished downloading, the stage shows how far along it is, and the song starts by itself when it's ready. If you use Karaoke and the instrumental isn't made yet, the song plays with the singer, a notice says so, and it switches to the instrumental by itself as soon as it's ready, keeping your place and key.

For a cleaner instrumental, right-click the **Vocals** or **Karaoke** button and choose **Best Quality (RoFormer, Slower)**. RoFormer removes more of the voice and takes about 2–3 times the song's length. Roomtone remembers this for that song only. The faster version plays until the Best one is ready.

If a download fails, Roomtone asks what to do: **Try again**, **Play from YouTube** (with the singer), **Find backing track**, or **Skip song**. **Find backing track** searches YouTube for a backing track of the song. The one you pick takes the song's place, plays as it is, and Roomtone remembers it as a backing track. The built-in backing tracks, and videos whose titles say 伴奏, karaoke, instrumental, or off vocal, also play as they are.

Each instrumental is made once and saved, so switching later is instant.

Roomtone makes one version at a time, and changing songs never stops one. It works in this order:

1. The song that's playing, starting with the version you chose.
2. Songs in the queue, in the order they'll play.
3. Other songs you chose a version for, oldest first.
4. Fast versions Roomtone makes on its own after you save a song.

When you choose a version for the song that's playing, other work pauses and later continues from the same point. Work that will finish within half a minute isn't paused. My songs shows each song's saved versions and any version being made, paused, or waiting.

Set up the vocal remover once in Terminal. This downloads about 1 GB of Python packages, and each model downloads the first time it's used:

```bash
Tools/setup_vocal_remover.sh
```

The script needs [uv](https://docs.astral.sh/uv/). Karaoke versions are saved in `~/Library/Application Support/Roomtone/Stems`. Copy-protected files, such as Apple Music downloads, can't be processed.

## YouTube

Tap **Search** on the paired iPhone or open **Search YouTube** in the Mac song book. Type a song or artist. The catalog includes Jay Chou’s [晴天 (Sunny Day)](https://www.youtube.com/watch?v=KK6rwuGB0Ic) and [彩虹 (Rainbow)](https://www.youtube.com/watch?v=JUNgZDba-aM), and Crowd Lu’s [魚仔](https://www.youtube.com/watch?v=wVq6Ronsluw). These uploads are labeled as instrumental karaoke or vocal-removed backing tracks. Select a result to add it to the queue.

You can also paste a YouTube link into the search field and choose **+ Queue** or **Play now**.

### Search YouTube inside Roomtone

Both devices search YouTube without leaving the app. Press Return on the Mac, or tap **搜尋 YouTube** on the iPhone. Roomtone looks for the official music video and removes the singer itself, so it adds “MV” to the search unless you already typed a kind of video, such as 伴奏 or live. It shows only videos that allow embedded playback. Choose **+ Queue** on the Mac or **Add to queue** on the phone to save it for later. Songs show their YouTube titles in the queue on both devices.

Search uses the YouTube Data API key in `Shared/YouTubeAPIKey.swift`, which is built into both apps. Anyone with a copy of the apps or the source can read it, so keep the key restricted to YouTube Data API v3 in [Google Cloud Console](https://console.cloud.google.com/apis/credentials). To change the key, edit that file and rebuild both apps. If the value is empty, search falls back to opening YouTube in the browser.

Google allows 100 searches a day for each project, reset at midnight Pacific Time. Roomtone searches only when you ask and reuses results for a repeated search. When the searches run out, **Open in browser** still works.

Start the first song with **Play** in the queue. Use **Skip** to advance. The Mac and phone share the queue for this session. Use **Remove** on the Mac to take a song out of the list.

Save a song to My songs for key changes and karaoke versions. YouTube playback uses the official player. [YouTube Developer Policies](https://developers.google.com/youtube/terms/developer-policies)

## Requirements

- macOS 15 or later. The included Mac build supports Apple silicon and Intel Macs.
- iOS 18 or later. The iPhone app is provided as an Xcode target for local installation.
- Xcode 16 or later for source builds. Signing the iPhone target requires your own development team.

[Apple’s device setup instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
