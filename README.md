# vlc-anki — Mandarin Player

A macOS video player for learning Mandarin, built on VLC's playback engine. Watch a show, look up
words beside it, get its subtitles as a clickable list, and turn any line into an Anki card with
the screenshot, the audio, pinyin, word meanings and an English translation.

![The player with the focus strip above the video and the subtitle list beside it](docs/images/lines.jpg)

## What it does

- **Plays what VLC plays**, with speed control, audio and subtitle tracks, and VLC-like keys.
- **Offline dictionary** beside the video: Chinese–English and Chinese–Chinese.
- **Subtitles from anywhere**: files, tracks inside the video, text **burned into the picture**
  (OCR), or the **audio** itself (speech recognition). Both run on your Mac, in the background.
- **Playlist**: drop a whole season into the sidebar. The videos play one after another while
  their subtitle files are made.
- **Clickable lines**: jump back to any moment, look up its words, or list every word in the show.
- **Anki cards** sent straight into Anki, and correctable before or after.
- **Study line by line**: replay, pause after each line, hide the subtitles to test your
  listening, and carry on where you stopped.
- **Knows what you know**: import words from your Anki decks and find lines with one new word.
- **Focus mode**: water, rain, noise or a lo-fi beat in the background, and timed watching with
  rests.

## Requirements

- An Apple Silicon Mac with **macOS 15** or later
- Xcode command line tools: `xcode-select --install`
- [Homebrew](https://brew.sh) packages: `brew install cmake ffmpeg xz`
- For cards: [Anki](https://apps.ankiweb.net) with the AnkiConnect add-on ([below](#connect-to-anki))

## Install

```sh
git clone https://github.com/lxaw/vlc-anki.git
cd vlc-anki
./build.sh --install
```

Then open **Mandarin Player** from your Applications folder. The first build downloads VLC's
libraries and the dictionaries into `vendor/` and compiles whisper.cpp there. It does not change
any VLC you already have. The app needs `ffmpeg` to stay installed.

## Using it

Open a video with **⌘O**, or drag it onto the window.

### Look up words

Type Chinese characters (simplified or traditional), pinyin (`nihao`, `ni3 hao3`, `nǐ hǎo`) or
English. Paste a sentence to see it split into words. Set **Definitions in** to 中文 for
Chinese–Chinese definitions, and click any word inside a definition to follow it.

| English definitions | Chinese definitions |
|---|---|
| ![English dictionary](docs/images/dictionary.jpg) | ![Chinese dictionary](docs/images/chinese.jpg) |

### Get the subtitles

Subtitle files and text tracks inside the video are picked up automatically. Otherwise, in the
**Words** tab:

- **Extract Burned-in Subtitles…** Drag a box around the subtitles, leaving logos outside. The
  yellow text shows what is read from the box. Press Return.

  ![Drawing a box around burned-in subtitles](docs/images/box.jpg)

- **Generate Subtitles from Audio** transcribes the speech with
  [whisper.cpp](https://github.com/ggml-org/whisper.cpp). The first time, it downloads a model of
  about 575 MB. Your video and audio never leave your Mac.

**In the background:** set *When a video opens without Chinese subtitles, get them in the
background* to **From the picture** (reuses your last box) or **From the audio**. Work starts as
soon as a video opens, without touching playback, and further videos wait their turn. The audio
option needs the model to have been downloaded once.

Results are saved beside the video as `<name>.zh.ocr.srt` or `<name>.zh.generated.srt`; existing
files are never replaced. If that folder cannot be written, they are kept in
`~/Library/Application Support/MandarinPlayer/subtitles/` and still found. On an M2 Max, reading a 24-minute episode from the picture took about 3
minutes, and transcribing the audio is faster.

### Playlist

The **Playlist** tab beside the video (⌘K) holds videos to play one after another. Its label shows
how many there are, and the playing one is marked.

<img src="docs/images/playlist.jpg" width="300" alt="The Playlist tab">

| Action | How |
|---|---|
| Add videos | Drop videos or folders on the tab, or press **Add Files…**. Dragging **several videos, or a folder**, onto the player adds them too |
| Play | Double-click a video. With nothing open, the first one added starts |
| Skip to the next | `N`. At the end of a video the next one starts by itself |
| Reorder | Drag a row |
| Remove | Select it and press Delete, or right-click. The same menu has **Clear Playlist** |

The list is kept between launches. Files that have since been moved or deleted are left out. A
folder contributes the videos directly inside it. Nothing starts by itself while a focus rest or
the end of a session is covering the video.

**Subtitles for the whole list.** Choose **The picture** or **The audio**. For the picture,
**Set Box…** marks the subtitles on one video; the same box is used for all of them, so add
together videos whose subtitles sit in the same place. Added videos then get their subtitles one
at a time, while you watch (without a box, they wait until it is drawn). Untick **Make subtitles
as videos are added** to start them yourself with **Start**. Videos that already have subtitles of
that kind are skipped, **Stop All** stops the work, and finished files are kept. Subtitles asked
for in the Words tab go first. For audio, the track labelled Mandarin (or Chinese) is used.

**Making cards later:** saved subtitles load at once into the **Lines** tab whenever a video is
played, so ＋ and `C` work immediately without reading or transcribing it again.

**File → Batch Subtitles…** (⌘B) shows the same list in a separate window.

![The batch window](docs/images/batch.jpg)

### Lines and words

The **Lines** tab lists each line with its time and follows playback.

| Action | How |
|---|---|
| Go back to that part and play it | Click the line |
| Look up the words in it | Book button |
| Make an Anki card | ＋, or press `C` while watching |
| Find your place after scrolling | **Current**, beside **Clear** |

**Current** moves the list to the line the video is at, without pausing or jumping the video. With
**Follow the video** ticked, the list then keeps following.

The **Words** tab lists every word in the subtitles, sorted by most used, order of appearance or
rarest.

![Every word in the subtitles](docs/images/words.jpg)

## Study line by line

| Key | Action |
|---|---|
| `R` | Replay the current line |
| `,` `.` | Previous / next line |
| `P` | Pause after each line (Space carries on) |
| `L` | Listening mode: hide the subtitles |
| `V` | While listening, peek at the current line |
| `N` | Next video: in the [playlist](#playlist), else the following one in the folder |
| `0` | Start from the beginning |

**Listening mode** hides subtitle tracks, covers burned-in subtitles with a bar, and blanks the
text in the Lines tab. The bar goes where this video's subtitles were read from; if that is not
known, you are asked to draw the box.

![Listening mode with the subtitles covered](docs/images/listening.jpg)

A video reopens where you left it, unless you were near the start or the end. When one that is
not in the playlist ends, press `N` for the next in its folder.

## Known words

Choose **Known Words…** in the Lines tab (or the Cards menu) with Anki open. The window shows how
far you have studied each deck. Select decks, choose which cards count, and click **Import**:

| Count | Words come from |
|---|---|
| Studied cards | Notes with a card that is no longer new |
| Mature cards | Notes with a card at an interval of three weeks or more |
| Every card | The whole deck, for material you already know |

![Importing known words deck by deck](docs/images/known.jpg)

Imports add up, and importing a deck again replaces its earlier import. **Remove Import** takes a
deck out; **Update All** reads them again (this also happens at launch, about once a day, if
Anki is open). Anki is only read, and the words are kept for when it is closed. For each note type
the app reads one field: `Hanzi`, `Simplified`, `Traditional`, `Chinese`, `Expression`,
`Sentence`, `Word`, `Front` or `Text`, else the first containing Chinese.

In the **Lines** tab, new words are orange, and you can list only lines with **new words** or with
exactly **1 new word**. In the **Words** tab, known words are dimmed and **New first** sorts the
others to the top. Names are not counted as new.

![New words highlighted in the subtitle lines](docs/images/newwords.jpg)

## Focus mode

The strip above the video holds the focus settings. `T` hides or shows it.

![The focus strip](docs/images/focus.jpg)

### Background sound

Choose **Flowing water**, **Rain**, **Brown noise** or a **Lo-fi beat**, and set its volume with
the slider beside it. `B` turns the last choice on and off. The video's volume and mute do not
affect it, and it is never recorded into card audio.

These sounds are generated by the app, as short loops of under a minute, so nothing has to be
downloaded or licensed. For real recordings or your own lo-fi tracks, pick **Choose Audio…** from
the same menu and select files or a folder (MP3, M4A, WAV, AIFF, FLAC and others). They play in
turn and start over.

### Timed watching

Set the length of each **Watch** (minutes), of each **Rest** (seconds) and how many times to
**Repeat**, then press **Start**. The defaults are 20 minutes, 20 seconds and 3 times.

- The round and the time left show in the strip.
- At each rest the video pauses and is covered, a chime sounds and a countdown runs. Another chime
  brings you back, and the video resumes if it was playing. **Return** skips a rest.
- After the last round the video pauses and the session ends.
- The timer counts clock time, including while the video is paused for looking up words. Use
  **Pause** for a real interruption. Time asleep is not counted.

![A rest between rounds, with its countdown](docs/images/rest.jpg)

## Connect to Anki

1. Install and open [Anki](https://apps.ankiweb.net).
2. In Anki, choose **Tools → Add-ons → Get Add-ons…**, enter the code **`2055492159`**
   ([AnkiConnect](https://ankiweb.net/shared/info/2055492159)), and restart Anki.
3. Keep Anki open. By default AnkiConnect listens only on your own computer (`127.0.0.1:8765`).
4. In the player, make cards with `C` or ＋, then click **Send to Anki…** in the Lines tab.
5. Choose a deck, or type a new name, and click **Send**.

<img src="docs/images/send.jpg" alt="Choosing a deck" width="420">

If sending stalls while Anki is in the background, see the macOS notes on the
[add-on page](https://ankiweb.net/shared/info/2055492159).

### The cards

Each line becomes one note with two cards: **reading** (screenshot and sentence on the front) and
**listening** (audio only on the front).

| Reading card, front | Listening card, back |
|---|---|
| ![Front of a reading card](docs/images/card-reading-front.jpg) | ![Back of a listening card](docs/images/card-listening-back.jpg) |

<sub>The English sentence in this picture is a sample. In the app it comes from Apple's translator.</sub>

Characters are coloured by tone. Sending a line again does not duplicate it.

### Correct a card

Click the tick beside a line (or the paper plane, once sent) to fix its text, move the start or
end of its audio in steps of 0.1 s, and listen to the result.

<img src="docs/images/editor.jpg" alt="Correcting a card" width="420">

The audio, picture, pinyin, word table and translation are made again as needed. For a card
already in Anki you are asked first; only the affected fields are written and its review history
is kept. A text correction is also saved to subtitle files this app made, never to your own.

### Translation

Sentences are translated on your Mac by Apple's translator, which needs the languages downloaded
once. Accept the download when macOS asks, or add **Chinese (Simplified)** and **English** under
**System Settings → General → Language & Region → Translation Languages**. Cards still waiting
for a translation get one when you send them. For notes already in Anki, use
**Cards → Add Missing Translations in Anki**, which fills only empty English fields.

### Your own note type

If you have no suitable note type, the app creates one called **Mandarin Player**. A note type
called **MediaCard** is used instead if it has all the fields below. To use another one:

```sh
defaults write local.mandarin-player ankiNoteType "My Note Type"
```

It needs these fields (existing note types are never changed):

| Field | Content |
|---|---|
| `Hanzi` | The sentence |
| `Hanzi Colored` | The sentence as HTML, with `mcg-tone1`–`mcg-tone4` classes |
| `Pinyin` | Pinyin with tone marks |
| `English` | Translation |
| `Audio` | The show's audio, as `[sound:…]` |
| `Image` | Screenshot |
| `Extra Info` | Table of words, pinyin and meanings |

Without AnkiConnect, **Cards → Export Cards to a File…** writes an `.apkg` with its own
listening-only note type. For burned-in subtitles, first tick **Hide burned-in subtitles on card
pictures**, so that its front does not show the answer.

## Keys

| Key | Action |
|---|---|
| Space (while typing, use ⌘P) | Play / pause |
| ← → (with Shift: 1 s) | Back / forward 5 s |
| ↑ ↓ | Volume |
| `[` `]` `=` | Slower / faster / normal speed |
| `G` `H` | Subtitles earlier / later |
| `M` | Mute |
| `F` or double-click | Full screen |
| ⌘F or `/` | Search the dictionary |
| Esc (in an empty search box), or click the video | Return to the player keys |
| ⌘K / ⌘B | [Playlist](#playlist): sidebar tab / separate window |
| ⌘D | Show / hide the sidebar |
| ⌘L / ⌘J | Words / Lines tab |
| ⌘E | Definitions in English / Chinese |
| `C` | Make an Anki card from the current line |
| ⌘⇧E | Send cards to Anki |
| `R` `,` `.` `P` `L` `V` `N` `0` | [Study line by line](#study-line-by-line) |
| `B` | [Background sound](#focus-mode) on / off |
| `T` | Show / hide the focus strip |

## How the code is organised

| Folder | Contents | Start here to change |
|---|---|---|
| `Sources/App` | Window, menus, preferences | Shortcuts and layout |
| `Sources/Player` | libVLC wrapper, video view, subtitle box | Playback |
| `Sources/Dictionary` | Search, pinyin, word splitting, definitions | Dictionaries |
| `Sources/Subtitles` | Parsing, OCR, speech recognition, the job queue, the playlist and batch window, word and line lists | `BurnedSubtitleExtractor.swift`, `Transcriber.swift` |
| `Sources/Study` | Line controls, listening mode, resume, card editor, known words | `StudyController.swift`, `KnownWords.swift` |
| `Sources/Focus` | Background sounds, timed watching, the focus strip | `SoundSynth.swift`, `Timebox.swift` |
| `Sources/Anki` | Note type, AnkiConnect, `.apkg`, saved cards, translation | `AnkiNoteType.swift` for card design |
| `tools`, `fetch-deps.sh`, `build.sh` | Downloads, data conversion, app packaging | Versions of VLC and models |

It is plain Swift compiled by `build.sh`, with no Xcode project and no Swift package dependencies.

```sh
./test.sh      # dictionary, subtitle, card-text, timer and sound tests
```

## Limits

- One video plays at a time. The playlist plays in order, with no shuffle or repeat.
- A word counts as known if it appears in an imported note. Word splitting and OCR mistakes can
  make a line seem to have new words.
- OCR can misread white text on bright backgrounds. Speech recognition often gets names wrong.
- Pronunciation follows the word a character is in. For words with several readings, one usual
  reading is assumed.
- Machine translation of a single subtitle line can miss context.
- The Chinese–Chinese dictionaries come from Taiwan, so some usage and pronunciations differ from
  mainland China.

## Credits and licences

The source code in this repository is under the [MIT License](LICENSE). The build downloads these
separate works, which keep their own terms:

| Component | Licence |
|---|---|
| [VLC / libVLC](https://www.videolan.org/) | LGPL / GPL |
| [CC-CEDICT](https://cc-cedict.org/), published by MDBG | CC BY-SA 4.0 |
| 两岸词典 (中华语文大辞典), © 中华文化总会, via [moedict](https://github.com/g0v/moedict-data-csld) | CC BY-NC-ND 4.0, granted to the moedict project |
| 重编国语辞典修订本, © Taiwan Ministry of Education, via [moedict](https://github.com/g0v/moedict-data) | CC BY-ND 3.0 TW |
| [jieba](https://github.com/fxsjy/jieba) word frequencies | MIT |
| [whisper.cpp](https://github.com/ggml-org/whisper.cpp), the Whisper model and Silero VAD | MIT |

A **built app** contains VLC's GPL parts and dictionary data that forbids modified or commercial
redistribution, so build it for your own use and check these terms before sharing a build.

Screenshots show *Detective Conan* (名探偵コナン / 名侦探柯南), © Gosho Aoyama / Shogakukan, YTV,
TMS. They only illustrate the software, are not covered by this repository's licence, and imply
no affiliation. No video is included. The dictionary text visible in screenshots belongs to the
works above. This project is not affiliated with VideoLAN or Anki.
