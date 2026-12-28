pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

// omaclip in the bar. Idle: a record mark; click for recent clips and settings.
// Recording: a red dot and the elapsed time; click to stop. Settings are written
// through `omaclip config set`, the same file the command line reads.
Panel {
  id: root
  moduleName: "heymitch.omaclip"
  ipcTarget: "heymitch.omaclip"

  readonly property string home: Quickshell.env("HOME")
  readonly property string omaclip: String(Qt.resolvedUrl("bin/omaclip")).replace("file://", "")
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || home + "/.local/state") + "/omaclip"
  readonly property string statusPath: stateDir + "/status.json"
  readonly property string clipsPath: stateDir + "/clips.jsonl"
  readonly property string configPath: (Quickshell.env("XDG_CONFIG_HOME") || home + "/.config") + "/omaclip/config.json"

  property string status: "idle"
  property real since: 0
  property real now: Date.now() / 1000
  readonly property var config: configStore.config
  property var recent: []
  property string testResult: ""
  property bool testing: false
  // Match the opacity Hyprland gives the user's terminals; only the card goes see-through, not the text.
  property real panelAlpha: 1

  readonly property bool isRecording: status === "recording"
  readonly property bool busy: status === "countdown" || status === "uploading"
  readonly property bool connected: !!config.token && (!!config.server || !!config.uploadUrl)

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function elapsed() {
    var s = Math.max(0, Math.floor(root.now - root.since))
    var m = Math.floor(s / 60)
    return m + ":" + (s % 60 < 10 ? "0" : "") + (s % 60)
  }

  function run(args) { Quickshell.execDetached([root.omaclip].concat(args)) }

  function setConfig(key, value) { configStore.save(key, value) }
  function refreshConfig() { configStore.refresh() }
  function refreshRecent() { recentProc.running = true }

  onOpenedChanged: if (opened) { refreshConfig(); refreshRecent(); opacityProc.running = true; testResult = "" }

  // ---------- data ----------

  FileView {
    path: root.statusPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try {
        const s = JSON.parse(text())
        root.status = String(s.status || "idle")
        root.since = Number(s.since || 0)
      } catch (e) { root.status = "idle" }
    }
  }

  FileView {
    path: root.clipsPath
    watchChanges: true
    printErrors: false
    onFileChanged: { reload(); root.refreshRecent() }
  }

  FileView {
    path: root.configPath
    watchChanges: true
    printErrors: false
    onFileChanged: { reload(); root.refreshConfig() }
  }

  ConfigStore { id: configStore; omaclip: root.omaclip }

  Process {
    id: clipProc
    property string payload: ""
    stdinEnabled: true
    function send(action, value) {
      if (running) return
      payload = value
      command = [root.omaclip, action, "--stdin"]
      running = true
    }
    onStarted: { write(payload + "\n"); payload = "" }
  }

  Process {
    id: recentProc
    command: [root.omaclip, "recent", "5"]
    running: true
    stdout: StdioCollector {
      onStreamFinished: { try { root.recent = JSON.parse(text) } catch (e) { root.recent = [] } }
    }
  }

  Process {
    id: opacityProc
    command: [root.omaclip, "terminal-opacity"]
    running: true
    stdout: StdioCollector {
      onStreamFinished: {
        var a = parseFloat(text)
        if (!isNaN(a)) root.panelAlpha = Math.max(0.3, Math.min(1, a))
      }
    }
  }

  Process {
    id: testProc
    command: [root.omaclip, "test"]
    stdout: StdioCollector { onStreamFinished: if (text.trim()) root.testResult = text.trim() }
    stderr: StdioCollector { onStreamFinished: if (text.trim()) root.testResult = text.trim() }
    onExited: root.testing = false
  }

  // A recording can also be stopped from Omarchy's own indicator; follow the real process.
  Process {
    id: liveProc
    command: [root.omaclip, "recording"]
    onExited: function(code) {
      if (code === 1 && root.status === "recording") root.status = "idle"
    }
  }

  Timer {
    interval: 250
    running: root.isRecording || root.status === "countdown"
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      root.now = Date.now() / 1000
    }
  }

  Timer {
    interval: 2000
    running: root.isRecording
    repeat: true
    onTriggered: if (!liveProc.running) liveProc.running = true
  }

  // ---------- bar button ----------

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelVisible: false
    hasVisualContent: true
    dimmed: root.status === "idle" && !root.opened
    tooltipText: root.isRecording ? "Recording " + root.elapsed() + ". Click to stop" : (root.status === "uploading" ? "Uploading…" : "omaclip: record, share, settings")
    onPressed: function() {
      if (root.isRecording) root.run(["stop"])
      else root.toggle()
    }

    Row {
      anchors.centerIn: parent
      spacing: 0
      leftPadding: 6
      rightPadding: 6

      // The mark: a screen with the camera bubble in its configured corner.
      // Countdown fills the bubble in three steps; recording fills it one lap per minute.
      Item {
        id: mark
        readonly property real unit: Style.bar.iconFont
        readonly property string corner: String(root.config.cameraCorner || "bottom-left")
        readonly property color ink: Color.bar.text
        readonly property real dot: root.isRecording ? Math.round(unit * 0.5) : Math.round(unit * 0.36)
        readonly property real fill: {
          var t = Math.max(0, root.now - root.since)
          if (root.status === "countdown") return Math.min(1, (Math.floor(t) + 1) / 3)
          if (root.isRecording) return (t % 60) / 60 || 0.001
          return 0
        }
        width: Math.round(unit * 1.35)
        height: Math.round(unit * 1.0)
        anchors.verticalCenter: parent.verticalCenter

        Rectangle {
          id: screen
          anchors.fill: parent
          radius: Math.max(2, Math.round(mark.unit * 0.14))
          color: "transparent"
          border.width: Math.max(1, Math.round(mark.unit * 0.09))
          border.color: mark.ink
          opacity: root.isRecording ? 0.85 : 1
        }

        // Upload: a line sweeping along the bottom edge of the screen.
        Rectangle {
          visible: root.status === "uploading"
          height: screen.border.width + 1
          width: parent.width * 0.35
          radius: height / 2
          color: Color.accent
          anchors.bottom: parent.bottom
          SequentialAnimation on x {
            running: root.status === "uploading"
            loops: Animation.Infinite
            NumberAnimation { from: 0; to: mark.width * 0.65; duration: 700; easing.type: Easing.InOutSine }
            NumberAnimation { from: mark.width * 0.65; to: 0; duration: 700; easing.type: Easing.InOutSine }
          }
        }

        Canvas {
          id: bubble
          width: mark.dot
          height: mark.dot
          readonly property real inset: screen.border.width + Math.max(1, Math.round(mark.unit * 0.08))
          x: mark.corner.indexOf("left") >= 0 ? inset : mark.width - width - inset
          y: mark.corner.indexOf("top") === 0 ? inset : mark.height - height - inset
          readonly property color tone: root.isRecording ? Color.urgent : (root.status === "countdown" ? Color.accent : mark.ink)
          readonly property real fill: mark.fill
          readonly property bool solid: root.status === "idle" || root.status === "uploading"
          onFillChanged: requestPaint()
          onToneChanged: requestPaint()
          onSolidChanged: requestPaint()
          onWidthChanged: requestPaint()

          SequentialAnimation on opacity {
            running: root.isRecording
            loops: Animation.Infinite
            NumberAnimation { to: 0.55; duration: 900; easing.type: Easing.InOutSine }
            NumberAnimation { to: 1.0; duration: 900; easing.type: Easing.InOutSine }
            onRunningChanged: if (!running) bubble.opacity = 1
          }

          onPaint: {
            var ctx = getContext("2d")
            var r = width / 2
            ctx.reset()
            ctx.fillStyle = tone
            if (solid) {
              ctx.globalAlpha = 0.75
              ctx.beginPath(); ctx.arc(r, r, r, 0, Math.PI * 2); ctx.fill()
              return
            }
            // Faint full bubble, then the elapsed share as a pie from 12 o'clock.
            ctx.globalAlpha = 0.3
            ctx.beginPath(); ctx.arc(r, r, r, 0, Math.PI * 2); ctx.fill()
            ctx.globalAlpha = 1
            ctx.beginPath(); ctx.moveTo(r, r)
            ctx.arc(r, r, r, -Math.PI / 2, -Math.PI / 2 + Math.PI * 2 * fill)
            ctx.closePath(); ctx.fill()
          }
        }
      }

    }
  }

  // ---------- panel ----------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(760))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
    }

    Column {
      id: column
      width: parent.width

      // KeyboardPanel paints its card in the theme's popup color with no override,
      // so find the card above us and bind its color to the same hue at panelAlpha.
      Component.onCompleted: {
        var card = column.parent
        while (card && card.borderSpec === undefined) card = card.parent
        if (card) card.color = Qt.binding(function() {
          var c = Color.popups.background
          return Qt.rgba(c.r, c.g, c.b, c.a * root.panelAlpha)
        })
      }
      spacing: Style.spacing.md
      padding: Style.spacing.panelPadding
      readonly property real inner: width - Style.spacing.panelPadding * 2

      Item {
        width: column.inner
        height: recordButton.implicitHeight

        Text {
          text: "omaclip"
          color: Color.foreground
          font.family: Style.font.family
          font.pixelSize: Style.font.title
          font.bold: true
          anchors.verticalCenter: parent.verticalCenter
        }

        Button {
          id: recordButton
          anchors.right: parent.right
          iconText: root.isRecording ? "󰓛" : "󰑋"
          text: root.isRecording ? "Stop " + root.elapsed() : "Record"
          bordered: true
          active: root.isRecording
          enabled: root.isRecording || (!root.busy && !configStore.busy && !configStore.error)
          onClicked: {
            root.close()
            root.run([root.isRecording ? "stop" : "start"])
          }
        }
      }

      Text {
        width: column.inner
        visible: !!configStore.error || !root.connected
        wrapMode: Text.WordWrap
        text: configStore.error || "Not connected to a server yet. Recordings still save locally. Add your server and token below to share links."
        color: configStore.error ? Color.urgent : Color.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      // ----- recent -----
      PanelSectionHeader { width: column.inner; text: "RECENT LINKS" }

      Text {
        visible: root.recent.length === 0
        text: "Shared clips show up here. Click one to copy its link."
        color: Color.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
      }

      Repeater {
        model: root.recent

        Rectangle {
          id: clipRow
          required property var modelData
          width: column.inner
          height: Style.spacing.controlHeight
          radius: Style.cornerRadius
          color: rowHover.containsMouse ? Color.menu.selectedBackground : "transparent"

          MouseArea {
            id: rowHover
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: clipProc.send("copy", clipRow.modelData.url)
          }

          Text {
            anchors.left: parent.left
            anchors.leftMargin: Style.spacing.sm
            anchors.verticalCenter: parent.verticalCenter
            text: {
              var ts = String(clipRow.modelData.ts || "")
              var d = Number(clipRow.modelData.duration || 0)
              var len = Math.floor(d / 60) + ":" + (Math.round(d % 60) < 10 ? "0" : "") + Math.round(d % 60)
              return (ts.length >= 16 ? ts.slice(5, 16).replace("T", " ") : ts) + "   " + len + "   " + clipRow.modelData.id
            }
            color: Color.foreground
            font.family: Style.font.family
            font.pixelSize: Style.font.body
          }

          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            PanelActionButton { iconText: "󰏌"; tooltipText: "Open"; onClicked: Qt.openUrlExternally(clipRow.modelData.url) }
            PanelActionButton { iconText: "󰆴"; tooltipText: "Take down"; onClicked: clipProc.send("unshare", clipRow.modelData.id) }
          }
        }
      }

      // ----- recording -----
      PanelSectionHeader { width: column.inner; text: "RECORDING" }

      Toggle { width: column.inner; label: "Camera bubble"; checked: root.config.camera === true; onClicked: root.setConfig("camera", !checked) }
      Toggle { width: column.inner; label: "Mirror camera"; checked: root.config.cameraMirror === true; onClicked: root.setConfig("cameraMirror", !checked) }
      Toggle { width: column.inner; label: "Microphone"; checked: root.config.mic === true; onClicked: root.setConfig("mic", !checked) }
      Toggle { width: column.inner; label: "System audio"; checked: root.config.systemAudio === true; onClicked: root.setConfig("systemAudio", !checked) }
      Toggle { width: column.inner; label: "3-2-1 countdown with mic check"; checked: root.config.countdown === true; onClicked: root.setConfig("countdown", !checked) }

      Row {
        spacing: Style.spacing.lg
        Column {
          spacing: Style.spacing.xs
          Text { text: "Camera corner"; color: Color.muted; font.family: Style.font.family; font.pixelSize: Style.font.caption }
          ButtonGroup {
            options: [
              { value: "top-left", label: "↖", tooltip: "Top left" }, { value: "top-right", label: "↗", tooltip: "Top right" },
              { value: "bottom-left", label: "↙", tooltip: "Bottom left" }, { value: "bottom-right", label: "↘", tooltip: "Bottom right" }
            ]
            value: String(root.config.cameraCorner || "bottom-left")
            onChanged: function(v) { root.setConfig("cameraCorner", v) }
          }
        }
        Column {
          spacing: Style.spacing.xs
          Text { text: "Camera size"; color: Color.muted; font.family: Style.font.family; font.pixelSize: Style.font.caption }
          ButtonGroup {
            options: [{ value: "small", label: "S", tooltip: "Small" }, { value: "medium", label: "M", tooltip: "Medium" }, { value: "large", label: "L", tooltip: "Large" }]
            value: String(root.config.cameraSize || "medium")
            onChanged: function(v) { root.setConfig("cameraSize", v) }
          }
        }
        Column {
          spacing: Style.spacing.xs
          Text { text: " "; font.pixelSize: Style.font.caption }
          Button { text: "Preview"; bordered: true; tooltipText: "Show or hide the camera where it will record"; onClicked: root.run(["camera"]) }
        }
      }

      // ----- server -----
      PanelSectionHeader { width: column.inner; text: "SERVER" }

      Text { text: "Clip site (e.g. https://clips.example.com)"; color: Color.muted; font.family: Style.font.family; font.pixelSize: Style.font.caption }
      TextField {
        width: column.inner
        text: String(root.config.server || "")
        placeholderText: "https://clips.example.com"
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        onEditingFinished: if (text !== String(root.config.server || "")) root.setConfig("server", text.trim())
      }

      Text { text: "Upload address (only if it isn't <site>/api/upload, e.g. a Tailscale address)"; width: column.inner; wrapMode: Text.WordWrap; color: Color.muted; font.family: Style.font.family; font.pixelSize: Style.font.caption }
      TextField {
        width: column.inner
        text: String(root.config.uploadUrl || "")
        placeholderText: "leave empty to use the clip site"
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        onEditingFinished: if (text !== String(root.config.uploadUrl || "")) root.setConfig("uploadUrl", text.trim())
      }

      Text { text: "Upload token (printed by the server installer)"; color: Color.muted; font.family: Style.font.family; font.pixelSize: Style.font.caption }
      TextField {
        width: column.inner
        password: true
        text: String(root.config.token || "")
        placeholderText: "token"
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        onEditingFinished: if (text !== String(root.config.token || "")) root.setConfig("token", text.trim())
      }

      Row {
        spacing: Style.spacing.md
        Button {
          text: root.testing ? "Testing…" : "Test connection"
          bordered: true
          enabled: !root.testing && !configStore.busy
          onClicked: { root.testing = true; root.testResult = ""; testProc.running = true }
        }
        Text {
          width: column.inner - x
          anchors.verticalCenter: parent.verticalCenter
          text: root.testResult
          wrapMode: Text.WordWrap
          color: root.testResult.indexOf("Connected") === 0 ? Color.foreground : Color.urgent
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
        }
      }
    }
  }
}
