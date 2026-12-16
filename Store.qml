import QtQuick
import Quickshell.Io
import "Model.js" as Model

// The data file, shared by every bar on every monitor. This is Quick Notes'
// store (io.github.taatzone.quicknotes) with its names made generic; the
// entries themselves are defined by Model.js.
//
// Every change is a read-modify-write of the file on disk, never of this
// bar's copy: read the file as it is now, apply the one change, and write it
// back atomically. Reads and writes block, and every bar runs on the shell's
// one thread, so no other bar can write in between.
//
// The file is replaced only right after a successful read of it:
// - Text read back means the read succeeded. It must be a JSON list; anything
//   else (a typo from a hand edit, a truncated file) refuses every change and
//   leaves the file exactly as it is. The change is written atomically in the
//   same step as the read, and read back.
// - No text means the file is missing, empty, or can't be read; a blocking
//   FileView read reports all three the same way. Such a file is never
//   written through FileView. Instead `prepare` creates a missing file with
//   an empty list, by a hard link that fails if anything appeared at the
//   path meanwhile (see `_prepareScript`), and touches nothing else: an
//   existing empty file is left as it is, and reported. Then the file is
//   read again, and changes go ahead only if that read returns text.
// - The remaining window is between a successful read and the atomic write
//   right after it, in the same step: another program replacing the file in
//   those microseconds would be overwritten. Closing it needs a lock that
//   every writer honours, which editors and sync tools don't.
// When a change is refused, `error` says why and the last entries read stay
// on screen.
QtObject {
  id: root

  property string path: ""

  // The entries to show, as Model.view gives them, as last read.
  property var items: []

  // "" when all is well, else why the last read or change failed:
  // "access" (the file can't be read, or created), "emptyFile" (the file
  // exists but is empty, and is left alone), "invalid" (not a list),
  // "tooLarge", "write" (the change couldn't be saved), or an error a Model
  // change returned ("full", or a field that isn't valid).
  property string error: ""

  // A change that waited for `prepare` and has now been saved or refused.
  signal changeSettled(string token, bool saved)

  readonly property FileView store: FileView {
    path: root.path
    preload: false
    atomicWrites: true
    blockAllReads: true
    blockWrites: true
    printErrors: false
  }

  // Watches the file, including changes from other bars and hand edits.
  // Kept apart from `store`, as Commons' WatchedFile does, so a reload never
  // replaces the watcher mid-change.
  readonly property FileView watcher: FileView {
    path: root.path
    watchChanges: true
    preload: false
    printErrors: false
    onFileChanged: { reload(); root.refresh() }
  }

  // Creates a missing file holding an empty list, and never touches an
  // existing one. The list is written to a new temporary file beside it,
  // which is then hard-linked into place: a link fails if anything exists at
  // the path by then (another bar's file, a sync tool's, an empty file), so
  // nothing is ever replaced, and the file never appears empty. It prints
  // what it found: "created", "exists" (created meanwhile by someone else),
  // "empty" (an existing, empty file, left alone), or "other".
  // The path is passed as an argument, never into the script. Stopped, it
  // removes its temporary file.
  readonly property string _prepareScript:
    'f=$1; t=; ' +
    'trap \'[ -n "$t" ] && rm -f -- "$t"\' EXIT; trap "exit 1" TERM INT HUP; ' +
    'if [ ! -e "$f" ] && [ ! -L "$f" ]; then ' +
    '  mkdir -p -- "$(dirname -- "$f")" && t=$(mktemp -- "$f.XXXXXX") && ' +
    '  printf "[]\\n" > "$t" && ' +
    '  { if ln -- "$t" "$f" 2>/dev/null; then echo created; else echo exists; fi; }; ' +
    'elif [ -f "$f" ] && [ ! -s "$f" ]; then echo empty; ' +
    'else echo other; fi'

  // `timeout` ends the script after 4 seconds (and kills it a second later
  // if it lingers), so it can't hang on a stuck filesystem.
  readonly property Process prepare: Process {
    command: ["timeout", "-k", "1", "4", "sh", "-c", root._prepareScript, "sh", root.path]
    stdout: StdioCollector {
      onStreamFinished: root._prepared(String(text).trim())
    }
  }

  // A backstop past `timeout`'s own limit: stop the script, then settle what
  // waited for it. A file that still reads back no text is then refused.
  readonly property Timer prepareTimeout: Timer {
    interval: 6000
    onTriggered: {
      root.prepare.running = false
      root._prepared("")
    }
  }

  // Changes waiting for `prepare`: [{ change, token }].
  property var _waiting: []
  property bool _preparing: false
  property bool _refreshWaiting: false

  function _prepare() {
    if (root._preparing) return
    root._preparing = true
    prepareTimeout.restart()
    prepare.running = true
  }

  function _isReadError(e) {
    return e === "access" || e === "emptyFile" || e === "invalid" || e === "tooLarge"
  }

  // Why a file that read back no text, even after `prepare`, can't be used.
  function _blankError(answer) { return answer === "empty" ? "emptyFile" : "access" }

  // A watcher set up while the file was missing never fires, and every bar
  // sets its watcher up as it starts, before any bar may have created the
  // file. So once a read finds the file, the watcher is set up again (after
  // the current event, so it doesn't join a read still under way), and a
  // change made from another bar then shows up here too.
  property bool _watchingFile: false

  function _sawFile(exists) {
    if (!exists) { root._watchingFile = false; return }
    if (root._watchingFile) return
    root._watchingFile = true
    Qt.callLater(function() { root.watcher.reload() })
  }

  // { ok: true, entries } for a file read back with text, { ok: true,
  // blank: true } for one read back with none (missing, empty or
  // unreadable: unknown), or { ok: false, error }.
  function _read() {
    if (root.path === "") return { ok: false, error: "access" }
    store.reload()
    var text = store.text()
    _sawFile(text !== "")
    if (text === "") return { ok: true, blank: true }
    var parsed = Model.parseFile(text)
    if (parsed.ok) parsed.blank = false
    return parsed
  }

  // Writes atomically and reads back.
  function _write(entries) {
    var text = Model.serialise(entries)
    store.setText(text)
    store.reload()
    var saved = store.text() === text
    _sawFile(store.text() !== "")
    return saved
  }

  // Applies one change to the file as it is now, writing only right after a
  // successful read. Returns "saved", "refused", or "blank" (the file read
  // back no text; nothing was written).
  function _apply(change) {
    var r = _read()
    if (!r.ok) { root.error = r.error; return "refused" }
    if (r.blank) return "blank"
    root.items = root.viewOf(r.entries)
    var c = change(r.entries)
    if (!c.ok) {
      root.error = c.error === "empty" ? "" : c.error
      return "refused"
    }
    if (c.entries !== r.entries && !_write(c.entries)) {
      root.error = "write"
      return "refused"
    }
    root.items = root.viewOf(c.entries)
    root.error = ""
    return "saved"
  }

  // What the entries show as. A view that depends on more than the entries
  // (today's date, say) re-reads them through `refresh`.
  function viewOf(entries) { return Model.view(entries) }

  function _keep(entries) { return { ok: true, entries: entries } }

  // `prepare` finished (or was stopped): retry what waited for it, in order,
  // each as its own read-modify-write. A file that still reads back no text
  // is empty or can't be read, and every change is refused.
  function _prepared(answer) {
    if (!root._preparing) return
    root._preparing = false
    prepareTimeout.stop()
    var waiting = root._waiting
    root._waiting = []
    if (root._refreshWaiting) {
      root._refreshWaiting = false
      var r = _read()
      if (!r.ok) root.error = r.error
      else if (r.blank) root.error = _blankError(answer)
      else {
        root.items = root.viewOf(r.entries)
        if (_isReadError(root.error)) root.error = ""
      }
    }
    for (var i = 0; i < waiting.length; i++) {
      var result = _apply(waiting[i].change)
      if (result === "blank") root.error = _blankError(answer)
      root.changeSettled(waiting[i].token, result === "saved")
    }
  }

  // Reads the file again. A missing file is created with an empty list by
  // `prepare`, so every bar has a file to watch.
  function refresh() {
    var r = _read()
    if (!r.ok) { root.error = r.error; return }
    if (r.blank) { root._refreshWaiting = true; _prepare(); return }
    root.items = root.viewOf(r.entries)
    if (_isReadError(root.error)) root.error = ""
  }

  // Forgets a failed save or a full list, e.g. when the panel opens again.
  // Read errors stay until the file can be read.
  function clearTransientError() {
    if (!_isReadError(root.error)) root.error = ""
  }

  property int _nextToken: 0

  // Returns "saved", "refused", or a token: the change is waiting for
  // `prepare`, and changeSettled(token, saved) reports how it went.
  function _mutate(change) {
    var result = _apply(change)
    if (result !== "blank") return result
    var token = "c" + (++root._nextToken)
    root._waiting = root._waiting.concat([{ change: change, token: token }])
    _prepare()
    return token
  }

  // Applies change(entries) -> { ok, entries } or { ok: false, error } to
  // the file as it is now. Returns "saved", "refused", or a token.
  function change(fn) { return _mutate(fn) }

  function remove(id) {
    return _mutate(function(entries) { return _keep(Model.remove(entries, id)) })
  }

  onPathChanged: Qt.callLater(root.refresh)
  Component.onCompleted: root.refresh()
}
