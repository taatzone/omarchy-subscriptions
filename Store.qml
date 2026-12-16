import QtQuick
import Quickshell.Io
import "Model.js" as Model

// The data file, shared by every bar on every monitor. Quick Notes
// (io.github.taatzone.quicknotes) keeps its notes the same way; the entries
// themselves are defined by Model.js.
//
// Nothing here reads or writes the file on the shell's thread. A short `sh`
// script reads it, in the background and under `timeout`, and only when it
// is a regular file no larger than `maxBytes`: the size is checked before
// anything is read, at most `maxBytes` is ever read, and a FIFO, a device or
// a stalled filesystem can't hold up the bar. Another script writes it.
//
// Every change is a read-modify-write of the file on disk, never of this
// bar's copy, one change at a time per bar:
// - Read the file as it is now. It must be a JSON list; anything else (a
//   typo from a hand edit, a truncated file) refuses the change and leaves
//   the file exactly as it is.
// - Apply the one change, and hand the new text to the write script with
//   the MD5 of the text that was read. Under `flock` on the file's folder,
//   so writers from every bar take turns, the script checks the file still
//   holds exactly what was read, and only then renames a new file over it,
//   atomically. If anything changed it meanwhile (another bar, a hand
//   edit), nothing is written, and the change starts again from a fresh
//   read, so no bar overwrites another's change.
// - A missing file is created by the read script with an empty list, by a
//   hard link that fails if anything appeared at the path meanwhile; an
//   existing file is never replaced except by a checked write.
// The remaining window: a program that doesn't take the lock (an editor, a
// sync tool) replacing the file between the check and the rename, a few
// microseconds, would be overwritten.
// When a change is refused, `error` says why and the last entries read stay
// on screen.
QtObject {
  id: root

  property string path: ""

  // The most the file may hold. A larger one is never read, and reported.
  property int maxBytes: 1000000

  // The most changes that may wait their turn. One more is refused ("busy")
  // rather than queued, so work can't pile up.
  readonly property int maxWaiting: 20

  // The entries to show, as `viewOf` gives them, as last read.
  property var items: []

  // "" when all is well, else why the last read or change failed:
  // "access" (the file can't be read or created, or isn't a regular file),
  // "emptyFile" (the file exists but is empty, and is left alone),
  // "invalid" (not a list), "tooLarge", "busy" (too many changes already
  // waiting; nothing was done), "wouldBeTooLarge" (the change would
  // make the file larger than `maxBytes`, so nothing was written), "write"
  // (the change couldn't be saved), or an error a Model change returned ("full", or a field that
  // isn't valid).
  property string error: ""

  // Every change settles later: saved, or refused with `error` set.
  signal changeSettled(string token, bool saved)

  // Prints a status line, then for "ok" the file's text: "ok", "access",
  // "empty" or "tooLarge". The path and limit are arguments, never part of
  // the script. Stopped, it removes its temporary file.
  readonly property string _readScript:
    'f=$1; max=$2; t=; ' +
    'trap \'[ -n "$t" ] && rm -f -- "$t"\' EXIT; trap "exit 1" TERM INT HUP; ' +
    'if [ ! -e "$f" ] && [ ! -L "$f" ]; then ' +
    '  mkdir -p -- "$(dirname -- "$f")" && t=$(mktemp -- "$f.XXXXXX") && ' +
    '  printf "[]\\n" > "$t" && ln -- "$t" "$f" 2>/dev/null; ' +
    'fi; ' +
    'if [ ! -f "$f" ] || [ ! -r "$f" ]; then echo access; exit 0; fi; ' +
    'n=$(wc -c < "$f") || { echo access; exit 0; }; ' +
    'if [ "$n" -gt "$max" ]; then echo tooLarge; exit 0; fi; ' +
    'if [ "$n" -eq 0 ]; then echo empty; exit 0; fi; ' +
    'echo ok; head -c "$max" -- "$f"'

  // Takes the new text on stdin and the MD5 of the text that was read as
  // an argument. Prints "saved", "changed" (the file isn't what was read;
  // nothing written), "busy" (another writer held the lock too long),
  // "tooLarge" (the new text is over the limit, so the reader would refuse
  // it; nothing written) or "write". A symlinked file is written through to
  // its target.
  readonly property string _writeScript:
    'f=$1; want=$2; max=$3; t=; ' +
    'trap \'[ -n "$t" ] && rm -f -- "$t"\' EXIT; trap "exit 1" TERM INT HUP; ' +
    'r=$(readlink -f -- "$f") && [ -f "$r" ] || { echo changed; exit 0; }; ' +
    't=$(mktemp -- "$r.XXXXXX") && cat > "$t" || { echo write; exit 0; }; ' +
    'n=$(wc -c < "$t") || { echo write; exit 0; }; ' +
    'if [ "$n" -gt "$max" ]; then echo tooLarge; exit 0; fi; ' +
    'sync -- "$t" || { echo write; exit 0; }; ' +
    'chmod --reference="$r" -- "$t" 2>/dev/null; ' +
    'exec 9< "$(dirname -- "$r")" && flock -w 3 9 || { echo busy; exit 0; }; ' +
    'have=$(head -c "$max" -- "$r" | md5sum) || { echo write; exit 0; }; ' +
    '[ "${have%% *}" = "$want" ] || { echo changed; exit 0; }; ' +
    'if mv -f -- "$t" "$r"; then t=; echo saved; else echo write; fi'

  // `timeout` ends each script after 4 seconds (and kills it a second
  // later); the timer behind it is a backstop.
  readonly property Process reader: Process {
    command: ["timeout", "-k", "1", "4", "sh", "-c", root._readScript, "sh", root.path, String(root.maxBytes)]
    stdout: StdioCollector { id: readOut }
    onExited: function(exitCode) { root._readDone(exitCode === 0 ? String(readOut.text) : "") }
  }

  readonly property Process writer: Process {
    property string want: ""
    property string input: ""
    property var entries: []
    command: ["timeout", "-k", "1", "4", "sh", "-c", root._writeScript, "sh", root.path, want, String(root.maxBytes)]
    stdinEnabled: true
    stdout: StdioCollector { id: writeOut }
    onStarted: { root.writer.write(root.writer.input); root.writer.stdinEnabled = false }
    onExited: function(exitCode) { root._writeDone(exitCode === 0 ? String(writeOut.text).trim() : "") }
  }

  readonly property Timer backstop: Timer {
    interval: 7000
    onTriggered: {
      if (root.reader.running) { root.reader.running = false; root._readDone("") }
      else if (root.writer.running) { root.writer.running = false; root._writeDone("") }
    }
  }

  // Watches the file, including changes from other bars and hand edits. It
  // never reads the file: each event re-arms it (which also picks up a file
  // that was missing) and, once events have stopped for a quarter second,
  // asks for one read through `refresh`. A burst of edits is one read.
  readonly property FileView watcher: FileView {
    path: root.path
    watchChanges: true
    preload: false
    printErrors: false
    onFileChanged: { root._rearm(); root.settle.restart() }
  }

  readonly property Timer settle: Timer {
    interval: 250
    onTriggered: root.refresh()
  }

  function _rearm() {
    Qt.callLater(function() { root.watcher.watchChanges = false; root.watcher.watchChanges = true })
  }

  // ---- One job at a time: { kind: "refresh" } or { kind: "change", fn, token, tries }
  property var _jobs: []
  property var _job: null

  function _enqueue(job) {
    root._jobs = root._jobs.concat([job])
    _next()
  }

  function _next() {
    if (root._job !== null || root._jobs.length === 0) return
    root._job = root._jobs[0]
    root._jobs = root._jobs.slice(1)
    _startRead()
  }

  function _startRead() {
    if (root.path === "") { root.error = "access"; _finish(false); return }
    backstop.restart()
    root.reader.running = true
  }

  function _finish(saved) {
    backstop.stop()
    var job = root._job
    root._job = null
    if (job && job.kind === "change") root.changeSettled(job.token, saved)
    Qt.callLater(root._next)
  }

  // Bytes the text takes as UTF-8, as the file holds it.
  function _utf8Length(s) {
    var n = 0
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i)
      if (c < 0x80) n += 1
      else if (c < 0x800) n += 2
      else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
        var d = s.charCodeAt(i + 1)
        if (d >= 0xDC00 && d <= 0xDFFF) { n += 4; i++ } else n += 3
      } else n += 3
    }
    return n
  }

  function _isReadError(e) {
    return e === "access" || e === "emptyFile" || e === "invalid" || e === "tooLarge"
  }

  property bool _armed: false

  function _readDone(output) {
    if (root._job === null) return
    backstop.stop()
    var cut = output.indexOf("\n")
    var status = cut < 0 ? output : output.slice(0, cut)
    if (status !== "ok") {
      root.error = status === "empty" ? "emptyFile" : status === "tooLarge" ? "tooLarge" : "access"
      _finish(false)
      return
    }
    if (!root._armed) { root._armed = true; _rearm() }
    var text = output.slice(cut + 1)
    var parsed = Model.parseFile(text)
    if (!parsed.ok) { root.error = parsed.error; _finish(false); return }
    root.items = root.viewOf(parsed.entries)
    var job = root._job
    if (job.kind === "refresh") {
      if (_isReadError(root.error)) root.error = ""
      _finish(true)
      return
    }
    var c = job.fn(parsed.entries)
    if (!c.ok) {
      root.error = c.error === "empty" ? "" : c.error
      _finish(false)
      return
    }
    if (c.entries === parsed.entries) { root.error = ""; _finish(true); return }
    var out = Model.serialise(c.entries)
    // The reader refuses a file over the limit, so a save that made one
    // would lock every bar out of it: refuse the change instead.
    if (_utf8Length(out) > root.maxBytes) {
      root.error = "wouldBeTooLarge"
      _finish(false)
      return
    }
    root.writer.want = Qt.md5(text)
    root.writer.input = out
    root.writer.entries = c.entries
    root.writer.stdinEnabled = true
    backstop.restart()
    root.writer.running = true
  }

  function _writeDone(answer) {
    if (root._job === null) return
    backstop.stop()
    if (answer === "saved") {
      root.items = root.viewOf(root.writer.entries)
      root.error = ""
      _finish(true)
} else if (answer === "tooLarge") {
      root.error = "wouldBeTooLarge"
      _finish(false)
    } else if ((answer === "changed" || answer === "busy") && ++root._job.tries < 5) {
      _startRead()
    } else {
      root.error = "write"
      _finish(false)
    }
  }

  // What the entries show as. A view that depends on more than the entries
  // (today's date, say) re-reads them through `refresh`.
  function viewOf(entries) { return Model.view(entries) }

  // Reads the file again (creating a missing one with an empty list, so
  // every bar has a file to watch). At most one read ever waits: anything
  // already waiting, a refresh or a change, reads the file when its turn
  // comes, which is all a refresh asks for.
  function refresh() {
    if (root._jobs.length > 0) return
    _enqueue({ kind: "refresh" })
  }

  // Forgets a failed save or a full list, e.g. when the panel opens again.
  // Read errors stay until the file can be read.
  function clearTransientError() {
    if (!_isReadError(root.error)) root.error = ""
  }

  property int _nextToken: 0

  // Applies fn(entries) -> { ok, entries } or { ok: false, error } to the
  // file as it is now. Returns a token; changeSettled(token, saved) follows.
  // A change takes the place of a waiting refresh, since it reads the file
  // first anyway. Past `maxWaiting` it is refused as "busy".
  function change(fn) {
    var token = "c" + (++root._nextToken)
    var waiting = root._jobs.filter(function(job) { return job.kind === "change" })
    if (waiting.length >= root.maxWaiting) {
      Qt.callLater(function() {
        root.error = "busy"
        root.changeSettled(token, false)
      })
      return token
    }
    root._jobs = waiting
    _enqueue({ kind: "change", fn: fn, token: token, tries: 0 })
    return token
  }

  function remove(id) {
    return change(function(entries) { return { ok: true, entries: Model.remove(entries, id) } })
  }

  onPathChanged: Qt.callLater(root.refresh)
  Component.onCompleted: root.refresh()
}
