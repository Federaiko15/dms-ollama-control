# Ollama Control

A [DankMaterialShell](https://github.com/AvengeMedia/DankMaterialShell) bar widget that shows which local LLM models are loaded and how much VRAM they use, and lets you manage them from the bar:

- list installed Ollama models, load and unload them
- start and stop the Ollama service
- GPU VRAM bar (NVIDIA)
- optional Strata presets: start, stop, open the monitor or web UI

<p>
  <img src="screenshots/loaded.png" width="400" alt="Popout with a model loaded">
  <img src="screenshots/idle.png" width="400" alt="Popout with Ollama idle">
</p>

## Requirements

- DMS >= 2.1.0
- `curl`
- [Ollama](https://ollama.com) listening on `127.0.0.1:11434`
- optional: `nvidia-smi` for the VRAM bar
- optional: Strata, path configurable in the plugin settings (default `~/.local/bin/strata`)

## Install

```sh
git clone https://github.com/Federaiko15/dms-ollama-control ~/.config/dms/plugins/dms-ollama-control
dms restart
```

Then enable it in **Settings → Plugins** and add the widget to the bar.

Translations: English, Italian.

## How it works

The plugin is written in QML with inline JavaScript, like every DMS/Quickshell plugin. It has no backend of its own: it runs existing command-line tools through DMS's `Proc.runCommand` and parses what they print.

- **Ollama**: it talks to the local HTTP API at `127.0.0.1:11434` with `curl`.
  - `/api/tags` lists the models on disk and `/api/ps` lists the ones in memory, with size, GPU share and time left before unload.
  - **Load** sends an empty request to `/api/generate`, or to `/api/embed` for embedding models such as `bge-m3`. Ollama then loads the model and keeps it in memory.
  - **Unload** sends the same request with `keep_alive: 0`.
  - If Ollama is not running, the plugin starts it with `systemctl start ollama.service`.
- **Strata** (optional): it reads the server's `/health` endpoint to see whether Strata is up and what context size it has. To list, start and stop presets it calls the `strata` binary. An option can unload Ollama models first, so the two don't compete for VRAM.
- **VRAM bar**: `nvidia-smi` gives used and total memory, temperature and memory per process. The bar splits usage into Ollama, other processes and free.
- **Refresh**: everything is polled every 2 s while the popout is open and less often when it is closed (configurable). A 1 s timer runs the unload countdown.
- The short descriptions under each model ("Chat: …", "Embedding: …") come from the model type that Ollama reports.

## License

MIT
