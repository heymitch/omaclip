import QtQml
import Quickshell

ShellRoot {
  ConfigStore {
    id: store
    omaclip: Quickshell.env("CLI")
    property int step: 0

    onConfigChanged: if (config.mic !== undefined) Qt.callLater(check)
    function check() {
      if (step === 0 && config.mic && config.camera) {
        step++
        save("mic", false)
        save("camera", false)
        save("token", "panel-test-value")
        refresh()
        if (config.mic && config.camera) console.warn("waiting for confirmation")
      } else if (step === 1 && !config.mic && !config.camera && !error) {
        step++
        save("mic", "invalid")
      } else if (step === 2 && !config.mic && error) {
        console.warn("failed edit rejected")
        Qt.quit()
      } else {
        Qt.quit()
      }
    }
  }
}
