import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.DCommon.Widgets
import qs.Modules.Plugins

PluginComponent {
    id: root

    layerNamespacePlugin: "ollama-control"

    // ---- Settings -------------------------------------------------------

    readonly property string pillIcon: pluginData.pillIcon || "neurology"
    readonly property string pillText: pluginData.pillText || "loaded"
    readonly property string keepAlive: pluginData.keepAlive || "5m"
    readonly property int idleInterval: (parseInt(pluginData.idleInterval ?? "10") || 10) * 1000

    readonly property string api: "http://127.0.0.1:11434/api"

    // Strata: ~/.local/bin is not on the shell's PATH, so the command is called by full path
    readonly property string strataBin: Paths.expandTilde(pluginData.strataBin || "~/.local/bin/strata")
    readonly property bool strataOpenMonitor: pluginData.strataOpenMonitor ?? true
    readonly property bool strataFreeOllama: pluginData.strataFreeOllama ?? true
    readonly property string terminal: pluginData.terminal || "alacritty"

    // ---- State ----------------------------------------------------------

    // false until the first answer, so the bar does not flash "offline" at startup
    property bool polled: false
    property bool serverUp: false
    property string version: ""
    // entries of /api/ps: models currently held in memory
    property var loaded: []
    // entries of /api/tags: models on disk
    property var installed: []
    // { used, total, util, temp } in bytes / percent / °C, null without an NVIDIA GPU
    property var gpu: null
    // model name -> true while a load or unload is running
    property var busy: ({})
    property double now: Date.now()
    // Proc ids are shared shell-wide and debounced, so each bar instance needs its own
    readonly property string _uid: Math.random().toString(36).slice(2, 10)

    // Strata presets saved by `strata launch` (--list-presets), most recently used first
    property var strataPresets: []
    // /health of the Strata server, null while it is not serving
    property var strataHealth: null
    readonly property bool strataUp: strataHealth !== null
    // "start" or "stop" while one of those runs, "" otherwise
    property string strataBusy: ""
    // name of the preset that strataBusy is about
    property string strataBusyName: ""
    // bytes the Strata engine holds on the GPU, from nvidia-smi's per-process list
    property double strataVram: 0

    // The newest preset is the one `strata launch` last started, so the one serving now
    readonly property var strataCurrent: strataPresets.length > 0 ? strataPresets[0] : null
    readonly property string strataUrl: "http://127.0.0.1:" + (strataCurrent?.port ?? 8080)

    readonly property double ollamaVram: loaded.reduce((sum, m) => sum + (m.size_vram || 0), 0)
    // The graphics card is only queried when it is awake anyway or the panel is open,
    // so an idle laptop GPU is left asleep.
    readonly property bool wantsGpu: interactionActive || loaded.length > 0 || strataUp || pillText === "gpu"

    // Installed models merged with their in-memory state, loaded ones first
    readonly property var models: {
        const running = {};
        for (const m of loaded)
            running[m.name] = m;
        const list = [];
        const seen = {};
        for (const tag of installed) {
            seen[tag.name] = true;
            list.push({
                "name": tag.name,
                "tag": tag,
                "run": running[tag.name] ?? null
            });
        }
        for (const m of loaded) {
            if (!seen[m.name])
                list.push({
                    "name": m.name,
                    "tag": null,
                    "run": m
                });
        }
        list.sort((a, b) => (b.run ? 1 : 0) - (a.run ? 1 : 0) || a.name.localeCompare(b.name));
        return list;
    }

    // One card per Strata preset; with no preset known but a server up, a card for that server
    readonly property var strataCards: {
        if (strataPresets.length === 0)
            return strataUp ? [{
                    "name": "",
                    "preset": null,
                    "running": true
                }] : [];
        return strataPresets.map((p, i) => ({
                    "name": p.name,
                    "preset": p,
                    "running": strataUp && i === 0
                }));
    }

    readonly property string pillLabel: {
        if (pillText === "loaded" && (loaded.length > 0 || strataUp))
            return formatBytes(ollamaVram + strataVram);
        if (pillText === "gpu" && gpu)
            return formatBytes(gpu.used);
        return "";
    }

    onInteractionActiveChanged: {
        if (!interactionActive)
            return;
        now = Date.now();
        refresh();
        refreshInstalled();
        if (strataPresets.length === 0)
            refreshStrataPresets();
    }

    Component.onCompleted: {
        refreshInstalled();
        refreshStrataPresets();
    }

    Connections {
        target: PluginService
        function onGlobalVarChanged(pluginId, varName) {
            if (pluginId === "ollamaControl" && varName === "rev")
                root.refresh();
        }
    }

    Timer {
        interval: root.interactionActive ? 2000 : root.idleInterval
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: root.refresh()
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.interactionActive && root.loaded.length > 0
        onTriggered: root.now = Date.now()
    }

    // ---- Helpers --------------------------------------------------------

    function formatBytes(bytes) {
        return (bytes / 1073741824).toFixed(1) + " GB";
    }

    function parseJson(output) {
        try {
            return JSON.parse(String(output || ""));
        } catch (e) {
            return null;
        }
    }

    // Empty string when the call worked, otherwise the reason to show
    function errorOf(output, exitCode) {
        if (exitCode !== 0)
            return I18n.trFor("ollamaControl", "Ollama did not answer");
        const data = parseJson(output);
        return data?.error ? String(data.error) : "";
    }

    function isEmbedding(model) {
        return (model.tag?.capabilities ?? []).includes("embedding");
    }

    // What the model is for, from the capabilities Ollama reports
    function descriptionOf(model) {
        const caps = model.tag?.capabilities ?? [];
        if (caps.includes("embedding"))
            return I18n.trFor("ollamaControl", "Embedding: turns text into vectors for search and RAG, it cannot chat");
        const parts = [];
        if (caps.includes("completion"))
            parts.push(I18n.trFor("ollamaControl", "Chat: answers questions and writes text"));
        if (caps.includes("vision"))
            parts.push(I18n.trFor("ollamaControl", "reads images"));
        if (caps.includes("tools"))
            parts.push(I18n.trFor("ollamaControl", "can call tools, usable for agents"));
        if (caps.includes("thinking"))
            parts.push(I18n.trFor("ollamaControl", "reasons before answering"));
        return parts.join(", ");
    }

    // Share of the model that sits on the GPU, 0-100
    function gpuShare(run) {
        if (!run || !run.size)
            return 0;
        return Math.round((run.size_vram || 0) / run.size * 100);
    }

    function expiryText(run) {
        // Ollama prints nanoseconds, which Date cannot parse
        const stamp = Date.parse(String(run.expires_at || "").replace(/(\.\d{3})\d+/, "$1"));
        if (isNaN(stamp))
            return "";
        const left = Math.max(0, Math.round((stamp - now) / 1000));
        if (left > 86400 * 30)
            return I18n.trFor("ollamaControl", "stays loaded");
        const hours = Math.floor(left / 3600);
        const minutes = Math.floor((left % 3600) / 60);
        const seconds = left % 60;
        const clock = hours > 0 ? hours + ":" + String(minutes).padStart(2, "0") + ":" + String(seconds).padStart(2, "0") : minutes + ":" + String(seconds).padStart(2, "0");
        return I18n.trFor("ollamaControl", "unloads in %1").arg(clock);
    }

    function subtitleOf(model) {
        const parts = [];
        if (model.run) {
            parts.push(formatBytes(model.run.size || 0));
            parts.push(I18n.trFor("ollamaControl", "%1% on GPU").arg(gpuShare(model.run)));
            const expiry = expiryText(model.run);
            if (expiry)
                parts.push(expiry);
        } else {
            const details = model.tag?.details ?? {};
            if (details.parameter_size)
                parts.push(details.parameter_size);
            if (details.quantization_level)
                parts.push(details.quantization_level);
            parts.push(formatBytes(model.tag?.size || 0));
        }
        return parts.join(" · ");
    }

    // "qwen4-35b-a3b" + "Compact" -> "Qwen4-35B-A3B Compact"
    function strataLabel(card) {
        const p = card.preset;
        if (!p)
            return strataHealth?.model ?? "Strata";
        if (p.custom_label)
            return p.custom_label;
        const family = String(p.family || p.name).split("-").map(s => /^[a-z]?\d/.test(s) ? s.toUpperCase() : s.charAt(0).toUpperCase() + s.slice(1)).join("-");
        return p.model ? family + " " + p.model : family;
    }

    function strataSubtitle(card) {
        const parts = [];
        const context = card.preset?.context ?? strataHealth?.max_context ?? 0;
        if (context > 0)
            parts.push(I18n.trFor("ollamaControl", "%1K context").arg(Math.round(context / 1024)));
        if (card.running) {
            if (strataVram > 0)
                parts.push(I18n.trFor("ollamaControl", "%1 on GPU").arg(formatBytes(strataVram)));
            parts.push(":" + (card.preset?.port ?? 8080));
        } else {
            parts.push(I18n.trFor("ollamaControl", "stopped"));
        }
        return parts.join(" · ");
    }

    // The last lines of a command's output, enough for a toast
    function tail(output) {
        return String(output || "").trim().split("\n").slice(-3).join("\n");
    }

    // Runs Strata with its errors folded into the output (the callback only gets stdout)
    function strataCommand(args) {
        return ["sh", "-c", "\"$0\" \"$@\" 2>&1", strataBin].concat(args);
    }

    function setBusy(name, value) {
        const next = Object.assign({}, busy);
        if (value)
            next[name] = true;
        else
            delete next[name];
        busy = next;
    }

    // Tells every bar instance that the loaded set changed
    function announce() {
        PluginService.setGlobalVar("ollamaControl", "rev", Date.now());
        refresh();
    }

    // ---- Queries --------------------------------------------------------

    function refresh() {
        Proc.runCommand("ollamaControl-ps-" + _uid, ["curl", "-s", "-m", "3", api + "/ps"], (output, exitCode) => {
            const data = exitCode === 0 ? parseJson(output) : null;
            polled = true;
            serverUp = data !== null;
            loaded = data?.models ?? [];
            if (serverUp && (version === "" || installed.length === 0))
                refreshInstalled();
            if (wantsGpu)
                refreshGpu();
        }, 0);
        // Cheap HTTP check: it does not wake the graphics card
        Proc.runCommand("ollamaControl-strata-health-" + _uid, ["curl", "-s", "-m", "2", strataUrl + "/health"], (output, exitCode) => {
            const data = exitCode === 0 ? parseJson(output) : null;
            strataHealth = data?.service === "strata" ? data : null;
            if (!strataHealth)
                strataVram = 0;
        }, 0);
    }

    function refreshStrataPresets() {
        Proc.runCommand("ollamaControl-strata-presets-" + _uid, [strataBin, "launch", "--list-presets", "--output", "json"], (output, exitCode) => {
            const data = exitCode === 0 ? parseJson(output) : null;
            if (!data?.presets)
                return;
            strataPresets = data.presets.slice().sort((a, b) => String(b.last_used || "").localeCompare(String(a.last_used || "")));
        }, 0, 30000);
    }

    function refreshInstalled() {
        Proc.runCommand("ollamaControl-tags-" + _uid, ["curl", "-s", "-m", "3", api + "/tags"], (output, exitCode) => {
            const data = exitCode === 0 ? parseJson(output) : null;
            if (data)
                installed = data.models ?? [];
        }, 0);
        Proc.runCommand("ollamaControl-version-" + _uid, ["curl", "-s", "-m", "3", api + "/version"], (output, exitCode) => {
            const data = exitCode === 0 ? parseJson(output) : null;
            if (data?.version)
                version = data.version;
        }, 0);
    }

    function refreshGpu() {
        Proc.runCommand("ollamaControl-gpu-" + _uid, ["nvidia-smi", "--query-gpu=memory.used,memory.total,utilization.gpu,temperature.gpu", "--format=csv,noheader,nounits"], (output, exitCode) => {
            const fields = String(output || "").trim().split("\n")[0].split(",").map(v => parseFloat(v));
            if (exitCode !== 0 || fields.length < 4 || isNaN(fields[0]) || !(fields[1] > 0)) {
                gpu = null;
                return;
            }
            gpu = {
                "used": fields[0] * 1048576,
                "total": fields[1] * 1048576,
                "util": fields[2],
                "temp": fields[3]
            };
        }, 0);
        if (!strataUp)
            return;
        // Per-process list: the Strata engine is the process whose path is under .../strata/
        Proc.runCommand("ollamaControl-gpu-apps-" + _uid, ["nvidia-smi", "--query-compute-apps=process_name,used_memory", "--format=csv,noheader,nounits"], (output, exitCode) => {
            if (exitCode !== 0)
                return;
            let mib = 0;
            for (const line of String(output || "").trim().split("\n")) {
                const cut = line.lastIndexOf(",");
                if (cut > 0 && line.slice(0, cut).includes("/strata/"))
                    mib += parseFloat(line.slice(cut + 1)) || 0;
            }
            strataVram = mib * 1048576;
        }, 0);
    }

    // ---- Actions --------------------------------------------------------

    function load(model) {
        const name = model.name;
        const embedding = isEmbedding(model);
        const body = {
            "model": name,
            "keep_alive": keepAlive === "-1" ? -1 : keepAlive
        };
        if (embedding)
            body.input = "";
        setBusy(name, true);
        Proc.runCommand("ollamaControl-load-" + name + "-" + _uid, ["curl", "-s", "-m", "180", api + (embedding ? "/embed" : "/generate"), "-d", JSON.stringify(body)], (output, exitCode) => {
            setBusy(name, false);
            const error = errorOf(output, exitCode);
            if (error)
                ToastService.showError(I18n.trFor("ollamaControl", "Could not load %1").arg(name), error, "", "ollama-control");
            announce();
        }, 0, 190000);
    }

    function unload(name, done) {
        setBusy(name, true);
        Proc.runCommand("ollamaControl-unload-" + name + "-" + _uid, ["curl", "-s", "-m", "30", api + "/generate", "-d", JSON.stringify({
                "model": name,
                "keep_alive": 0
            })], (output, exitCode) => {
            setBusy(name, false);
            const error = errorOf(output, exitCode);
            if (error)
                ToastService.showError(I18n.trFor("ollamaControl", "Could not unload %1").arg(name), error, "", "ollama-control");
            if (done)
                done(error === "");
            else
                announce();
        }, 0, 35000);
    }

    // done (optional) runs once every model is out, instead of the usual refresh
    function unloadAll(done) {
        const names = loaded.map(m => m.name);
        if (names.length === 0) {
            if (done)
                done();
            else
                ToastService.showInfo(I18n.trFor("ollamaControl", "No model in memory"), "", "", "ollama-control");
            return;
        }
        const freed = formatBytes(ollamaVram);
        let pending = names.length;
        let failed = 0;
        for (const name of names) {
            unload(name, ok => {
                if (!ok)
                    failed++;
                if (--pending > 0)
                    return;
                if (failed === 0)
                    ToastService.showInfo(I18n.trFor("ollamaControl", "Models unloaded, %1 of VRAM freed").arg(freed), "", "", "ollama-control");
                if (done)
                    done();
                else
                    announce();
            });
        }
    }

    // Eject / right click: empties the graphics card of every model, Ollama's and Strata's
    function freeAll() {
        if (loaded.length === 0 && !strataUp) {
            ToastService.showInfo(I18n.trFor("ollamaControl", "No model in memory"), "", "", "ollama-control");
            return;
        }
        if (loaded.length > 0)
            unloadAll();
        if (strataUp)
            stopStrata();
    }

    function startStrata(name) {
        if (strataBusy !== "")
            return;
        strataBusy = "start";
        strataBusyName = name;
        const label = strataLabel(strataCards.find(c => c.name === name) ?? {
            "preset": null
        });
        const launch = () => {
            // Returns once the model answers; the server itself keeps running as a
            // systemd user service, so it outlives this call and the shell.
            Proc.runCommand("ollamaControl-strata-start-" + _uid, strataCommand(["launch", "--preset", name, "--no-tui", "--yes"]), (output, exitCode) => {
                strataBusy = "";
                if (exitCode !== 0) {
                    ToastService.showError(I18n.trFor("ollamaControl", "Could not start %1").arg(label), tail(output), "", "ollama-control");
                } else {
                    ToastService.showInfo(I18n.trFor("ollamaControl", "%1 is ready").arg(label), strataUrl, "", "ollama-control");
                    if (strataOpenMonitor)
                        openStrataMonitor();
                }
                refreshStrataPresets();
                announce();
            }, 0, 900000);
        };
        // Both servers want the whole card: Ollama's models leave first so Strata fits
        if (strataFreeOllama)
            unloadAll(launch);
        else
            launch();
    }

    function stopStrata() {
        if (strataBusy !== "")
            return;
        strataBusy = "stop";
        strataBusyName = strataCurrent?.name ?? "";
        const args = ["launch", "--stop"];
        if (strataCurrent)
            args.push("--preset", strataCurrent.name);
        const freed = strataVram;
        Proc.runCommand("ollamaControl-strata-stop-" + _uid, strataCommand(args), (output, exitCode) => {
            strataBusy = "";
            if (exitCode !== 0)
                ToastService.showError(I18n.trFor("ollamaControl", "Could not stop Strata"), tail(output), "", "ollama-control");
            else
                ToastService.showInfo(freed > 0 ? I18n.trFor("ollamaControl", "Strata stopped, %1 of VRAM freed").arg(formatBytes(freed)) : I18n.trFor("ollamaControl", "Strata stopped"), "", "", "ollama-control");
            announce();
        }, 0, 120000);
    }

    // Strata's own terminal monitor (the seven views), in a new terminal window
    function openStrataMonitor() {
        Quickshell.execDetached([terminal, "-e", strataBin, "monitor", "--url", strataUrl]);
    }

    // The server's web page, which has a chat
    function openStrataChat() {
        Quickshell.execDetached(["xdg-open", strataUrl]);
    }

    function startServer() {
        Proc.runCommand("ollamaControl-start-" + _uid, ["systemctl", "start", "ollama.service"], (output, exitCode) => {
            if (exitCode !== 0)
                ToastService.showError(I18n.trFor("ollamaControl", "Could not start Ollama"), String(output || "").trim(), "", "ollama-control");
            refresh();
        }, 0, 60000);
    }

    // ---- Bar pill -------------------------------------------------------

    readonly property color pillColor: (polled && !serverUp) ? Theme.widgetInactiveIconColor : Theme.widgetIconColor

    pillRightClickAction: () => root.freeAll()

    horizontalBarPill: Component {
        Row {
            spacing: Theme.spacingXS

            DIcon {
                name: root.pillIcon
                size: root.iconSize
                color: root.pillColor
                anchors.verticalCenter: parent.verticalCenter
            }

            StyledText {
                visible: root.pillLabel !== ""
                text: root.pillLabel
                font.pixelSize: root.textSize
                color: Theme.widgetTextColor
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    verticalBarPill: Component {
        Column {
            spacing: Theme.spacingXS

            DIcon {
                name: root.pillIcon
                size: root.iconSize
                color: root.pillColor
                anchors.horizontalCenter: parent.horizontalCenter
            }

            StyledText {
                visible: root.pillLabel !== ""
                text: root.pillLabel.replace(" GB", "")
                font.pixelSize: root.textSize
                color: Theme.widgetTextColor
                anchors.horizontalCenter: parent.horizontalCenter
            }
        }
    }

    // ---- Popout ---------------------------------------------------------

    popoutWidth: 420

    popoutContent: Component {
        PopoutComponent {
            id: popout

            headerText: I18n.trFor("ollamaControl", "Local models")
            detailsText: {
                let ollama;
                if (!root.serverUp)
                    ollama = I18n.trFor("ollamaControl", "Ollama off");
                else if (root.loaded.length === 0)
                    ollama = I18n.trFor("ollamaControl", "Ollama idle");
                else
                    ollama = I18n.trFor("ollamaControl", "Ollama: %1 in memory").arg(root.loaded.length);
                if (root.strataCards.length === 0)
                    return ollama;
                return ollama + " · " + (root.strataUp ? I18n.trFor("ollamaControl", "Strata serving") : I18n.trFor("ollamaControl", "Strata off"));
            }

            headerActions: Component {
                Row {
                    spacing: Theme.spacingXS

                    DActionButton {
                        iconName: "eject"
                        tooltipText: I18n.trFor("ollamaControl", "Free the VRAM: unload Ollama's models and stop Strata")
                        visible: root.loaded.length > 0 || root.strataUp
                        onClicked: root.freeAll()
                    }

                    DActionButton {
                        iconName: "refresh"
                        tooltipText: I18n.trFor("ollamaControl", "Refresh")
                        onClicked: {
                            root.refresh();
                            root.refreshInstalled();
                            root.refreshStrataPresets();
                        }
                    }
                }
            }

            Column {
                width: parent.width
                spacing: Theme.spacingM

                // Graphics memory
                StyledRect {
                    visible: root.gpu !== null
                    width: parent.width
                    height: gpuColumn.implicitHeight + Theme.spacingM * 2
                    radius: Theme.cornerRadius
                    color: Theme.foregroundColor(Theme.cardSurface)

                    Column {
                        id: gpuColumn

                        readonly property double total: root.gpu?.total ?? 1
                        readonly property double used: root.gpu?.used ?? 0
                        // the two model servers, clamped to what the card reports
                        readonly property double ollama: Math.min(root.ollamaVram, used)
                        readonly property double models: Math.min(root.ollamaVram + root.strataVram, used)
                        // other programs: whatever the card reports beyond the models
                        readonly property double other: Math.max(0, used - models)

                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: Theme.spacingM
                        spacing: Theme.spacingS

                        Item {
                            width: parent.width
                            height: vramValue.implicitHeight

                            StyledText {
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                text: "VRAM"
                                color: Theme.surfaceText
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.Medium
                            }

                            StyledText {
                                id: vramValue
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: I18n.trFor("ollamaControl", "%1 of %2").arg(root.formatBytes(gpuColumn.used)).arg(root.formatBytes(gpuColumn.total))
                                color: Theme.surfaceText
                                font.pixelSize: Theme.fontSizeMedium
                            }
                        }

                        Item {
                            width: parent.width
                            height: 8

                            Rectangle {
                                anchors.fill: parent
                                radius: height / 2
                                color: Theme.withAlpha(Theme.surfaceText, 0.12)
                            }

                            Rectangle {
                                height: parent.height
                                radius: height / 2
                                width: parent.width * Math.min(1, gpuColumn.used / gpuColumn.total)
                                color: Theme.withAlpha(Theme.surfaceText, 0.45)

                                Behavior on width {
                                    NumberAnimation {
                                        duration: 200
                                        easing.type: Easing.OutCubic
                                    }
                                }
                            }

                            // Strata's share, drawn under Ollama's so the two read as one stack
                            Rectangle {
                                height: parent.height
                                radius: height / 2
                                width: parent.width * Math.min(1, gpuColumn.models / gpuColumn.total)
                                color: Theme.tertiary

                                Behavior on width {
                                    NumberAnimation {
                                        duration: 200
                                        easing.type: Easing.OutCubic
                                    }
                                }
                            }

                            Rectangle {
                                height: parent.height
                                radius: height / 2
                                width: parent.width * Math.min(1, gpuColumn.ollama / gpuColumn.total)
                                color: Theme.primary

                                Behavior on width {
                                    NumberAnimation {
                                        duration: 200
                                        easing.type: Easing.OutCubic
                                    }
                                }
                            }
                        }

                        StyledText {
                            width: parent.width
                            text: {
                                const parts = [];
                                if (gpuColumn.ollama > 0 || root.strataVram === 0)
                                    parts.push("Ollama " + root.formatBytes(gpuColumn.ollama));
                                if (root.strataVram > 0)
                                    parts.push("Strata " + root.formatBytes(gpuColumn.models - gpuColumn.ollama));
                                parts.push(I18n.trFor("ollamaControl", "other %1").arg(root.formatBytes(gpuColumn.other)));
                                parts.push(I18n.trFor("ollamaControl", "free %1").arg(root.formatBytes(Math.max(0, gpuColumn.total - gpuColumn.used))));
                                if (root.gpu)
                                    parts.push(Math.round(root.gpu.temp) + " °C");
                                return parts.join(" · ");
                            }
                            color: Theme.surfaceVariantText
                            font.pixelSize: Theme.fontSizeSmall
                            wrapMode: Text.WordWrap
                        }
                    }
                }

                // ---- Strata ----
                StyledText {
                    visible: root.strataCards.length > 0
                    text: "Strata"
                    color: Theme.surfaceVariantText
                    font.pixelSize: Theme.fontSizeSmall
                    font.weight: Font.Medium
                }

                Repeater {
                    model: root.strataCards

                    StyledRect {
                        id: strataCard

                        required property var modelData
                        readonly property bool active: modelData.running
                        // the busy state belongs to the preset being started or stopped
                        readonly property string working: root.strataBusyName === modelData.name ? root.strataBusy : ""

                        width: parent?.width ?? 0
                        height: Math.max(strataChip.height, strataTitles.implicitHeight) + Theme.spacingM * 2
                        radius: Theme.cornerRadius
                        color: Theme.foregroundColor(Theme.cardSurface)

                        Rectangle {
                            id: strataChip
                            width: Theme.iconButtonSize
                            height: Theme.iconButtonSize
                            radius: Theme.fullRadius(width, height)
                            color: strataCard.active ? Theme.primaryContainer : Theme.chipSurface
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingM
                            anchors.verticalCenter: parent.verticalCenter

                            DIcon {
                                anchors.centerIn: parent
                                name: "layers"
                                size: Theme.iconSizeMedium
                                color: strataCard.active ? Theme.onPrimaryContainer : Theme.surfaceVariantText
                            }
                        }

                        Column {
                            id: strataTitles
                            anchors.left: strataChip.right
                            anchors.leftMargin: Theme.spacingM
                            anchors.right: strataActions.left
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            StyledText {
                                width: parent.width
                                text: root.strataLabel(strataCard.modelData)
                                color: Theme.surfaceText
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }

                            StyledText {
                                width: parent.width
                                text: I18n.trFor("ollamaControl", "Chat, code and agents through Strata; web chat and OpenAI-style API")
                                color: Theme.surfaceText
                                font.pixelSize: Theme.fontSizeSmall
                                wrapMode: Text.WordWrap
                            }

                            StyledText {
                                width: parent.width
                                text: {
                                    if (strataCard.working === "start")
                                        return root.loaded.length > 0 && root.strataFreeOllama ? I18n.trFor("ollamaControl", "Unloading Ollama, then starting…") : I18n.trFor("ollamaControl", "Starting… it can take a few minutes");
                                    if (strataCard.working === "stop")
                                        return I18n.trFor("ollamaControl", "Stopping…");
                                    return root.strataSubtitle(strataCard.modelData);
                                }
                                color: Theme.surfaceVariantText
                                font.pixelSize: Theme.fontSizeSmall
                                elide: Text.ElideRight
                            }
                        }

                        Row {
                            id: strataActions
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 0

                            DActionButton {
                                visible: strataCard.active && strataCard.working === ""
                                iconName: "monitoring"
                                tooltipText: I18n.trFor("ollamaControl", "Open the Strata monitor")
                                onClicked: {
                                    root.openStrataMonitor();
                                    popout.closePopout?.();
                                }
                            }

                            DActionButton {
                                visible: strataCard.active && strataCard.working === ""
                                iconName: "forum"
                                tooltipText: I18n.trFor("ollamaControl", "Open the web chat")
                                onClicked: {
                                    root.openStrataChat();
                                    popout.closePopout?.();
                                }
                            }

                            DActionButton {
                                // another preset starting or stopping blocks this one too
                                enabled: root.strataBusy === ""
                                iconName: strataCard.working !== "" ? "hourglass_top" : (strataCard.active ? "stop" : "play_arrow")
                                tooltipText: strataCard.active ? I18n.trFor("ollamaControl", "Stop Strata and free its VRAM") : I18n.trFor("ollamaControl", "Start with Strata")
                                onClicked: strataCard.active ? root.stopStrata() : root.startStrata(strataCard.modelData.name)
                            }
                        }
                    }
                }

                // ---- Ollama ----
                StyledText {
                    visible: root.strataCards.length > 0
                    text: "Ollama"
                    color: Theme.surfaceVariantText
                    font.pixelSize: Theme.fontSizeSmall
                    font.weight: Font.Medium
                }

                // Models
                Repeater {
                    model: root.serverUp ? root.models : []

                    StyledRect {
                        id: card

                        required property var modelData
                        readonly property bool active: modelData.run !== null
                        readonly property bool working: root.busy[modelData.name] ?? false
                        readonly property int share: root.gpuShare(modelData.run)

                        width: parent?.width ?? 0
                        height: Math.max(chip.height, titles.implicitHeight) + Theme.spacingM * 2
                        radius: Theme.cornerRadius
                        color: Theme.foregroundColor(Theme.cardSurface)

                        Rectangle {
                            id: chip
                            width: Theme.iconButtonSize
                            height: Theme.iconButtonSize
                            radius: Theme.fullRadius(width, height)
                            color: card.active ? Theme.primaryContainer : Theme.chipSurface
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.spacingM
                            anchors.verticalCenter: parent.verticalCenter

                            DIcon {
                                anchors.centerIn: parent
                                name: root.isEmbedding(card.modelData) ? "hub" : "chat"
                                size: Theme.iconSizeMedium
                                color: card.active ? Theme.onPrimaryContainer : Theme.surfaceVariantText
                            }
                        }

                        Column {
                            id: titles
                            anchors.left: chip.right
                            anchors.leftMargin: Theme.spacingM
                            anchors.right: action.left
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            StyledText {
                                width: parent.width
                                text: card.modelData.name
                                color: Theme.surfaceText
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }

                            StyledText {
                                readonly property string description: root.descriptionOf(card.modelData)
                                visible: description !== ""
                                width: parent.width
                                text: description
                                color: Theme.surfaceText
                                font.pixelSize: Theme.fontSizeSmall
                                wrapMode: Text.WordWrap
                            }

                            StyledText {
                                width: parent.width
                                text: card.working ?(card.active ? I18n.trFor("ollamaControl", "Unloading…") : I18n.trFor("ollamaControl", "Loading…")) : root.subtitleOf(card.modelData)
                                color: Theme.surfaceVariantText
                                font.pixelSize: Theme.fontSizeSmall
                                elide: Text.ElideRight
                            }

                            StyledText {
                                visible: card.active && card.share < 100
                                width: parent.width
                                text: I18n.trFor("ollamaControl", "Does not fit in VRAM: %1% runs on the CPU").arg(100 - card.share)
                                color: Theme.warning
                                font.pixelSize: Theme.fontSizeSmall
                                wrapMode: Text.WordWrap
                            }
                        }

                        DActionButton {
                            id: action
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.spacingS
                            anchors.verticalCenter: parent.verticalCenter
                            enabled: !card.working
                            iconName: card.working ? "hourglass_top" : (card.active ? "eject" : "play_arrow")
                            tooltipText: card.active ? I18n.trFor("ollamaControl", "Unload from memory") : I18n.trFor("ollamaControl", "Load into memory")
                            onClicked: card.active ? root.unload(card.modelData.name) : root.load(card.modelData)
                        }
                    }
                }

                // Server up, nothing installed
                Column {
                    visible: root.serverUp && root.models.length === 0
                    width: parent.width
                    spacing: Theme.spacingS
                    topPadding: Theme.spacingL
                    bottomPadding: Theme.spacingL

                    DIcon {
                        name: "inventory_2"
                        size: Theme.iconSizeLarge
                        color: Theme.surfaceVariantText
                        anchors.horizontalCenter: parent.horizontalCenter
                    }

                    StyledText {
                        text: I18n.trFor("ollamaControl", "No models installed")
                        color: Theme.surfaceVariantText
                        font.pixelSize: Theme.fontSizeMedium
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                }

                // Server down
                Column {
                    visible: root.polled && !root.serverUp
                    width: parent.width
                    spacing: Theme.spacingS
                    topPadding: Theme.spacingL
                    bottomPadding: Theme.spacingL

                    DIcon {
                        name: "cloud_off"
                        size: Theme.iconSizeLarge
                        color: Theme.surfaceVariantText
                        anchors.horizontalCenter: parent.horizontalCenter
                    }

                    StyledText {
                        text: I18n.trFor("ollamaControl", "Ollama is not running")
                        color: Theme.surfaceVariantText
                        font.pixelSize: Theme.fontSizeMedium
                        anchors.horizontalCenter: parent.horizontalCenter
                    }

                    DButton {
                        text: I18n.trFor("ollamaControl", "Start Ollama")
                        iconName: "play_arrow"
                        anchors.horizontalCenter: parent.horizontalCenter
                        onClicked: root.startServer()
                    }
                }
            }
        }
    }
}
