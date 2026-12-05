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
- **Always on**: choose from three protection levels. Basic protection can't be turned off.
- **Chat**: talk to an AI that runs on your Mac.
- **Models**: download from Hugging Face, or choose a folder you already have.
- **Works with other apps**: an OpenAI-compatible API, available only on this Mac.
- **Many apps, many models**: loads the model an app asks for and swaps models within a memory limit. Requests that arrive together are handled in turn.
- **Tool calls and images**: supports OpenAI-style `tools` and images (`image_url` data URLs).
- **Per-app keys and priority**: choose which apps go first, and optionally refuse apps without a key.
- **Native**: made with Swift, SwiftUI and [MLX](https://github.com/ml-explore/mlx-swift). English and Japanese, light and dark.

This app is in development.

## Requirements

- A Mac with Apple silicon
- macOS 15 or later
- To build: Xcode (Swift 6.2 or later) and the Metal Toolchain

## Install

1. Download the ZIP from [Releases](https://github.com/Lis-louis/lisorizon-MLX/releases).
2. Open the ZIP and move `lisorizon-MLX.app` to Applications.
3. Open the app.

> The app is not notarized by Apple, so macOS blocks it the first time.
> If you trust where you got it, go to **System Settings → Privacy & Security → Open Anyway** ([Apple's guide](https://support.apple.com/en-us/102445)).
> Macs managed by a company or school may not allow this. You can also build it from source.

To uninstall, quit the app and move it to the Trash. Models you downloaded stay in your model folder
(by default `~/Library/Application Support/lisorizon-MLX/models`), so delete that folder too if you don't need them.

## Usage

1. Click **Download a model…** and enter a name such as `mlx-community/SmolLM-135M-Instruct-4bit`.
   If you already have models, click **Choose folder…**.
2. Click **Use** next to a model.
3. Type a message and click **Send**.

Models larger than **Memory for models** (70% of your Mac's memory by default) can't be selected.
Within that limit you can load several models at once. Choose the chat model at the top.
Click **Unload** to free the memory a model uses.

Use the **…** menu next to a model to choose whether it reads images (**Automatic** by default: yes if the model has an image part).

## Protection

| Level | Starts slowing | Slowest at | Pauses at | Pauses at swap | Pauses on battery below |
|---|---|---|---|---|---|
| Gentle | 70℃ | 82℃ | 85℃ | 2 GB | 30% |
| **Balanced** (default) | 75℃ | 85℃ | 90℃ | 4 GB | 20% |
| Faster | 88℃ | 94℃ | 95℃ | 4 GB | 10% |

- The app checks your Mac about once a second.
- After a pause, it waits for things to recover, then restarts slowly.
- It also pauses when macOS reports serious heat or critically low memory.
- If swap or memory stays in trouble for 30 seconds, all models are unloaded.
- When memory is low, new models are not loaded.

### Measured example

| | No protection | Balanced |
|---|---|---|
| Chip temperature after 2 minutes | 80.8℃ | **75.8℃** |
| Tokens per second | 33.4 | 29.6 |

Averages of three 180-second runs on one Mac, with one model (gpt-oss 20B, 11 GB). Your results will differ.

## API

Turn on **Allow other apps**, then use this address. The setting is kept the next time you open the app.

```
http://127.0.0.1:8081/v1
```

| Path | What it does |
|---|---|
| `GET /v1/models` | Lists the models you can use (`loaded` tells whether each is loaded) |
| `POST /v1/chat/completions` | Chat, with `stream`, `tools` and images |
| `GET /api/v1/status` | Protection state, each model's state, and how many requests are waiting |
| `POST /api/v1/models/load` | Loads a model (`{"model": "name"}`) |
| `POST /api/v1/models/unload` | Unloads a model (all models if `model` is left out) |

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
- **Port**: change it in **API settings…**.

### Per-app keys

In **API settings…** you can create a key for each app. A key is shown only once (the app stores only its SHA-256).

```sh
curl http://127.0.0.1:8081/v1/chat/completions -H 'Authorization: Bearer lsk-…' …
```

- **Priority**: High, Normal or Low. Apps without a key are Normal.
- **Manage**: only keys with this on can load and unload models.
- **Require an API key**: when on, requests without a valid key are refused (off by default). Even when off, a wrong key is refused.

> With keys not required (the default), other apps and users on the same Mac can use the API.

### Keep it running

- **Keep running in the menu bar after closing the window**: closing the window doesn't stop the API. Open or quit from the menu bar.
- **At login, start the API without opening a window**: adds `~/Library/LaunchAgents/com.lisorizon.mlx.plist`. Turning it off removes the file.

## Good to know

- The app aims to reduce heat and SSD wear. It can't guarantee that your Mac won't fail.
- Chip temperature is read in a way Apple has not made public. If that fails, the app uses the heat level reported by macOS and never runs at full speed.
- Swap is measured for the whole Mac, so other apps can keep the AI paused.
- The limits are 16,384 tokens for input, 8,192 tokens for a reply, and 32 MB for a request body.
- Downloads may use a Hugging Face token saved on your Mac.

## Build

```sh
git clone https://github.com/Lis-louis/lisorizon-MLX.git
cd lisorizon-MLX
scripts/build.sh          # takes several minutes the first time
scripts/make-app.sh       # creates build/lisorizon-MLX.app
open build/lisorizon-MLX.app

cd Core && swift test     # tests (no AI model needed)
```

After making the app, `scripts/package.sh` creates the ZIP in `build/dist`.

## Project structure

```
Core/                     protection rules, sensors, API parsing, and tests
Sources/LisorizonEngine/  runs the AI and the API server
Sources/LisorizonApp/     the app's screens
Sources/lisorizon-bench/  measuring tool
scripts/                  build and packaging scripts
Assets/                   icon and lisorizon logo
```

## License

**The code and the logo have different licenses.** The logo has its own custom terms.

| What | License |
|---|---|
| Code (`Sources/`, `Core/`, `scripts/`) and the app icon (`Assets/app-icon.png`) | [MIT License](LICENSE) |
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
