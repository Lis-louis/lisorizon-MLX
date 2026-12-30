<p align="center">
  <img src="Assets/app-icon.png" width="128" alt="lisorizon-MLX icon">
</p>

<h1 align="center">lisorizon-MLX — local AI that protects your Mac first</h1>

<p align="center">
  <b>English</b> | <a href="README.ja.md">日本語</a>
</p>

<p align="center">
  A native macOS app that runs AI models on your own Mac.<br>
  When your Mac gets hot, the AI slows itself down.
</p>

---

## Features

- **Protection first**: slows the AI as the chip heats up, and pauses it if the chip gets too hot.
- **More than heat**: also pauses for high swap use, critically low memory, or low battery.
- **Doesn't hold on to memory**: unused models are unloaded after 10 minutes, and right away when macOS reports memory pressure or the Mac starts writing to swap.
- **Always on**: choose from three protection levels. Basic protection can't be turned off.
- **Chat**: talk to an AI that runs on your Mac. Chats are saved, searchable, and can be resumed.
- **Agent**: the AI uses tools to help with everyday tasks: calculations, organizing files, Calendar and Reminders, and web search. It always asks before changing things.
- **Work mode**: pick a folder and the AI reads and edits its files and runs commands. Commands run in a macOS sandbox.
- **Skills**: step-by-step guides (SKILL.md, the same format as Claude skills). The AI reads a matching one by itself, or type `/name` to call one.
- **Undo and redo**: regenerate a reply, edit and resend a message, and put back files the AI changed with its tools.
- **Projects, schedules and hooks**: group chats with their own instructions, files and model; ask the AI at a set time; run your own commands before or after a tool.
- **MCP**: external tools over a command or an address (HTTP), with headers and environment variables.
- **Create images and short videos**: make images from text, change an image you have, or make a short silent clip, entirely on your Mac. From its own screen, in a chat, or over the API.
- **Answer from your documents**: choose folders, and the AI finds the matching passages and names the file they came from.
- **Teach a style**: train a small add-on (LoRA) from example answers. The original model stays unchanged.
- **Teach an image style**: give images in one style, then create new images in it.
- **Export and voice**: export a chat as Markdown; type with macOS Dictation.
- **Conversation length that fits your memory**: the limit comes from your memory and the model, and grows for work. Near the limit, earlier messages are summarized.
- **CLI**: use `lisorizon` in Terminal to chat, work, and manage models. It goes through the app's API, so protection still applies.
- **Settings**: open with ⌘,. Everything starts at the recommended values, with **Restore recommended** for each section. The app and the CLI share the same settings.
- **Models**: download from Hugging Face, or choose a folder you already have.
- **Works with other apps**: an OpenAI-compatible API, available only on this Mac.
- **Many apps, many models**: loads the model an app asks for and swaps models within a memory limit. Requests that arrive together are handled in turn.
- **Tool calls and images**: supports OpenAI-style `tools` and images (`image_url` data URLs).
- **Per-app keys and priority**: choose which apps go first, and optionally refuse apps without a key.
- **English and Japanese**: follows your Mac's language, or choose one in **Settings → General** (or the lisorizon-MLX menu). It changes right away.
- **Native**: made with Swift, SwiftUI and [MLX](https://github.com/ml-explore/mlx-swift). Light and dark.

This app is in development.

## Requirements

- A Mac with Apple silicon
- macOS 15 or later
- To build: Xcode (Swift 6.2 or later) and the Metal Toolchain

## Install

| Your computer | Download | Size |
|---|---|---|
| Mac (Apple silicon, macOS 15 or later) | [**lisorizon-MLX-0.9.0.zip**](https://github.com/Lis-louis/lisorizon-MLX/releases/download/v0.9.0/lisorizon-MLX-0.9.0.zip) | about 42 MB |

[What's new](https://github.com/Lis-louis/lisorizon-MLX/releases/latest) · [Earlier versions](https://github.com/Lis-louis/lisorizon-MLX/releases)

1. Download the ZIP from the table above.
2. Open the ZIP and move `lisorizon-MLX.app` to Applications.
3. Open the app.

> The app is not notarized by Apple, so macOS blocks it the first time.
> If you trust where you got it, go to **System Settings → Privacy & Security → Open Anyway** ([Apple's guide](https://support.apple.com/en-us/102445)).
> Macs managed by a company or school may not allow this. You can also build it from source.

To check that your download is intact, compare the result of `shasum -a 256 <file>` (Mac) with `SHA256SUMS.txt` on the [release page](https://github.com/Lis-louis/lisorizon-MLX/releases/latest).

**Updates**: once a day the app asks GitHub for the latest version (it sends only the app's name and version).
A new version is downloaded in the background. When it is ready, you get a Mac notification and an **Update** button at the bottom of the sidebar; click it to install the new version and reopen the app. Your settings, chats and models stay.
If the AI is answering, training, or making images or videos, the update waits until that finishes. If you don't click, it is installed the next time you quit the app. Downloads are used only after their update signature is verified.
You can turn automatic downloads off, or check right away, in **Settings → General** (or **lisorizon-MLX → Check for Updates…**).
Versions up to 0.8.7 don't have this, so replace the app in Applications by hand once. Apps you build yourself only tell you about new versions.

To uninstall, quit the app and move it to the Trash. Models you downloaded stay in your model folder
(by default `~/Library/Application Support/lisorizon-MLX/models`), so delete that folder too if you don't need them.

## Usage

1. Click **Models** at the bottom left, enter a name such as `mlx-community/Qwen3-4B-4bit`, and click **Start**.
   If you already have models, click **Choose folder…**.
2. Click **Use** next to a model.
3. Type a message and click **Send**.

Models larger than **Memory for models** (70% of your Mac's memory by default) can't be selected.
Within that limit you can load several models at once. Choose the chat model at the top.
Click **Unload** to free the memory a model uses.

Use the **…** menu next to a model to choose whether it reads images (**Automatic** by default: yes if the model has an image part).

### Chats

- Chats are saved automatically and listed on the left. Right-click to rename or delete. Search with the field above.
- Attach text, PDF and image files with the paperclip button, or drop them on the chat.
- The meter at the top right shows the conversation length (tokens) and the limit.

### Agent (tools)

With a model that supports tool calling (Qwen3, gpt-oss, Gemma and others), the AI can use tools.

| Tool | What it does | Before use |
|---|---|---|
| Time, calculator | Today's date, exact math | Doesn't ask |
| Files | List, read, search, write, edit, move, make folders | Reading doesn't ask; changes ask |
| Calendar, Reminders | Read and add events and reminders | Asks (and macOS asks for access the first time) |
| Clipboard | Read and copy | Asks |
| Web | Search and read pages (off by default) | Turning it on counts as permission |
| Create images | Makes a new image and shows it in the chat (only when an image model is installed) | Doesn't ask |
| Create videos | Makes a short clip and shows it in the chat (only when a video model is installed) | Doesn't ask |
| Search documents | Finds matching passages in the folders you chose in **Settings → Library** | Doesn't ask |
| Remember | Save something about you for future chats | Always asks |
| MCP | External tools you add in Settings | Asks unless the tool is marked read-only |

- In everyday chats, the AI can read and change files only inside the folders you add in **Settings → Agent**.
- Choose what runs without asking: **Always ask (recommended)**, **Auto-edit files**, or **Full auto**. You can also change it per chat.
- Each tool use is recorded in the chat, including the diff of any file change.

### Creating images and videos

Click **Create** at the top of the sidebar. The first time, download the image model there ([FLUX.2 klein 4B](https://huggingface.co/black-forest-labs/FLUX.2-klein-4B), 7 GB, Apache-2.0). An interrupted download continues where it left off.

- Describe the image, choose a shape and how many, and click **Create** (⌘Return). Add a **Source Image** to have it changed as you describe.
- The model uses memory only while it works. If memory is short, unused chat models are unloaded first and load again when you next chat.
- Protection applies: the app checks the temperature after every drawing step and rests or pauses if needed.
- Images are saved in `~/Library/Application Support/lisorizon-MLX/media`, with a metadata mark that they were made by AI. Nothing is sent outside your Mac.
- For a video, choose **Video** at the top. The first time, download [FastWan2.2 5B](https://huggingface.co/FastVideo/FastWan2.2-TI2V-5B-FullAttn-Diffusers) (7.9 GB). It makes silent clips of 1 to 5 seconds at 832×480 or 1280×704, from text or starting from an image. English descriptions work best.
- Videos take time. On an M6 with 24 GB, a 2-second 480×832 clip took about 1 minute, a 3-second 832×480 clip about 4.5 minutes, and a 5-second 1280×704 clip about 15 minutes, including pauses to cool a hot chip. The screen shows an estimate without those pauses before you start. Fine distinctions, such as dog breeds, often come out wrong. Chats wait while a video is being made.
- If making something ever needs far more memory than expected, the app stops it at once to protect your Mac.

### Answering from your documents

In **Settings → Library**, add the folders to search. The first time, download the small embedding model shown there ([Qwen3 Embedding 0.6B](https://huggingface.co/mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ), 0.4 GB, Apache-2.0). Then ask in a chat as usual.

- It reads text and Markdown, Word (.docx), RTF, CSV and PDFs that contain text. Only files that changed are read again.
- The index stays on your Mac. It can still answer wrongly, so check the file it names for anything important.

### Teaching a way of answering

Click **Training** in the sidebar, add examples, choose a base model and click **Start Training**.

- Examples are a JSONL file, one `{"prompt":"…","completion":"…"}` per line, or chats you pick yourself. You need at least 10; 50 or more work best.
- Training is for tone and format. To answer from facts, use **Settings → Library** instead.
- The app sets aside some examples to check progress, stops when the result gets worse, and keeps the best point. If it is interrupted, you can continue later.
- Compare answers before and after, then click **Use**. The result appears in your models as `model+name`. A model that also reads images reads text only when used this way.
- Examples and results never leave your Mac. The trained model may repeat what is in the examples, so leave out personal information.

### Teaching an image style

Choose **Image style** at the top of **Training**. The first time, download the training parts ([FLUX.2 klein base 4B](https://huggingface.co/black-forest-labs/FLUX.2-klein-base-4B) and Qwen3 4B, 10.2 GB in total, Apache-2.0). Creating images also needs FLUX.2 klein 4B.

- Add 5 to 100 images in one style (10 to 20 work well) and describe briefly, in English, what each one shows. A `.txt` with the same name is read as the description.
- The **trigger word** is a made-up word that calls up the style.
- Pick the finished style under **Style** when you create images. You can also change its strength.
- On an M6 with 24 GB, training on 10 images for 200 steps took about 20 minutes, including pauses to cool the chip, and used about 11 GB of memory. Chats wait while it trains. If you stop, you can continue later.
- Training uses the center square of each image at 256×256, so it does not suit fine patterns or exact likenesses of a person or object.
- Use images you have the rights to. Images and results never leave your Mac.

### Work mode

Click and hold the **New Chat** button (or press ⇧⌘N), then pick a folder to give the AI tasks in that folder.

- The AI reads files in the folder, edits them, and runs commands to check its work.
- Commands run in a macOS sandbox. They can write only to the work folder and temporary folders, and can't use the network by default.
- If the folder has an `AGENTS.md`, the AI follows its instructions.
- Choose **Review changes** from the **…** menu to have the uncommitted changes (git diff) reviewed.

### Conversation length limit

- **Automatic (recommended)**: set from the model's shape and the memory left. Chats use up to 32k tokens; work mode and requests from other apps use as much as memory allows.
- **Set it myself**: choose a number in **Settings → Chat**. It never goes over the memory-based limit.
- Near the limit, earlier messages are summarized (you can also do this now from the **…** menu).
- Protection still applies to long chats: the AI slows down or pauses if heat or swap rises.

### Settings

Open with ⌘,. Sections: General, Protection, Models, Chat, Agent, Web, API and CLI. Everything starts at the recommended values.
Settings are saved in `~/Library/Application Support/lisorizon-MLX/config.json` and shared by the app and the CLI.

- **Chat**: length limit, reply length, temperature, custom instructions, memory (view and delete items), saving chats
- **Agent**: tools on or off, approval, each tool on or off, allowed folders, network and time limit for commands, MCP
- **Web**: web search on or off (off by default); DuckDuckGo, Brave Search API or SearXNG

## CLI

The `lisorizon` command for Terminal is set up by default: open the app from your Applications folder and it places a link in `/usr/local/bin`.
If your Mac's password is needed, the app asks once. You can install or remove the command later in **Settings → CLI** (once removed, it is not installed again).
The AI runs through the app's API, so protection, memory limits and queueing all apply. If the app isn't running, it starts without a window.

```sh
lisorizon                              # chat in the terminal
lisorizon "Plan my day"                # ask once
lisorizon agent                        # work in the current folder
lisorizon exec --work "Fix the tests"  # run one task
git diff | lisorizon "Explain this change"
lisorizon resume                       # list saved chats (lisorizon resume <id> to continue)
lisorizon models                       # list models (also pull, load, unload)
lisorizon status                       # protection and model status
lisorizon config set chat.temperature 0.5
lisorizon help                         # all commands
```

- In a chat, use `/help`, `/model`, `/approval`, `/review`, `/compact`, `/attach`, `/skills`, `/export`, `/lang`, `/suggest` and more. Type `/name` to use a skill.
- The input box stays at the bottom of the terminal. You can type while lisorizon is answering: Enter queues the message and sends it when the answer ends. Esc (or Ctrl-C) stops a reply; press Ctrl-C twice to quit. Scroll back with the mouse wheel or PgUp/PgDn. shift+tab switches between chat and work mode. Permission questions are answered in the box with ↑↓ and Enter.
- Before sending, lisorizon may suggest one of your installed models that suits the request better (for example a bigger one for building something). Turn this off with `/suggest off`.
- In work mode, lisorizon keeps going until the task is finished, and picks up tool calls that small models write as text. A built-in `build` skill guides it through making a program from start to finish.
- Use `--approval ask|auto-edit|full-auto` for approval, `-m` for the model, and `-p` for a settings profile (`profiles` in the config).
- Without a terminal (for example in a pipe), actions that need approval are denied.

## Protection

| Level | Starts slowing | Slowest at | Pauses at | Pauses at swap | Pauses on battery below |
|---|---|---|---|---|---|
| Gentle | 70℃ | 82℃ | 85℃ | 2 GB | 30% |
| **Balanced** (default) | 75℃ | 85℃ | 90℃ | 4 GB | 20% |
| Faster | 88℃ | 94℃ | 95℃ | 4 GB | 10% |

- The app checks your Mac about once a second.
- After a pause, it waits for things to recover, then restarts slowly.
- It also pauses when macOS reports serious heat or critically low memory.
- Unused models are unloaded after the time set in Settings (10 minutes at first). They load again when you send the next message.
- Models are unloaded right away when macOS reports memory pressure, when the Mac wrote to swap in the last 5 seconds, or when swap grows by 1 GB after loading.
- A model that uses 40% or more of your Mac's memory runs alone: other models are unloaded before it loads, and none load next to it. This is part of basic protection and can't be changed.
- If swap or memory stays in trouble for 30 seconds, all models are unloaded.
- Even within the memory limit, a model isn't loaded when other apps leave too little free memory (less than the model plus 2 GB).
- When memory is low, new models are not loaded.

### Measured example

| | No protection | Balanced |
|---|---|---|
| Chip temperature after 2 minutes | 80.8℃ | **75.8℃** |
| Tokens per second | 33.4 | 29.6 |

Averages of three 180-second runs on one Mac, with one model (gpt-oss 20B, 11 GB). Your results will differ.

### Freeing memory

When a model needs more memory than is free, lisorizon closes unused programs first and then loads it (Settings › Memory).

- **Allowed to close**: items on this list are closed automatically and on API requests (a quit signal, then a force quit if they do not stop)
- **Old browser tabs**: only if you turn it on, tabs not viewed for the longest are closed first, and only as many as needed (Google Chrome, Microsoft Edge and Brave; off by default, and macOS asks for permission when you turn it on)
  - The selected tab in each window, Incognito windows and sites to keep (calls, music, video and so on) are never closed. If closing tabs frees no memory, it stops there
  - Reopen closed tabs in Settings › Memory. The list stays on this Mac (up to 500)
  - Pinned tabs and half-filled forms cannot be detected. Add sites you want to protect to Sites to keep
- **Unused apps**: only if you turn it on, apps are asked to quit normally, longest unused first (they ask about unsaved documents). Apps working in the background, such as playing audio or exporting, are left alone
- **Other apps**: only when you press Close in the list in Settings
- **Never closed**: system items, the app in front, other users' or administrator items, lisorizon itself, and the never-close list (terminal and editor apps are on it from the start)

You get a notification when something is closed.

## API

Turn on **Allow other apps**, then use this address. The setting is kept the next time you open the app.

```
http://127.0.0.1:8081/v1
```

| Path | What it does |
|---|---|
| `GET /v1/models` | Lists the models you can use (`loaded` tells whether each is loaded) |
| `POST /v1/chat/completions` | Chat, with `stream`, `tools` and images |
| `POST /v1/embeddings` | Turns text into vectors with an embedding model (OpenAI format; `input` is a string or up to 256 strings) |
| `POST /v1/images/generations` | Makes images with an image model (OpenAI format; returns base64 PNG) |
| `POST /v1/videos` | Starts making a video and returns at once (OpenAI format) |
| `GET /v1/videos`, `GET /v1/videos/{id}` | Your app's videos, and the status of one |
| `GET /v1/videos/{id}/content` | The finished video (MP4) |
| `DELETE /v1/videos/{id}` | Stops or deletes a video |
| `GET /api/v1/status` | Protection state, each model's state, and how many requests are waiting |
| `POST /api/v1/models/load` | Loads a model (`{"model": "name"}`) |
| `POST /api/v1/models/unload` | Unloads a model (all models if `model` is left out) |
| `GET /api/v1/memory` | Free memory, and the running items on the "allowed to close" list |
| `POST /api/v1/memory/reclaim` | Closes items on the "allowed to close" list to free memory (`{"need_gb": 2}` closes only what is needed; leave it out to close them all). Never closes other apps |
| `POST /api/v1/web/search` | Searches the web with the provider set in Settings (`{"query": "..."}` → `results` with `title`, `url`, `snippet`). Returns 403 `web_disabled` when web access is off |
| `POST /api/v1/web/fetch` | Reads a public web page as text (`{"url": "https://..."}` → `text`). Addresses inside this Mac or your home network are refused |
| `POST /api/v1/models/pull` | Downloads a model from Hugging Face (`{"model": "author/name"}`; progress is in `download` in the status) |

```sh
curl http://127.0.0.1:8081/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"gemma-4-e4b-it-4bit","messages":[{"role":"user","content":"Hello"}],"max_tokens":100}'
```

- **Choosing a model**: put a name from the model list (the folder name) in `model`. If it isn't loaded, it is loaded.
  If memory is short, models that haven't been used for a while are unloaded; if every model is in use, the request waits.
  Without `model`, the most recently used model answers. Turn off **Load models by the name in the request** to use loaded models only.
- **Requests at the same time**: replies are made one at a time so the GPU isn't shared. Waiting requests go in priority order, then in arrival order.
- **Tool calls**: `tools` and `tool_choice` (`auto` or `none`) work. `tool_calls` in replies and `role: "tool"` results use the OpenAI format.
- **Images**: put a data URL in `image_url` (base64 PNG, JPEG, WebP or GIF, up to 20 MB each). Files on this Mac and web images are not read. Only models loaded with image support can read them.
- **Thinking**: `reasoning_effort` (`low`, `medium`, `high`) and `chat_template_kwargs` (for example `{"enable_thinking": false}`) are passed to the model's template. When streaming, thinking is sent as `reasoning_content`.
- **Conversation length**: the limit comes from the model and memory (`context` in the status). Over the limit, a 400 with `code` `context_length_exceeded` is returned.
  Add `"lisorizon_task": "chat"` to use the smaller chat limit.
- **Port**: change it in **Settings → API**.
- **Embeddings**: download an embedding model (for example `mlx-community/Qwen3-Embedding-0.6B-4bit-DWQ`) and call `POST /v1/embeddings`.
  A model counts as an embedding model when its folder has sentence-transformers files (`modules.json`, `1_Pooling`), when `config.json` lists only `…Model` architectures, or when its folder name contains `embed`.
  Embedding models are small, so they stay loaded next to a large model instead of replacing it. Vectors are normalized to length 1.
  `dimensions` shortens them (and normalizes again), and `encoding_format: "base64"` returns little-endian float32. The status shows `kind` (`chat`, `embedding`, `image` or `video`) for each model.
- **Creating images**: `prompt`, `size` (`"1024x1024"`; each side 256 to 1536 in steps of 16, up to 1,048,576 pixels in total), `n` (1 to 4), and `model` if you want to name it.
  Two additions to the OpenAI format: `seed` (the same seed makes the same image) and `image` (a data URL to change). Only `b64_json` and PNG are supported. The app needs permission to load models. Images made over the API are not kept on this Mac.
  To use a trained style, add `style` (its name) and `style_strength` (0 to 2, normally 1).
  To get the model over the API, pull `FLUX.2-klein-4B`.
- **Creating videos**: `prompt`, `seconds` (1 to 5), `size` (`832x480`, `480x832`, `1280x704` or `704x1280`), `seed`, `model`, and `input_reference` (a `data:` URL of a PNG or JPEG to start from). Poll `GET /v1/videos/{id}` until `status` is `completed` (or `failed`), then get `/content`.
  An app sees only its own videos, can have up to 4 waiting, and finished videos are deleted after 1 hour. To get the model over the API, pull `FastWan2.2-TI2V-5B`.

### Per-app keys

In **Settings → API** you can create a key for each app. A key is shown only once (the app stores only its SHA-256).

```sh
curl http://127.0.0.1:8081/v1/chat/completions -H 'Authorization: Bearer lsk-…' …
```

- **Priority**: High, Normal or Low. Apps without a key are Normal.
- **Manage**: only keys with this on can load and unload models.
- **Require an API key**: when on, requests without a valid key are refused (off by default). Even when off, a wrong key is refused.
- **Rules for each key** (the “…” button): whether the app may load models by name (new keys: off, so they use only models that are already loaded), which models it may use, and a limit on reply length.

### For app developers

Several apps can share lisorizon-MLX. Requests wait in a queue and are answered when their turn comes instead of being turned away (for up to 30 minutes).

- While the AI is paused to protect the Mac, free memory is short, or another request is using the model, the request waits until things settle.
- For 30 minutes after a model is unloaded because memory ran low, loading a model of the same size or larger waits for 2 GB more free memory than usual, so models aren't loaded only to be unloaded again.
- A model another app loaded is not unloaded until it has gone unused for the “Unload unused models after” time, so models don't keep reloading. A model last used by the same API key is swapped right away.
- For `stream: true` requests, a comment line `: lisorizon queue reason=… position=… waited=…` arrives every 10 seconds while waiting (OpenAI clients skip it). Use a long client timeout (30 minutes or more).
- `queue` in `GET /api/v1/status` lists waiting requests: model, reason (`queued`, `model_in_use`, `model_recently_used`, `memory`, `protection`) and seconds waited. For `memory` it also shows how much is needed (`need_gb`) and free (`free_gb`).
- In the same reply, `last_unload` shows the last unloaded models and why (`idle`, `replaced`, `requested`, `memory_pressure`, `swapping`, `swap_grew`, `protection`), and `cooldown_s` shows the seconds until models can load again after a protective unload.

| Status | `error.code` | Meaning |
|---|---|---|
| 503 | `queue_timeout` | The turn did not come within 30 minutes. |
| 429 | `too_many_requests` | The app already has 4 requests running or waiting (16 in total). |
| 503 | `protection_paused`, `memory_low`, `model_cooldown`, `model_in_use` | Returned by 0.8.2 and earlier (newer versions wait instead). |

- These replies carry a `Retry-After` header and `error.retry_after` (seconds). Wait at least that long before trying again; don't retry in a tight loop.
- Requests in the same priority take turns between apps.
- If your app closes the connection, the reply stops right away and the GPU is freed.
- `GET /api/v1/status` shows the protection state, loaded models and the number of requests.

> With keys not required (the default), other apps and users on the same Mac can use the API.

### Keep it running

- **Keep running in the menu bar after closing the window**: closing the window doesn't stop the API. Open or quit from the menu bar.
- **At login, start the API without opening a window**: on by default. Opening the app from your Applications folder adds `~/Library/LaunchAgents/com.lisorizon.mlx.plist`. Turning it off removes the file.
- **Model log**: why models were loaded, kept waiting or unloaded is written to `~/Library/Application Support/lisorizon-MLX/logs/models.log` (on this Mac only, never chat content; a new file starts at 1 MB and one older file is kept).

## Good to know

- The app aims to reduce heat and SSD wear. It can't guarantee that your Mac won't fail.
- Chip temperature is read in a way Apple has not made public. If that fails, the app uses the heat level reported by macOS and never runs at full speed.
- Swap is measured for the whole Mac, so other apps can keep the AI paused.
- Replies are limited to 8,192 tokens and request bodies to 32 MB. The input limit comes from the model and memory.
- Work-mode commands run in a sandbox but can still read much of your Mac. MCP programs run without a sandbox; use only ones you trust.
- With web search on, search words and page addresses are sent outside your Mac.
- Downloads may use a Hugging Face token saved on your Mac.

## Build

```sh
git clone https://github.com/Lis-louis/lisorizon-MLX.git
cd lisorizon-MLX
scripts/build.sh          # takes several minutes the first time
scripts/build-media.sh    # builds the image helper (needs CMake)
scripts/make-app.sh       # creates build/lisorizon-MLX.app
open build/lisorizon-MLX.app

cd Core && swift test     # tests (no AI model needed)
```

Official releases are made with `RELEASE=1 scripts/make-app.sh`, then `scripts/package.sh`, then `scripts/make-appcast.sh`; attach all three files in `build/dist` to the release (signing needs the private update key).

Only apps you build yourself can use **MiniMax H3** (clips with sound, experimental), from the Video screen. You must first accept [its license](https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/main/LICENSE), which does not cover the EU, the UK, South Korea or the United States. It needs a 17.9 GB download and 24 GB of memory or more. About 15.5 GB must be free when it starts, so on a 24 GB Mac close most other apps first. If you distribute a build with `LisorizonExperimental` set, you must provide the safeguards and the reporting contact that the license requires.

## Project structure

```
Core/                     protection rules, sensors, API parsing, settings, chats and the agent (AgentCore), and tests
Sources/LisorizonEngine/  runs the AI and the API server
Sources/LisorizonApp/     the app's screens
Sources/lisorizon/        the CLI (lisorizon command)
Sources/lisorizon-bench/  measuring tool
media/                    image helper, built on stable-diffusion.cpp
scripts/                  build and packaging scripts
Assets/                   icon and lisorizon logo
```

## Problems and requests

Please use [Issues](https://github.com/Lis-louis/lisorizon-MLX/issues/new/choose). **Anyone can read them, so do not include chat contents, API keys, or personal information.** Report security problems as described in [SECURITY](SECURITY.md).

## License

**The code and the logo have different licenses.** The logo has its own custom terms.

| What | License |
|---|---|
| Code (`Sources/`, `Core/`, `media/`, `scripts/`) and the app icon (`Assets/app-icon.png`) | [MIT License](LICENSE) |
| **The lisorizon logo** (`Assets/lisorizon_logo.png`) | **Custom terms, not MIT**: [Logo Guidelines](BRAND_GUIDELINES.md#english) |
| Components used by the app | [Their own licenses](THIRD_PARTY_LICENSES.txt) (MIT, Apache 2.0 and others) |
| AI models | Not included. Each model has its own terms |

You may share screenshots or videos that show the logo, as long as they are not monetized.
The following are not allowed with the logo:

- Extracting, reposting or redistributing it
- Using it in other works or services
- Commercial use
- AI training

If you distribute a modified version of the app, remove the logo, and use a name and icon that can't be mistaken for the official app.
Without the logo, the app still works but shows no launch screen.

```
Code © 2026 Lis-louis (MIT License)
lisorizon logo © Lis-louis (all rights reserved except as stated in the Logo Guidelines)
```
