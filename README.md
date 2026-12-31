<p align="center"><img src="docs/icon.png" width="128" alt="Meeting Trans"></p>

<h1 align="center">Meeting Trans</h1>

<p align="center"><b>Follow Japanese and English meetings in Vietnamese.</b><br>
Live captions, replies and replay on your Mac. Works offline by default.</p>

![A question in Japanese, an answer in English, a Vietnamese reply and a recording you can replay.](docs/demo.gif)

<p align="center"><a href="docs/demo.mp4">Watch the 14-second demo</a> · <a href="https://github.com/koryudev/meeting-trans/releases/download/v0.3.0/Meeting-Trans-0.3.0-Windows-x64.zip">Windows x64 ZIP</a> · <a href="Windows/README.md">Windows guide</a> · <a href="README.vi.md">Hướng dẫn tiếng Việt</a></p>

Someone asks in Japanese if Friday still works for the release. A teammate answers in English. You want to check exactly what they said before you reply.

Meeting Trans keeps the original words above each Vietnamese translation. Type your reply in Vietnamese and get a Japanese or English draft you can copy. After the call, click a line to hear it again.

## Run it on your Mac

[Download for Apple Silicon](https://github.com/koryudev/meeting-trans/releases/latest) · macOS 15 or later

Open the DMG and drag Meeting Trans to Applications. The app is ad-hoc signed and has not been notarized by Apple. On first launch, choose **Tải HY-MT** for a one-time 1.13 GB download from Tencent on Hugging Face, or **Chỉ chép lời** for local transcription only. Review the [model terms](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/blob/main/License.txt) before downloading. Tencent is not affiliated with or endorsing this independent project.

### Build from source

You need Xcode Command Line Tools, Python 3 and a recent Rust toolchain with Cargo. Set `MEETING_EXTERNAL_HYMT=1` with a fresh app path to build without bundled translation weights.

```sh
git clone https://github.com/koryudev/meeting-trans.git
cd meeting-trans
./Scripts/build.sh
open "build/Meeting Trans.app"
```

The first build downloads the speech models, the 1.13 GB translation model and its runtime. Once built, you can disconnect from the internet. No API key is needed for local translation.

To try a sentence without opening the microphone, click **Dịch thử**. The interface is in Vietnamese.

## During a call

The macOS source build after v0.3.0 defaults to English. Use the globe in the sidebar to switch to Vietnamese. Open **Auto → EN + VI** and set **Source language** independently for the selected app or system audio and your microphone. Each defaults to Auto. For example, **EN/VI** means English from the app and Vietnamese from the mic. Use **Translate to** to select any combination of English, Vietnamese, Japanese, Chinese and Korean.

| Audio source | What gets recorded |
| --- | --- |
| Application + mic | One running app and the microphone. Pick the app directly from **Audio source** in the sidebar. The list updates when apps open or close. A browser can include audio from other tabs. |
| System audio + mic | All system output, including notifications and other apps, plus the microphone. |
| Mic only | The default microphone only. |

Get permission to record. Grant microphone access and, for online meetings, system audio access when macOS asks. Click **Bắt đầu** to start and **Dừng** to finish.

**Auto → EN + VI** lets you select one or more caption languages. **Lọc mic** reduces microphone noise before recording and transcription. App and system audio stay unfiltered. If a selected app closes, Meeting Trans never switches to system audio automatically.

**Mở nổi** hides the main window and puts the captions above your meeting window. Switch between a subtitle strip and a conversation view. Scroll up to reread a line, then use the down arrow to catch up.

<p align="center"><img src="docs/subtitles.png" width="680" alt="A Vietnamese sentence translated into English in the floating subtitle strip."></p>

**Soạn câu trả lời** translates a typed draft into the last language you heard from the other side. You can also pick Japanese, English, Chinese or Korean yourself. You decide what to send. Spoken replies are recorded like any other speech.

## What stays on your Mac?

[TinyASR](https://github.com/dkaraush/tinyasr) transcribes speech. [HY-MT1.5-1.8B](https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF) translates it locally through [llama.cpp](https://github.com/ggml-org/llama.cpp). Recordings and transcripts live in `~/Library/Application Support/Meeting Trans/`. Typed drafts stay out of meeting history.

If you choose Google Translate Free, the text to translate goes to Google, including interim captions and drafts you submit for translation. Audio stays local. The free endpoint is unofficial and can be rate limited.

The demo uses synthetic voices and an illustrated call. The transcript, translations and replay controls come from the Mac app. Check names, dates and numbers against the recording before acting on them.

## Author

Made by [koryudev](https://github.com/koryudev).
