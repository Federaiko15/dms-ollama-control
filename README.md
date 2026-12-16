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

## License

MIT
