import QtQml
import Quickshell.Io

// One process serializes panel edits and file watcher reloads. Only a read
// after the last writer exits can update the displayed capture settings.
Process {
  id: store
  required property string omaclip
  property var config: ({})
  property bool readFailed: false
  property string saveError: ""
  readonly property string error: readFailed ? "Couldn't read settings" : saveError
  property var edits: []
  property bool reloadRequested: false
  property bool writing: false
  readonly property bool busy: running || reloadRequested || edits.length > 0
  stdinEnabled: true
  stdout: StdioCollector { id: output; waitForEnd: true }

  function save(key, value) {
    if (!edits.length) saveError = ""
    edits = edits.concat([{ key: key, value: value }])
    pump()
  }

  function refresh() {
    reloadRequested = true
    pump()
  }

  function pump() {
    if (running || (!edits.length && !reloadRequested)) return
    writing = edits.length > 0
    reloadRequested = writing
    command = writing ? [omaclip, "config", "set", edits[0].key, "--stdin"]
                      : [omaclip, "config", "get"]
    running = true
  }

  onStarted: if (writing) write(String(edits[0].value) + "\n")
  onExited: function(code, status) {
    if (writing) {
      if (code !== 0 || status !== 0) saveError = "Couldn't save " + edits[0].key
      edits = edits.slice(1)
    } else if (!edits.length && !reloadRequested) {
      try {
        if (code !== 0 || status !== 0) throw new Error()
        config = JSON.parse(output.text)
        readFailed = false
      } catch (e) {
        readFailed = true
      }
    }
    Qt.callLater(store.pump)
  }
  Component.onCompleted: refresh()
}
