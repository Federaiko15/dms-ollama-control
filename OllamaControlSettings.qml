import QtQuick
import qs.Common
import qs.DCommon.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "ollamaControl"

    SelectionSetting {
        settingKey: "pillIcon"
        label: I18n.trFor("ollamaControl", "Bar icon")
        description: I18n.trFor("ollamaControl", "Icon shown in the bar")
        options: [
            {
                "label": I18n.trFor("ollamaControl", "Brain"),
                "value": "neurology"
            },
            {
                "label": I18n.trFor("ollamaControl", "Robot"),
                "value": "smart_toy"
            },
            {
                "label": I18n.trFor("ollamaControl", "Chip"),
                "value": "memory"
            },
            {
                "label": I18n.trFor("ollamaControl", "Spark"),
                "value": "auto_awesome"
            }
        ]
        defaultValue: "neurology"
    }

    SelectionSetting {
        settingKey: "pillText"
        label: I18n.trFor("ollamaControl", "Text next to the icon")
        description: I18n.trFor("ollamaControl", "The total GPU option keeps querying the graphics card, which stops it from sleeping on battery")
        options: [
            {
                "label": I18n.trFor("ollamaControl", "Nothing"),
                "value": "none"
            },
            {
                "label": I18n.trFor("ollamaControl", "VRAM used by Ollama, while a model is loaded"),
                "value": "loaded"
            },
            {
                "label": I18n.trFor("ollamaControl", "Total VRAM in use on the GPU, always"),
                "value": "gpu"
            }
        ]
        defaultValue: "loaded"
    }

    SelectionSetting {
        settingKey: "keepAlive"
        label: I18n.trFor("ollamaControl", "Keep loaded for")
        description: I18n.trFor("ollamaControl", "How long a model loaded from this panel stays in memory when idle")
        options: [
            {
                "label": "5 min",
                "value": "5m"
            },
            {
                "label": "30 min",
                "value": "30m"
            },
            {
                "label": "1 h",
                "value": "1h"
            },
            {
                "label": I18n.trFor("ollamaControl", "Until unloaded"),
                "value": "-1"
            }
        ]
        defaultValue: "5m"
    }

    SelectionSetting {
        settingKey: "idleInterval"
        label: I18n.trFor("ollamaControl", "Background refresh")
        description: I18n.trFor("ollamaControl", "How often the bar checks Ollama while the panel is closed")
        options: [
            {
                "label": "5 s",
                "value": "5"
            },
            {
                "label": "10 s",
                "value": "10"
            },
            {
                "label": "30 s",
                "value": "30"
            },
            {
                "label": "60 s",
                "value": "60"
            }
        ]
        defaultValue: "10"
    }

    ToggleSetting {
        settingKey: "strataOpenMonitor"
        label: I18n.trFor("ollamaControl", "Open the Strata monitor on start")
        description: I18n.trFor("ollamaControl", "After a Strata model starts from the panel, open its monitor in a terminal")
        defaultValue: true
    }

    ToggleSetting {
        settingKey: "strataFreeOllama"
        label: I18n.trFor("ollamaControl", "Unload Ollama before starting Strata")
        description: I18n.trFor("ollamaControl", "Both want the whole graphics card: with this on, Ollama's models leave first")
        defaultValue: true
    }

    StringSetting {
        settingKey: "terminal"
        label: I18n.trFor("ollamaControl", "Terminal")
        description: I18n.trFor("ollamaControl", "Terminal that opens the Strata monitor; it must accept -e")
        placeholder: "alacritty"
        defaultValue: "alacritty"
    }
}
