# Roomtone

One iPhone is the live karaoke mic. Your Mac plays both the backing track and your voice through its selected audio output.

## First sing-through

1. Open **Roomtone.app** on the Mac. If you’re working from source, open **Roomtone.xcodeproj** in Xcode and run the **Roomtone Host** scheme.
2. Connect your iPhone to Xcode. Choose the **Roomtone Mic** scheme and your iPhone. In **Signing & Capabilities**, choose your Apple developer or Personal Team. Run the scheme to install the app. Xcode may ask you to trust the Mac or enable Developer Mode on the iPhone.
3. Put the Mac and iPhone on the same Wi‑Fi network. Allow local network access if prompted. Open **Roomtone Mic**, tap **Scan room code**, and point it at the Mac’s QR code. You can also paste the pairing code copied from the Mac.
4. Tap **Turn mic on** and allow microphone access. Start at a low speaker and mic level. Choose a preset in **YouTube** or open a backing track in **Local audio**.
5. Try the Mac’s built-in speakers first. To send the music and live vocals to a TV over HDMI, select the TV in **System Settings → Sound → Output**.

Use **Music level** and **Mic level** to balance the backing track and your voice. In **KTV effects**, choose a sound on the Mac: **KTV**, **Studio**, **Concert**, **Shower**, or **Church**. Then use **Echo** for repeats and **Room reverb** for the room tail. Your direct voice stays at the same level as you add either effect. At zero, the corresponding effect is silent. Roomtone also shapes the mic tone with a low cut and a presence lift, evens out quiet and loud singing so high notes stay clean, and adds a light stereo double that widens the voice. The host can mute the mic output at any time. Use **Disconnect iPhone** before handing the room to a different phone. Roomtone sends live mic audio over the local network and saves no recordings.

**Breath & clicks** adjusts live mic cleanup before the echo and reverb. It starts at 45%. Set it to 0% to turn off cleanup. Quiet breaths between phrases and isolated mouth clicks are reduced gently. Voiced notes and their fades get priority, so some mouth noise can remain during the singing itself.

Open **Mac mixer** on the paired iPhone to adjust the same mic, music, cleanup, echo, and reverb levels as the Mac. Changes sync in both directions. The phone’s main **Mute mic** button stops the phone from sending audio. **Mute Mac mic output** silences the room output and is reflected on both devices. Update both apps to enable the phone mixer.

## Local audio and key controls

Open a mono or stereo WAV, MP3, M4A, or AAC backing track from your Mac. **Key down** and **Key up** move the track by one semitone, up to six semitones in either direction. **Reset** returns to the original key. Key changes preserve the track’s tempo and work during playback.

Two example music videos are built into the Mac app: 我是機車少女 – Last Summer (月亮惹的禍) and 海豚刑警 – 安平之光. Select one under **Examples** in **Local audio**. The files are in `Host/Resources`. They add about 108 MB to the app and to the source folder, so don’t share the app or the archive with them inside.

### Download from YouTube

To change a YouTube song’s key or remove its vocals, download it first. Paste a link on the Mac and select **Download**. You can also use **Download** under the playing video, or **Download from YouTube** in **Local audio**. Roomtone saves an MP4 and any subtitles the uploader added in **Movies › Roomtone**. When it finishes, it opens the video in **Local audio**, unless a song is playing. Then **Play in Local audio** opens it.

Downloads use [yt-dlp](https://github.com/yt-dlp/yt-dlp) and ffmpeg. Install them with `brew install yt-dlp ffmpeg`. **Copy terminal command** copies the same download as a Terminal command, and the app finds files that command saves.

Local audio also opens MP4 videos. The picture plays muted and follows the track, so key changes and vocal removal still apply. Subtitles show as lyrics over the stage. Choose the language, or turn them off, with the lyrics menu. Roomtone also reads `.vtt`, `.srt`, and `.lrc` files saved next to any track with the same name, such as `Song.mp3` and `Song.lrc` or `Song.zh-TW.vtt`. Downloads save only the uploader’s subtitles, not YouTube’s automatic captions.

### Remove vocals

Under **Song key**, **Vocals** switches a local track between **Original**, **Demucs**, and **RoFormer**. Demucs and RoFormer are AI models that remove the singer on this Mac. The first time you choose one for a song, Roomtone makes that version and switches to it when it's ready. On an M1 Pro, Demucs takes about as long as the song and RoFormer 2–5 times as long. After that, switching is instant and keeps your place and key. RoFormer usually removes more of the voice. Demucs is faster.

Set it up once in Terminal. This downloads about 1 GB of Python packages, and each model downloads the first time it's used:

```bash
Tools/setup_vocal_remover.sh
```

The script needs [uv](https://docs.astral.sh/uv/). Karaoke versions are saved in `~/Library/Application Support/Roomtone/Stems`. Copy-protected files, such as Apple Music downloads, can't be processed.

## YouTube

Open **點歌** at the top of the paired iPhone or **YouTube** on the Mac. Type a song or artist. The catalog includes Jay Chou’s [晴天 (Sunny Day)](https://www.youtube.com/watch?v=KK6rwuGB0Ic) and [彩虹 (Rainbow)](https://www.youtube.com/watch?v=JUNgZDba-aM), and Crowd Lu’s [魚仔](https://www.youtube.com/watch?v=wVq6Ronsluw). These uploads are labeled as instrumental karaoke or vocal-removed backing tracks. Select a result to add it to the shared queue.

For other songs, **Search YouTube** opens a backing track search in your browser. Choose a video, paste its link into Roomtone, and select **Add to queue**. **Load video** opens a pasted link for immediate use in the embedded player.

### Search YouTube inside Roomtone

Both devices search YouTube without leaving the app. Press Return on the Mac, or tap **搜尋 YouTube 伴奏** on the iPhone. Roomtone adds “伴奏 KTV” to the search unless you already typed a karaoke word, and shows only videos that allow embedded playback. Select **Add** to queue a result, or the play button on the Mac to play it now. Songs show their YouTube titles in the queue on both devices.

Search uses the YouTube Data API key in `Shared/YouTubeAPIKey.swift`, which is built into both apps. Anyone with a copy of the apps or the source can read it, so keep the key restricted to YouTube Data API v3 in [Google Cloud Console](https://console.cloud.google.com/apis/credentials). To change the key, edit that file and rebuild both apps. If the value is empty, search falls back to opening YouTube in the browser.

Google allows 100 searches a day for each project, reset at midnight Pacific Time. Roomtone searches only when you ask and reuses results for a repeated search. When the searches run out, **Open in browser** still works.

Choose **播放第一首** on the iPhone or **Play first song** on the Mac. When the song finishes, choose **下一首** or **Next song** once to start the next track on the Mac. Both devices show the shared queue, and the Mac’s **Queue** button also lets you remove songs. The list lasts for the current Roomtone session. Use **Music level** for the video and **Mic level** for the live voice. If an upload blocks embedded playback, select **Open in YouTube** or choose a different upload.

Use **Local audio** for key changes. YouTube playback uses the official player. [YouTube Developer Policies](https://developers.google.com/youtube/terms/developer-policies)

## Requirements

- macOS 15 or later. The included Mac build supports Apple silicon and Intel Macs.
- iOS 18 or later. The iPhone app is provided as an Xcode target for local installation.
- Xcode 16 or later for source builds. Signing the iPhone target requires your own development team.

[Apple’s device setup instructions](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
