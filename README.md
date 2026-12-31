<p align="center"><img src="docs/icon.png" width="128" alt="Meeting Trans"></p>

<h1 align="center">Meeting Trans</h1>

<p align="center"><b>Live meeting captions in 34 languages.</b><br>
Download just the speech languages you use. Transcribe offline on macOS and Windows.</p>

## Download Meeting Trans v0.4.2

| Your computer | Direct download | Install |
| --- | --- | --- |
| Apple Silicon Mac, macOS 15 or later | **[Download DMG · 30 MiB](https://github.com/koryudev/meeting-trans/releases/download/v0.4.2/Meeting-Trans-0.4.2-macOS-arm64.dmg)** | Open the DMG, drag **Meeting Trans** to **Applications**, then open it there. |
| Windows 10 or 11, Intel/AMD x64 | **[Download ZIP · 91 MiB](https://github.com/koryudev/meeting-trans/releases/download/v0.4.2/Meeting-Trans-0.4.2-Windows-x64.zip)** | Extract the entire ZIP into a new folder and run `MeetingTrans.exe`. Keep the included files together. |

**First launch** — Open **Download languages** (**Tải ngôn ngữ** on Windows) and download the languages you need before starting a meeting. Speech models are separate downloads. For offline translation, download **HY-MT** (1.13 GB) as well.

**Updating** — Stop and save your meeting, quit the app, install the new version and reopen it. On Mac, choose **Replace** if prompted. When upgrading from v0.4.0, Mac users need to download their speech languages once more. Windows reuses installed TinyASR packs.

The Mac app is ad-hoc signed and has not been notarized by Apple. The Windows app is unsigned, includes .NET and has a Vietnamese interface.

[Release notes](https://github.com/koryudev/meeting-trans/releases/tag/v0.4.2) · [Windows guide](Windows/README.md) · [Hướng dẫn tiếng Việt](README.vi.md) · [Watch the 14-second demo](docs/demo.mp4)

![A question in Japanese, an answer in English, a Vietnamese reply and a recording you can replay.](docs/demo.gif)

Someone asks in Japanese if Friday still works for the release. A teammate answers in English. You want to check exactly what they said before you reply.

Meeting Trans keeps the original words above each Vietnamese translation. Type your reply in Vietnamese and get a Japanese or English draft you can copy. After the call, click a line to hear it again.

## Run it on your Mac

1. Open **New meeting → Download languages**. Search by language name or code. Click **Download** next to each language you want. The size includes any missing shared files. A first Vietnamese download is about 42.6 MB.
2. For a language that shares a downloaded pack, click **Enable** to reuse it. Click **Enabled** to disable a language and keep its files. **Auto** uses only enabled languages and skips detection when only one is enabled.
3. Click **Done**. Choose the spoken language for each input, then click **Start**. Opening the app, starting a meeting and choosing translation targets never trigger a model download.

For offline translation, open the translator picker and hover over the download icon for details. Click **Download HY-MT** for a one-time 1.13 GB download from Tencent on Hugging Face. Review the [model terms](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/blob/main/License.txt) before downloading. Tencent is not affiliated with or endorsing this independent project.

Enable Vietnamese to see the optional [BKAI Gipformer INT8 model](https://huggingface.co/bkai-foundation-models/bkai-gipformer-rs). The model and bundled [Rust engine](https://github.com/bkai-research/bkai-gipformer-rs) use CC BY-NC 4.0 for research and non-commercial use only. The model is based on GipFormer 1.5 by G-Group AI Lab. See `Contents/Resources/Gipformer/NOTICE` for attribution. To omit both, use `MEETING_GIPFORMER=0` and a fresh `MEETING_APP_PATH` when building.

To try a sentence without opening the microphone, select a translation provider and click **Translate a sample**.

## During a call

Meeting Trans v0.4.2 on macOS defaults to English. Use the globe in the sidebar to switch to Vietnamese. Open **Auto → EN + VI** and set **Source language** independently for the selected app or system audio and your microphone. Each defaults to Auto. For example, **EN/VI** means English from the app and Vietnamese from the mic. Use **Translate to** to choose one or more targets, including **More languages**. Translation targets do not require a speech pack.

| Audio source | What gets recorded |
| --- | --- |
| Application + mic | One running app and the microphone. Pick the app directly from **Audio source** in the sidebar. The list updates when apps open or close. A browser can include audio from other tabs. |
| System audio + mic | All system output, including notifications and other apps, plus the microphone. |
| Mic only | The default microphone only. |

Get permission to record. Grant microphone access and, for online meetings, system audio access when macOS asks. Click **Bắt đầu** to start and **Dừng** to finish.

Click the **Mic**, **App** or **System** meter during a meeting to stop recording and transcribing that source. Click again to turn it back on. The floating window has the same controls under **…**. These settings only affect Meeting Trans. To mute yourself for other participants, use your calling app. The clock keeps running even with all inputs off. Your choices survive pause and resume and reset when the meeting ends.

Under **Source language**, set the app or system audio and the microphone independently. Each starts on **Auto** and remembers your choice across launches. Selecting **VI** for **Mic** during an automatic turn applies Vietnamese to the current utterance and leaves completed lines intact. **Translate to** controls which translations appear. **Mic · VI → EN** means the microphone recognized Vietnamese and the translation is English.

**Mic filter** reduces microphone noise before recording and transcription. App and system audio stay unfiltered. If a selected app closes, Meeting Trans never switches to system audio automatically.

Before starting a meeting on macOS, open **Download languages → Vietnamese ASR** or the language menu. Choose **Auto** to prefer Gipformer when installed, **TinyASR** for TinyASR alone, or **Gipformer** to use the installed pack. The app remembers this setting for both system audio and the microphone. Gipformer refreshes Vietnamese captions locally about every 500 ms. TinyASR supplies the initial text while Gipformer starts and takes over if it falls behind. Each input gets one final line, preferring Gipformer when available. Its output is lowercase without punctuation. If it times out or returns no words, the app keeps TinyASR's text. This applies when you select **VI** or when Auto detects Vietnamese.

**Mở nổi** hides the main window and puts the captions above your meeting window. Scroll up in **Chat** to reread a line. If you switch to **Strip** and back, the conversation keeps your place as new captions arrive. Use the down arrow or **Back to live** to catch up.

<p align="center"><img src="docs/subtitles.png" width="680" alt="A Vietnamese sentence translated into English in the floating subtitle strip."></p>

In **Draft reply**, press **Enter** or click the translate icon in the editor to translate your draft. The app uses the last language you heard from the other side. Right-click the editor and select **Clear draft and translation** to discard both. You decide what to send. Spoken replies are recorded like any other speech.

Choose a language at the bottom left of **Draft reply** to use it for typed and spoken replies until you change it, select **Auto**, or start a new meeting.

Click **Export TXT** at the top of a live meeting or a meeting in **History**. Choose a location and click **Save**. The UTF-8 file includes timestamps, audio sources, original text and available translations. Uncheck **Include translations** to save only the original text. During a meeting, the export includes lines finalized at the time you clicked **Export TXT**. Draft replies and audio stay out of the file.

## What stays on your Mac?

[TinyASR](https://github.com/dkaraush/tinyasr) transcribes speech. [HY-MT1.5-1.8B](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF) translates it locally through [llama.cpp](https://github.com/ggml-org/llama.cpp). Recordings and transcripts live in `~/Library/Application Support/Meeting Trans/`. Typed drafts stay out of meeting history.

If you choose Google Translate Free, the text to translate goes to Google, including interim captions and drafts you submit for translation. Audio stays local. The free endpoint is unofficial and can be rate limited.

The demo uses synthetic voices and an illustrated call. The transcript, translations and replay controls come from the Mac app. Check names, dates and numbers against the recording before acting on them.

## Build from source on Mac

You need Xcode Command Line Tools, Python 3 and a recent Rust toolchain with Cargo. The default build excludes speech and translation weights.

```sh
git clone https://github.com/koryudev/meeting-trans.git
cd meeting-trans
./Scripts/build.sh
open "build/Meeting Trans.app"
```

For repeated development builds, set `MEETING_SIGN_IDENTITY` to the name or fingerprint of your Apple code-signing identity and reuse the same app path. The default ad hoc signature changes when the executable changes, so macOS may ask for recording permissions again.

The first build downloads runtime dependencies. Once you download the speech languages and optional translator in the app, you can use them offline. No API key is needed for local translation.

## Author

Made by [koryudev](https://github.com/koryudev).
