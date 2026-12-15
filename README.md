# Roomtone

One iPhone is the live karaoke mic. Your Mac plays both the backing track and your voice through its selected audio output.

## First sing-through

1. Open **Roomtone.app** on the Mac. If you’re working from source, open **Roomtone.xcodeproj** in Xcode and run the **Roomtone Host** scheme.
2. Connect your iPhone to Xcode. Choose the **Roomtone Mic** scheme and your iPhone. In **Signing & Capabilities**, choose your Apple developer or Personal Team. Run the scheme to install the app. Xcode may ask you to trust the Mac or enable Developer Mode on the iPhone.
3. Put the Mac and iPhone on the same Wi‑Fi network. Allow local network access if prompted. Open **Roomtone Mic**, tap **Scan room code**, and point it at the Mac’s QR code. You can also paste the pairing code copied from the Mac.
4. Tap **Turn mic on** and allow microphone access. Start at a low speaker and mic level. Search for a song at the top of the Mac window, or choose one from **My songs**.
5. Try the Mac’s built-in speakers first. To send the music and live vocals to a TV over HDMI, select the TV in **System Settings → Sound → Output**.

Use **Music level** and **Mic level** to balance the backing track and your voice. Under **Voice sound**, choose **KTV room**, **Studio**, **Concert**, **Shower**, or **Church**. Each sound has its own mix of echo and reverb. **Effect amount** turns that mix up or down, and 0% turns it off. Your direct voice stays at the same level as you add effect. Roomtone also shapes the mic tone with a low cut and a presence lift, evens out quiet and loud singing so high notes stay clean, and adds a light stereo double that widens the voice. The host can mute the mic output at any time. Use **Disconnect iPhone** before handing the room to a different phone. Roomtone sends live mic audio over the local network and saves no recordings.

To fine-tune, open **Roomtone › Settings** (⌘,), the **Voice** menu, or the sliders button next to **Voice sound**. **Echo** and **Reverb** set the current sound's mix. Choosing a sound, or choosing the same sound again, resets them. The **Voice** menu also switches sounds and has **Mute Mic Output** (⇧⌘M).

**Breath & clicks**, in Settings, adjusts live mic cleanup before the echo and reverb. It starts at 45%. Set it to 0% to turn off cleanup. Quiet breaths between phrases and isolated mouth clicks are reduced gently. Voiced notes and their fades get priority, so some mouth noise can remain during the singing itself.

Open **Mac mixer** on the paired iPhone to adjust the same levels, voice sound, and effect amount as the Mac. Echo, reverb, and cleanup are under **Echo, reverb, and cleanup**. Changes sync in both directions. The phone’s main **Mute mic** button stops the phone from sending audio. **Mute Mac mic output** silences the room output and is reflected on both devices. The phone mixer works only when both apps come from the same update, so rebuild the iPhone app whenever you update the Mac app.

## Songs on the Mac

The Mac window has three columns. On the left, **Up next** lists the songs waiting to play, and **My songs** lists every song saved on this Mac. The middle shows the song that's playing, with search at the top. The right column holds the mic controls. Hide it with the sidebar button.

Search for a song or artist, or paste a YouTube link. Each YouTube result has a play button, a save button (↓), and **Up next**. Matching songs from My songs show first.

### My songs

Songs download by themselves when you play them or add them to Up next. Roomtone saves the video and any subtitles the uploader added to **Movies › Roomtone**, and the song stays in My songs between launches.

Two songs save at a time, or one while a YouTube video is playing, so the video doesn't stall. Waiting songs go in this order: the YouTube song that's playing, then Up next in play order, then the rest in the order you asked. Each song shows at the top of My songs while it saves. Most of the wait is **Getting ready…**, while yt-dlp reads the video's page; the download itself is usually quick. If a song doesn't save, select **Try again**. It doesn't hold up the others. Saved songs are marked **New** until Roomtone quits.

When a song finishes saving, Roomtone starts making its Fast karaoke version.

Select a song in My songs to play it. Saved YouTube songs also have a button that adds them to Up next, so they show on the iPhone like any other song. A saved song in Up next plays from the saved copy, not from YouTube. **Add file** adds a WAV, MP3, M4A, AAC, or MP4 file from your Mac, and the file stays where it is. Control-click a song to show it in Finder or remove it. Removing a saved YouTube song moves its folder to the Trash.

Two example music videos are built into the Mac app: 我是機車少女 – Last Summer (月亮惹的禍) and 海豚刑警 – 安平之光. They show in My songs like any other song, and you can remove them. The files are in `Host/Resources`. They add about 108 MB to the app and to the source folder, so don’t share the app or the archive with them inside.

Saving uses [yt-dlp](https://github.com/yt-dlp/yt-dlp) and ffmpeg. Install them with `brew install yt-dlp ffmpeg`.

### Key, video, and lyrics

Saved songs show **Key** controls. **Lower** and **Higher** move the song by one semitone, up to six semitones in either direction, and keep its tempo. **Reset** returns to the original key. Key changes work during playback. Drag the time slider to move through the song. It moves the song when you let go.

Videos play muted and follow the song, so key changes and vocal removal still apply. Subtitles show as lyrics over the stage. Choose the language, or turn them off, with the lyrics menu. Roomtone also reads `.vtt`, `.srt`, and `.lrc` files saved next to any song with the same name, such as `Song.mp3` and `Song.lrc` or `Song.zh-TW.vtt`. Saving keeps only the uploader’s subtitles, not YouTube’s automatic captions.

When a song is played, Roomtone also looks up timed lyrics on [LRCLIB](https://lrclib.net), a free lyrics library, and saves them as `Song.lrc`. Each song is looked up once. Lyrics in the song’s own language show first. Online lyrics are often timed to the album version, so once the instrumental is made Roomtone lines them up with the singing in the video by itself. If they are still early or late, use **Show Lyrics Earlier** or **Show Lyrics Later** in the lyrics menu. Roomtone remembers the timing for each song.

### Remove the singer

**Vocals** has two choices: **With singer** plays the song as it is, and **Instrumental** removes the singer with the Demucs AI model. On an M1 Pro that takes about a third of the song's length. New songs follow the last choice you made. Instrumental is the default.

A song you add to Up next starts downloading right away, and its instrumental is always made after it downloads, whichever choice you use. When a song's turn comes and it hasn't finished downloading, the stage shows how far along it is, and the song starts by itself when it's ready. If you use Instrumental and the instrumental isn't made yet, the song plays with the singer, a notice says so, and it switches to the instrumental by itself as soon as it's ready, keeping your place and key.

For a cleaner instrumental, right-click **Instrumental** and choose **Best Quality (RoFormer, Slower)**. RoFormer removes more of the voice and takes about 2–3 times the song's length. Roomtone remembers this for that song only. The faster version plays until the Best one is ready.

If a download fails, Roomtone asks what to do: **Try again**, **Play from YouTube** (with the singer), **Find 伴奏 version**, or **Skip song**. **Find 伴奏 version** searches YouTube for a backing track of the song. The one you pick takes the song's place, plays as it is, and Roomtone remembers it as a backing track. The built-in backing tracks, and videos whose titles say 伴奏, karaoke, instrumental, or off vocal, also play as they are.

Each instrumental is made once and saved, so switching later is instant.

Roomtone makes one version at a time, and changing songs never stops one. It works in this order:

1. The song that's playing, starting with the version you chose.
2. Songs in Up next, in the order they'll play.
3. Other songs you chose a version for, oldest first.
4. Fast versions Roomtone makes on its own after you save a song.

When you choose a version for the song that's playing, other work pauses and later continues from the same point. Work that will finish within half a minute isn't paused. My songs shows each song's saved versions and any version being made, paused, or waiting.

Set up the vocal remover once in Terminal. This downloads about 1 GB of Python packages, and each model downloads the first time it's used:

```bash
Tools/setup_vocal_remover.sh
```

The script needs [uv](https://docs.astral.sh/uv/). Karaoke versions are saved in `~/Library/Application Support/Roomtone/Stems`. Copy-protected files, such as Apple Music downloads, can't be processed.

## YouTube

Open **點歌** at the top of the paired iPhone, or use search at the top of the Mac window. Type a song or artist. The catalog includes Jay Chou’s [晴天 (Sunny Day)](https://www.youtube.com/watch?v=KK6rwuGB0Ic) and [彩虹 (Rainbow)](https://www.youtube.com/watch?v=JUNgZDba-aM), and Crowd Lu’s [魚仔](https://www.youtube.com/watch?v=wVq6Ronsluw). These uploads are labeled as instrumental karaoke or vocal-removed backing tracks. Select a result to add it to Up next.

For other songs, **Search YouTube** opens a backing track search in your browser. Choose a video, paste its link into Roomtone, and select **Add to Up next**. **Play** plays a pasted link right away.

### Search YouTube inside Roomtone

Both devices search YouTube without leaving the app. Press Return on the Mac, or tap **搜尋 YouTube** on the iPhone. Roomtone looks for the official music video and removes the singer itself, so it adds “MV” to the search unless you already typed a kind of video, such as 伴奏 or live. It shows only videos that allow embedded playback. Select **Up next** to add a result, or the play button on the Mac to play it now. Songs show their YouTube titles in Up next on both devices.

Search uses the YouTube Data API key in `Shared/YouTubeAPIKey.swift`, which is built into both apps. Anyone with a copy of the apps or the source can read it, so keep the key restricted to YouTube Data API v3 in [Google Cloud Console](https://console.cloud.google.com/apis/credentials). To change the key, edit that file and rebuild both apps. If the value is empty, search falls back to opening YouTube in the browser.

Google allows 100 searches a day for each project, reset at midnight Pacific Time. Roomtone searches only when you ask and reuses results for a repeated search. When the searches run out, **Open in browser** still works.

Choose **播放第一首** on the iPhone or **Play first** on the Mac. When the song finishes, choose **下一首** or **Next song** once to start the next song on the Mac. Both devices show the same Up next list. On the Mac, × removes a song from it. The list lasts for the current Roomtone session. Use **Music level** for the video and **Mic level** for the live voice. If an upload blocks embedded playback, select **Open in YouTube** or choose a different upload.

Save a song to My songs for key changes and karaoke versions. YouTube playback uses the official player. [YouTube Developer Policies](https://developers.google.com/youtube/terms/developer-policies)

## Requirements

- macOS 15 or later. The included Mac build supports Apple silicon and Intel Macs.
- iOS 18 or later. The iPhone app is provided as an Xcode target for local installation.
- Xcode 16 or later for source builds. Signing the iPhone target requires your own development team.

[Apple’s device setup instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
