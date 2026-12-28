"""Exercise the real client with a private HOME and an allowlisted PATH."""
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "bin/omaclip"
TOKEN = "example-upload-credential"
LINK = "https://example.invalid/clip-id/"

# No display, recorder, camera, notification service, clipboard or network.
COMMANDS = r"""#!/bin/bash
name=${0##*/}
printf '%s %s\n' "$name" "$*" >>"$HOME/args"
pid="$XDG_RUNTIME_DIR/omarchy-screenrecord-pid"
path="$XDG_RUNTIME_DIR/omarchy-screenrecord-filename"
case "$name" in
  omarchy-capture-screenrecording)
    case "$1" in
      --status)
        if [[ -e $pid && -n $UNVERIFIED ]]; then exit 1; fi
        [[ -e $pid ]] ;;
      --stop-recording)
        file=$(<"$path")
        [[ $STOP == running ]] && exit 1
        rm -f "$pid" "$path"
        case "$STOP" in
          empty) exit 0 ;;
          failed) echo "$file"; exit 7 ;;
          wrong) echo "$HOME/clip A.mp4" ;;
          missing) rm "$file"; echo "$file" ;;
          *) echo "$file" ;;
        esac ;;
      *)
        echo "$*" >>"$HOME/starts"
        echo 123 >"$pid"
        echo "$HOME/$CLIP.mp4" >"$path"
        echo video >"$HOME/$CLIP.mp4" ;;
    esac ;;
  pgrep) [[ -e $pid ]] ;;
  omarchy-menu-select)
    if [[ -n $PAUSE_MENU ]]; then echo menu >&2; read -r go; fi
    [[ -n $PICK ]] && echo "$PICK" ;;
  omarchy-shell) [[ -z $SWAP ]] || cp "$SWAP" "$XDG_CONFIG_HOME/omaclip/config.json" ;;
  omarchy-notification-send) [[ $* != *" -p "* ]] || echo 12 ;;
  omarchy-capture-webcam-list|omarchy|busctl|sleep|pkill) exit 0 ;;
  ffmpeg) echo "max_volume: -42.0 dB" >&2 ;;
  curl)
    cat >"$HOME/headers"
    if [[ $* == *--config* ]]; then cat <&3 >"$HOME/url"; else : >"$HOME/url"; fi
    case "$* $(<"$HOME/url")" in
      *ping*) echo '{"ok":true}' ;;
      *DELETE*) echo '{"deleted":"clip-id"}' ;;
      *) echo '{"id":"clip-id","url":"https://example.invalid/clip-id/"}' ;;
    esac
    exit "${CURL_EXIT:-0}" ;;
  wl-copy) cat >"$HOME/clipboard"; exit "${COPY_EXIT:-0}" ;;
  flock)
    if [[ -n $CHECK_LOCK ]] && ! /usr/bin/flock -n "$@"; then echo blocked >&2; fi
    exec /usr/bin/flock "$@" ;;
  mv)
    if [[ ${!#} == */config.json ]]; then
      stat -c '%a %n' "${@: -2:1}" >>"$HOME/writes"
      [[ -z $FAIL_WRITE ]] || exit 1
      if [[ -n $PAUSE_SAVE ]]; then echo saving >&2; read -r go <&"$PAUSE_SAVE"; fi
    fi
    exec /usr/bin/mv "$@" ;;
  jq) exec /usr/bin/jq "$@" ;;
  *) exit 127 ;;
esac
"""


class Client(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.state = self.home / "state/omaclip"
        self.config = self.home / "config/omaclip/config.json"
        self.run_dir = self.home / "run"
        self.run_dir.mkdir()
        commands = self.home / "bin"
        commands.mkdir()
        for tool in "cat chmod cp cut date dirname du grep head mkdir mktemp rm sed seq stat tail tee".split():
            (commands / tool).symlink_to(shutil.which(tool))
        fake = commands / "fake"
        fake.write_text(COMMANDS)
        fake.chmod(0o700)
        for tool in ("omarchy-capture-screenrecording pgrep omarchy-menu-select omarchy-shell "
                     "omarchy-notification-send omarchy-capture-webcam-list omarchy busctl "
                     "sleep pkill ffmpeg curl wl-copy mv jq flock").split():
            (commands / tool).symlink_to(fake)
        self.settings = dict(camera=False, mic=False, countdown=False,
                             server="https://example.invalid", token=TOKEN)
        self.env = dict(HOME=str(self.home), PATH=str(commands), XDG_CONFIG_HOME=str(self.home / "config"),
                        XDG_STATE_HOME=str(self.home / "state"), XDG_RUNTIME_DIR=str(self.run_dir),
                        CLIP="clip A", LANG="C.UTF-8")

    def call(self, *args, ok=True, data="", **flags):
        result = subprocess.run([CLI, *args], input=data, env=self.env | flags, text=True,
                                capture_output=True, umask=0, timeout=8)
        self.assertEqual(result.returncode == 0, ok, (args, result.stderr))
        return result.stdout

    def configure(self, **overrides):
        self.config.parent.mkdir(parents=True, exist_ok=True)
        self.config.write_text(json.dumps(self.settings | overrides))

    def log(self):
        return (self.home / "args").read_text()

    def record(self, clip="clip A"):
        self.call("start", CLIP=clip)
        self.call("stop")

    def test_private_from_creation_and_repair_existing_modes(self):
        self.call("config", "set", "mic", "false")
        self.assertEqual(self.config.parent.stat().st_mode & 0o777, 0o700)
        self.assertEqual(self.state.stat().st_mode & 0o777, 0o700)
        self.assertTrue((self.home / "writes").read_text().startswith("600 "))
        self.configure()
        self.record()
        index = self.state / "clips.jsonl"
        index.touch(mode=0o644)
        index.chmod(0o644)
        self.state.chmod(0o755)
        self.call("recent")
        for path in [self.config, self.state, *self.state.rglob("*")]:
            self.assertEqual(path.stat().st_mode & 0o777, 0o700 if path.is_dir() else 0o600, path)

    def test_token_stdin_and_no_secret_or_link_in_arguments(self):
        self.configure(token="")
        self.call("config", "set", "token", data=TOKEN + "\n")
        self.assertEqual(json.loads(self.config.read_text())["token"], TOKEN)
        self.call("config", "set", "token", "unsafe-argument", ok=False)
        self.call("test")
        self.assertIn("Authorization: Bearer " + TOKEN, (self.home / "headers").read_text())
        self.record()
        self.call("share", PICK="Share link")
        self.assertEqual((self.home / "clipboard").read_text(), LINK)
        self.assertIn("Authorization: Bearer " + TOKEN, (self.home / "headers").read_text())
        self.call("unshare", "--stdin", data="clip-id\n")
        self.assertIn("Authorization: Bearer " + TOKEN, (self.home / "headers").read_text())
        self.assertEqual(json.loads(self.call("recent")), [])
        self.assertNotIn(TOKEN, self.log())
        self.assertNotIn(LINK, self.log())
        self.assertNotIn("clip-id", self.log())

    def test_private_history_is_bounded(self):
        self.configure()
        self.record()
        index = self.state / "clips.jsonl"
        index.write_text('{"id":"old"}\n' * 103)
        self.call("share", PICK="Share link")
        self.assertEqual(len(index.read_text().splitlines()), 100)
        self.assertEqual(json.loads(self.call("recent"))[0]["url"], LINK)
        self.assertEqual(index.stat().st_mode & 0o777, 0o600)

    def test_failed_stop_never_offers_shares_or_deletes_previous_clip(self):
        self.configure()
        self.record()
        self.call("start", CLIP="clip B")
        self.assertFalse((self.state / "last").exists())
        for failure in ("empty", "failed", "wrong", "missing"):
            with self.subTest(failure=failure):
                if failure != "empty":
                    self.call("start", CLIP="clip B")
                (self.home / "args").write_text("")
                self.call("stop", STOP=failure, ok=False)
                self.call("share", PICK="Share link", ok=False)
                self.call("delete", PICK="Delete recording", ok=False)
                self.assertFalse((self.state / "last").exists())
                self.assertNotIn("omarchy-menu-select", self.log())
                self.assertNotIn("curl ", self.log())
                self.assertTrue((self.home / "clip A.mp4").exists())
        self.assertIn("clip A.mp4", self.call("pending"))

    def test_rejected_stop_remains_owned_and_retryable(self):
        self.configure()
        self.call("start")
        self.call("stop", STOP="running", ok=False)
        self.assertEqual(json.loads(self.call("status"))["status"], "recording")
        self.call("stop", PICK="Keep local only")
        self.assertEqual(json.loads(self.call("status"))["status"], "idle")
        self.assertIn("clip A.mp4", self.log())
        self.assertFalse((self.state / "last").exists())

    def test_ambiguous_status_preserves_ownership_and_prevents_toggle(self):
        self.configure()
        self.call("start", UNVERIFIED="yes", ok=False)
        self.assertEqual(json.loads(self.call("status"))["status"], "recording")
        self.call("toggle", UNVERIFIED="yes", ok=False)
        self.assertEqual(len((self.home / "starts").read_text().splitlines()), 1)
        self.assertNotIn("--stop-recording", self.log())
        self.call("recording")
        self.call("stop", PICK="Keep local only")

    def test_foreign_recorder_is_never_stopped(self):
        self.configure()
        self.call("start")
        (self.run_dir / "omarchy-screenrecord-pid").write_text("789")
        self.call("stop", ok=False)
        self.call("toggle", ok=False)
        self.assertNotIn("--stop-recording", self.log())

    def test_replaced_recording_and_cancel_cannot_delete(self):
        self.configure()
        self.record()
        file = self.home / "clip A.mp4"
        self.call("delete", PICK="Cancel")
        self.assertTrue(file.exists())
        self.assertIn("omarchy-menu-select clip A.mp4", self.log())
        file.write_text("changed")
        self.call("delete", PICK="Delete recording", ok=False)
        self.call("share", PICK="Share link", ok=False)
        self.assertEqual(file.read_text(), "changed")
        self.assertNotIn("curl ", self.log())

    def test_failed_write_does_not_report_success_or_replace_settings(self):
        self.configure(mic=True)
        before = self.config.read_bytes()
        self.call("config", "set", "mic", "false", FAIL_WRITE="yes", ok=False)
        self.assertEqual(self.config.read_bytes(), before)
        self.assertFalse(list(self.config.parent.glob("*tmp*")))

    def test_invalid_settings_cannot_start_capture(self):
        for bad in ("", "{", '{"mic":"false"}', '{"camera":null}', '{}{}'):
            with self.subTest(bad=bad):
                self.configure()
                self.config.write_text(bad)
                self.call("start", ok=False)
                self.assertFalse((self.home / "starts").exists())
                self.assertNotIn("ffmpeg ", self.log())

    def test_one_settings_snapshot_for_countdown_camera_and_audio(self):
        self.configure(countdown=True, systemAudio=True)
        swap = self.home / "swap"
        swap.write_text(json.dumps(dict(mic=True, camera=True, systemAudio=False)))
        self.call("start", SWAP=str(swap))
        self.assertEqual((self.home / "starts").read_text().strip(), "--fullscreen --with-desktop-audio")
        self.assertNotIn("omarchy-capture-webcam-list", self.log())

    def test_failed_clipboard_keeps_link_without_reupload(self):
        self.configure()
        self.record()
        self.call("share", PICK="Share link", COPY_EXIT="1", ok=False)
        self.assertNotIn("Link copied", self.log())
        self.assertEqual(json.loads(self.call("recent"))[0]["url"], LINK)
        self.assertEqual(json.loads(self.call("status"))["status"], "idle")
        self.assertFalse((self.state / "last").exists())
        self.call("copy", "--stdin", data=LINK + "\n")
        self.assertEqual((self.home / "clipboard").read_text(), LINK)
        self.assertEqual(self.log().count("curl "), 1)

    def test_failed_upload_with_url_retains_selection(self):
        self.configure()
        self.record()
        self.call("share", PICK="Share link", CURL_EXIT="22", ok=False)
        self.assertNotIn("wl-copy ", self.log())
        self.assertEqual(json.loads(self.call("recent")), [])
        self.assertTrue((self.state / "last").exists())
        self.assertEqual(json.loads(self.call("status"))["status"], "idle")

    def test_panel_waits_for_writes_and_reloads_after_failure(self):
        self.configure(mic=True, camera=True)
        shutil.copy(ROOT / "ConfigStore.qml", self.home)
        shutil.copy(ROOT / "tests/store.qml", self.home / "shell.qml")
        result = subprocess.run([shutil.which("qs"), "--no-color", "-p", self.home / "shell.qml"],
                                env=self.env | dict(CLI=str(CLI), QT_QPA_PLATFORM="offscreen",
                                                    DBUS_SESSION_BUS_ADDRESS=f"unix:path={self.home}/no-bus"),
                                text=True, capture_output=True, timeout=8)
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertIn("waiting for confirmation", output)
        self.assertIn("failed edit rejected", output)
        self.assertEqual(json.loads(self.config.read_text())["token"], "panel-test-value")
        self.assertNotIn("panel-test-value", output + self.log())

    def background(self, *args, fds=(), **flags):
        process = subprocess.Popen([CLI, *args], env=self.env | flags, pass_fds=fds,
                                   stdin=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.addCleanup(process.communicate, timeout=5)
        self.addCleanup(process.kill)
        return process

    def wait_for(self, process, event):
        self.assertTrue(select.select([process.stderr], [], [], 5)[0], event)
        self.assertEqual(process.stderr.readline().strip(), event)

    def test_racing_writers_serialize_before_reading(self):
        self.configure(mic=True, camera=True)
        read, release = os.pipe()
        with os.fdopen(read) as gate, os.fdopen(release, "w") as signal:
            first = self.background("config", "set", "mic", "false",
                                    fds=(gate.fileno(),), PAUSE_SAVE=str(read))
            self.wait_for(first, "saving")
            second = self.background("config", "set", "camera", "false", CHECK_LOCK="1")
            self.wait_for(second, "blocked")
            print("continue", file=signal, flush=True)
            self.assertEqual(first.wait(timeout=5), 0)
            self.assertEqual(second.wait(timeout=5), 0)
        config = json.loads(self.config.read_text())
        self.assertFalse(config["mic"])
        self.assertFalse(config["camera"])
        writes = (self.home / "writes").read_text().splitlines()
        self.assertEqual(len(set(writes)), 2)

    def test_start_waits_for_settings_already_being_saved(self):
        self.configure(mic=True)
        read, release = os.pipe()
        with os.fdopen(read) as gate, os.fdopen(release, "w") as signal:
            writer = self.background("config", "set", "mic", "false",
                                     fds=(gate.fileno(),), PAUSE_SAVE=str(read))
            self.wait_for(writer, "saving")
            start = self.background("start", CHECK_LOCK="1")
            self.wait_for(start, "blocked")
            print("continue", file=signal, flush=True)
            self.assertEqual(writer.wait(timeout=5), 0)
            self.assertEqual(start.wait(timeout=5), 0)
        self.assertNotIn("--with-microphone-audio", (self.home / "starts").read_text())

    def test_old_menu_cannot_act_after_new_recording(self):
        self.configure()
        self.record()
        old = self.background("delete", PAUSE_MENU="1", PICK="Delete recording")
        self.wait_for(old, "menu")
        self.record("clip B")
        print("continue", file=old.stdin, flush=True)
        self.assertNotEqual(old.wait(timeout=5), 0)
        self.assertTrue((self.home / "clip A.mp4").exists())
        self.assertTrue((self.home / "clip B.mp4").exists())
        old_id = next(line.split()[0] for line in self.call("pending").splitlines() if "clip A" in line)
        self.call("delete", "--pending", old_id, PICK="Delete recording")
        self.assertFalse((self.home / "clip A.mp4").exists())
        self.assertIn("clip B", self.call("pending"))
