import QtQuick
import QtQuick.Controls as QQC
import Quickshell
import qs.Commons
import qs.Ui

// The panel body: setup, unlock, the searchable key list, and the editor.
// The host owns the window, sizes this to fill it, and routes
// Up/Down/Escape/Tab here.
Column {
  id: view

  required property var vault
  property color foreground: Color.foreground
  property string fontFamily: Style.font.family

  readonly property string mode: {
    if (!vault.loaded) return "loading"
    if (settingsOpen) return "settings"
    if (!vault.initialized) return "setup"
    if (!vault.unlocked) return "locked"
    if (codesEntry !== null) return "codes"
    return editing ? "edit" : "list"
  }

  property bool editing: false
  // The value being edited is 2FA backup codes, one per line.
  property bool editCodes: false
  // The backup-code key being shown, its codes as { code, used }, and the
  // selected one.
  property var codesEntry: null
  property var codes: []
  property int codeIndex: 0

  // Existing groups offered under the env field while it has focus;
  // envIndex is the highlighted one, -1 for none.
  property int envIndex: -1
  property bool envListClosed: false
  readonly property var envSuggestions: {
    var typed = editEnv.text.trim()
    var terms = typed.toLowerCase().split(/\s+/).filter(function(t) { return t !== "" })
    var out = []
    vault.entries.forEach(function(e) {
      if (out.indexOf(e.env) !== -1) return
      var env = e.env.toLowerCase()
      if (terms.every(function(t) { return env.indexOf(t) !== -1 })) out.push(e.env)
    })
    return out.length === 1 && out[0] === typed ? [] : out
  }
  readonly property bool envListOpen: mode === "edit" && editEnv.activeFocus && !envListClosed && envSuggestions.length > 0
  property bool settingsOpen: false
  // Auto-lock minutes being edited in the settings; 0 = never.
  property int settingsTtl: 15
  readonly property var lockStops: [5, 15, 30, 60, 120, 240, 480, 1440, 0]
  readonly property int lockStopIndex: lockStops.indexOf(settingsTtl)

  function lockLabel(minutes) {
    if (minutes === 0) return "Never"
    if (minutes % 1440 === 0) return minutes / 1440 + (minutes === 1440 ? " day" : " days")
    if (minutes % 60 === 0) return minutes / 60 + (minutes === 60 ? " hour" : " hours")
    return minutes + " min"
  }

  // The stop closest to a custom value, so the slider still points somewhere sensible.
  function nearestLockStop(minutes) {
    if (minutes === 0) return lockStops.length - 1
    var best = 0
    for (var i = 1; i < lockStops.length - 1; i++)
      if (Math.abs(lockStops[i] - minutes) < Math.abs(lockStops[best] - minutes)) best = i
    return best
  }
  property string editOldEnv: ""
  property string editOldKey: ""
  property bool showValue: false

  property int selectedIndex: 0
  // The entry the host's confirm dialog is asking about, or null.
  property var deleteCandidate: null
  property string renamingEnv: ""
  property string copiedId: ""
  property string copiedWhat: ""


  readonly property var filtered: {
    var terms = search.text.toLowerCase().split(/\s+/).filter(function(t) { return t !== "" })
    return vault.entries.filter(function(e) {
      var hay = (e.env + " " + e.key).toLowerCase()
      return terms.every(function(t) { return hay.indexOf(t) !== -1 })
    })
  }

  // `filtered` arrives grouped by env (the CLI lists env by env); the list
  // shows it with a header above each env's keys.
  readonly property var rows: {
    var out = [], group = null
    for (var i = 0; i < filtered.length; i++) {
      var e = filtered[i]
      if (!group || group.env !== e.env) { group = { header: true, env: e.env, count: 0 }; out.push(group) }
      group.count++
      out.push({ header: false, env: e.env, key: e.key, codes: e.codes, entryIndex: i })
    }
    return out
  }

  spacing: Style.space(10)

  onModeChanged: Qt.callLater(view.focusInput)
  onFilteredChanged: view.selectedIndex = Math.min(view.selectedIndex, Math.max(0, filtered.length - 1))

  Connections {
    target: view.vault
    function onUnlockedNow() { search.text = "" }
    function onUnlockedChanged() {
      if (view.vault.unlocked) return
      view.cancelEdit()
      view.closeCodes()
      view.renamingEnv = ""
      view.deleteCandidate = null
    }
  }

  function focusInput() {
    var value = view.editCodes ? codesArea : editValue
    var target = { setup: setupPass, locked: unlockPass, list: search, settings: settingsDir, codes: codesList, edit: editEnv.text === "" ? editEnv : (editKey.text === "" ? editKey : value) }[view.mode]
    if (!target) return
    if (target === search) search.selectAll()
    target.forceActiveFocus()
  }

  // Called when the panel closes, which any outside click does. Drafts and
  // search survive so you can go copy a value and come back; passphrases don't.
  function reset() {
    setupPass.text = ""
    setupConfirm.text = ""
    unlockPass.text = ""
    view.deleteCandidate = null
    view.closeCodes()
  }

  // Escape: leave a rename or the editor first, then let the host close.
  function back() {
    if (view.settingsOpen) { view.settingsOpen = false; return true }
    if (view.renamingEnv !== "") { view.cancelRename(); return true }
    if (view.mode === "codes") { view.closeCodes(); return true }
    if (view.envListOpen) { view.envListClosed = true; return true }
    if (view.mode !== "edit") return false
    view.cancelEdit()
    return true
  }

  function validEnv(env) {
    return /^[A-Za-z0-9][A-Za-z0-9._-]*\/[A-Za-z0-9][A-Za-z0-9._-]*$/.test(env) && env.indexOf("..") === -1
  }

  function startRename(env) {
    view.renamingEnv = env
  }

  function cancelRename() {
    view.renamingEnv = ""
    Qt.callLater(view.focusInput)
  }

  function submitRename(from, to) {
    to = to.trim()
    if (to === from) { view.cancelRename(); return }
    if (!view.validEnv(to)) { view.vault.error = "Env must look like project/env"; return }
    view.vault.renameEnv(from, to, function() { view.cancelRename() })
  }

  // Tab/Shift+Tab within a form; false when the mode has no form so the
  // host can switch panels instead.
  function cycleFocus(direction) {
    var fields = {
      setup: [setupPass, setupConfirm],
      edit: [editEnv, editKey, codesToggle, view.editCodes ? codesArea : editValue],
      settings: [settingsDir, githubToggle].concat(githubToggle.checked ? [settingsRemote] : [])
        .concat([driveToggle]).concat(driveToggle.checked ? [settingsDrive, driveIdentityToggle] : []).concat([lockSlider, ttlField.field, lockToggle])
    }[view.mode]
    if (!fields) return false
    var current = fields.findIndex(function(f) { return f.activeFocus })
    var next = fields[(current + direction + fields.length) % fields.length]
    next.forceActiveFocus()
    view.revealSetting(next === ttlField.field ? ttlField : next)
    return true
  }

  function moveSelection(delta) {
    if (view.envListOpen) {
      view.envIndex = Math.max(-1, Math.min(view.envIndex + delta, view.envSuggestions.length - 1))
      if (view.envIndex >= 0) envList.positionViewAtIndex(view.envIndex, ListView.Contain)
      return
    }
    if (view.mode === "codes" && view.codes.length > 0) {
      view.codeIndex = Math.max(0, Math.min(view.codeIndex + delta, view.codes.length - 1))
      codesList.positionViewAtIndex(view.codeIndex, ListView.Contain)
      return
    }
    if (view.mode !== "list" || view.filtered.length === 0) return
    view.selectedIndex = Math.max(0, Math.min(view.selectedIndex + delta, view.filtered.length - 1))
    var at = view.rows.findIndex(function(r) { return !r.header && r.entryIndex === view.selectedIndex })
    if (at > 0 && view.rows[at - 1].header) list.positionViewAtIndex(at - 1, ListView.Contain)
    list.positionViewAtIndex(at, ListView.Contain)
  }

  function entryId(e) { return e.env + "\n" + e.key }

  function copyEntry(e, what) {
    // Backup codes open as a list instead, to copy one code at a time; their
    // name or KEY=value line is no use on the clipboard.
    if (e.codes) { view.openCodes(e); return }
    view.vault.copy(e.env, e.key, what)
    view.copiedId = view.entryId(e)
    view.copiedWhat = what
    copiedTimer.restart()
  }

  // env: the group to add to; otherwise the selected key's group.
  function startAdd(env) {
    var current = view.filtered[view.selectedIndex]
    view.editOldEnv = ""
    view.editOldKey = ""
    editEnv.text = env || (current ? current.env : "")
    editKey.text = ""
    editValue.text = ""
    codesArea.text = ""
    view.editCodes = false
    view.showValue = false
    view.editing = true
  }

  function startEdit(e) {
    view.vault.reveal(e.env, e.key, function(value) {
      view.editOldEnv = e.env
      view.editOldKey = e.key
      editEnv.text = e.env
      editKey.text = e.key
      view.editCodes = !!e.codes
      editValue.text = e.codes ? "" : value
      codesArea.text = e.codes ? value.split(",").join("\n") : ""
      view.showValue = false
      view.editing = true
    })
  }

  // Carries what's typed over: comma-separated in the value field, one code
  // per line in the codes field.
  function setEditCodes(on) {
    if (on === view.editCodes) return
    function parts(text, sep) {
      return text.split(sep).map(function(s) { return s.trim() }).filter(function(s) { return s !== "" })
    }
    if (on) codesArea.text = parts(editValue.text, ",").join("\n")
    else editValue.text = parts(codesArea.text, "\n").join(",")
    view.editCodes = on
  }

  function openCodes(e) {
    view.vault.reveal(e.env, e.key, function(value) {
      view.codes = value === "" ? [] : value.split(",").map(function(c) {
        return { code: c.replace(/^~/, ""), used: c.charAt(0) === "~" }
      })
      view.codeIndex = Math.max(0, view.codes.findIndex(function(c) { return !c.used }))
      view.showValue = false
      view.codesEntry = e
    })
  }

  function closeCodes() {
    view.codesEntry = null
    view.codes = []
  }

  function markCode(i, used) {
    if (!view.codes[i]) return
    var next = view.codes.slice()
    next[i] = { code: next[i].code, used: used }
    view.codes = next
  }

  function copyCode(i) {
    var e = view.codesEntry
    if (!e || !view.codes[i] || view.vault.busy) return
    view.vault.useCode(e.env, e.key, i + 1, "", function() { view.markCode(i, true) })
    view.copiedId = "code\n" + i
    copiedTimer.restart()
  }

  function toggleCode(i) {
    var e = view.codesEntry, c = view.codes[i]
    if (!e || !c || view.vault.busy) return
    view.vault.useCode(e.env, e.key, i + 1, c.used ? "unused" : "used", function() { view.markCode(i, !c.used) })
  }

  function editSelected() {
    var e = view.filtered[view.selectedIndex]
    if (e) view.startEdit(e)
  }

  // "KEY=value" (also "export KEY=value", quoted or not) typed or pasted into
  // the env or key field splits into key and value. Neither field can hold
  // "=", so there's no ambiguity; values keep theirs.
  function splitAssignment(field) {
    var m = /^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$/.exec(field.text)
    if (!m) return
    var value = m[2].trim()
    var quoted = /^(["'])(.*)\1$/.exec(value)
    if (quoted) value = quoted[2]
    if (field === editEnv) editEnv.text = ""
    editKey.text = m[1]
    editValue.text = value
    if (editEnv.text === "") editEnv.forceActiveFocus()
    else editValue.forceActiveFocus()
  }

  // Ctrl+D in the editor deletes the key being edited.
  function editorKey(event) {
    if (event.key !== Qt.Key_D || !(event.modifiers & Qt.ControlModifier)) return
    view.deleteEditing()
    event.accepted = true
  }

  function pickEnv(env) {
    editEnv.text = env
    view.envListClosed = true
    view.focusInput()
  }

  function cancelEdit() {
    editValue.text = ""
    codesArea.text = ""
    view.editing = false
  }

  function save() {
    var env = editEnv.text.trim()
    var key = editKey.text.trim()
    if (!view.validEnv(env)) {
      view.vault.error = "Env must look like project/env"
      return
    }
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(key)) {
      // 2FA_BACKUP_CODES -> BACKUP_CODES_2FA
      var lead = /^([0-9][A-Za-z0-9]*)_(.+)$/.exec(key)
      // Invisible characters spelled out, so a key that looks right shows why it isn't.
      var shown = key.replace(/[^\x21-\x7e]/g, function(c) { return "<U+" + c.charCodeAt(0).toString(16).toUpperCase() + ">" })
      view.vault.error = /^[0-9]/.test(key)
        ? "Key can't start with a digit, like an env var: try " + (lead ? lead[2] + "_" + lead[1] : "_" + key)
        : "Key must be letters, digits and underscores, got: " + (shown || "nothing")
      return
    }
    var value = view.editCodes ? codesArea.text : editValue.text
    view.vault.save(env, key, value, view.editOldEnv, view.editOldKey, view.editCodes, function() { view.cancelEdit() })
  }

  // Deleting is only offered while editing a key or renaming a group, and
  // always goes through the host's confirm dialog. A group's candidate has
  // an empty key and its key count.
  function deleteEditing() {
    if (view.mode !== "edit" || view.editOldKey === "") return
    view.deleteCandidate = { env: view.editOldEnv, key: view.editOldKey }
  }

  function deleteGroup(env) {
    var count = view.vault.entries.filter(function(e) { return e.env === env }).length
    view.deleteCandidate = { env: env, key: "", count: count }
  }

  function confirmDelete() {
    var e = view.deleteCandidate
    view.deleteCandidate = null
    if (!e) return
    if (e.key === "") {
      view.cancelRename()
      view.vault.removeEnv(e.env)
    } else {
      view.cancelEdit()
      view.vault.remove(e.env, e.key)
    }
    Qt.callLater(view.focusInput)
  }

  // Back to the editor, or out of the rename for a group.
  function cancelDelete() {
    var e = view.deleteCandidate
    view.deleteCandidate = null
    if (e && e.key === "") view.cancelRename()
    else Qt.callLater(view.focusInput)
  }

  function openSettings() {
    var c = view.vault.config
    var sync = c.sync || ["github"]
    settingsDir.text = c.dir || ""
    githubToggle.checked = sync.indexOf("github") !== -1
    settingsRemote.text = c.remote || ""
    driveToggle.checked = sync.indexOf("drive") !== -1
    settingsDrive.text = c.drive || ""
    driveIdentityToggle.checked = c.driveIdentity === true
    view.settingsTtl = Math.round((c.ttl === undefined ? 900 : c.ttl) / 60)
    lockToggle.checked = c.lockOnScreenLock !== false
    settingsScroll.contentY = 0
    view.settingsOpen = true
  }

  // Only what changed, in an order where each step can rely on the last:
  // the repo folder first, so a remote lands on the right repo, and the
  // targets' remotes before they're switched on. A target switched off
  // keeps its remote, for when it's switched back on.
  function saveSettings() {
    var c = view.vault.config, changes = []
    if (driveToggle.checked && settingsDrive.text.trim() === "") {
      view.vault.error = "Network drive needs a folder"
      settingsDrive.forceActiveFocus()
      return
    }
    var dir = settingsDir.text.trim()
    if (dir !== (c.dir || "")) changes.push(["dir", dir])
    if (githubToggle.checked && settingsRemote.text.trim() !== (c.remote || ""))
      changes.push(["remote", settingsRemote.text.trim()])
    if (driveToggle.checked && settingsDrive.text.trim() !== (c.drive || ""))
      changes.push(["drive", settingsDrive.text.trim()])
    if (driveIdentityToggle.checked !== (c.driveIdentity === true))
      changes.push(["drive-identity", driveIdentityToggle.checked ? "true" : "false"])
    var sync = [githubToggle.checked ? "github" : "", driveToggle.checked ? "drive" : ""].filter(function(t) { return t }).join(",") || "local"
    if (sync !== ((c.sync || ["github"]).join(",") || "local")) changes.push(["sync", sync])
    if (view.settingsTtl * 60 !== (c.ttl === undefined ? 900 : c.ttl)) changes.push(["ttl", view.settingsTtl * 60])
    if (lockToggle.checked !== (c.lockOnScreenLock !== false))
      changes.push(["lock-on-screen-lock", lockToggle.checked ? "true" : "false"])
    view.vault.saveConfig(changes, function() { view.settingsOpen = false })
  }

  function submitSetup() {
    if (setupPass.text === "") return
    if (setupPass.text !== setupConfirm.text) { view.vault.error = "Passphrases don't match"; return }
    view.vault.init(setupPass.text)
    setupPass.text = ""
    setupConfirm.text = ""
  }

  function submitUnlock() {
    if (unlockPass.text === "") return
    view.vault.unlock(unlockPass.text)
    unlockPass.text = ""
  }

  Timer { id: copiedTimer; interval: 1500; onTriggered: view.copiedId = "" }

  // --- header ---------------------------------------------------------------

  Item {
    width: parent.width
    height: Math.max(glyph.height, headerText.height, actions.height)

    Text {
      id: glyph
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      text: view.vault.unlocked ? String.fromCodePoint(0xF0FC6) : String.fromCodePoint(0xF033E)
      color: Color.accent
      font.family: view.fontFamily
      font.pixelSize: Style.space(30)
    }

    Column {
      id: headerText
      anchors.left: glyph.right
      anchors.leftMargin: Style.space(12)
      anchors.right: actions.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      Text {
        text: "Secrets"
        color: view.foreground
        font.family: view.fontFamily
        font.pixelSize: Style.font.title
        font.bold: true
      }

      Text {
        width: parent.width
        elide: Text.ElideRight
        text: {
          if (view.mode === "loading") return "…"
          if (view.mode === "settings") return "Settings"
          if (view.mode === "setup") return "Not set up yet"
          if (view.mode === "locked") return "Locked"
          var parts = [view.vault.expires === "perm" || view.vault.expires === "" ? "Unlocked" : "Locks in " + view.vault.expires]
          if (view.vault.unpushed > 0) parts.push(view.vault.unpushed + " unpushed")
          return parts.join(" · ")
        }
        color: Util.alpha(view.foreground, 0.64)
        font.family: view.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    Row {
      id: actions
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)

      PanelActionButton {
        iconText: String.fromCodePoint(0xF0415)
        tooltipText: "Add a secret (Ctrl+N)"
        foreground: view.foreground
        fontFamily: view.fontFamily
        visible: view.mode === "list"
        onClicked: view.startAdd()
      }
      PanelActionButton {
        iconText: view.vault.syncing ? "" : String.fromCodePoint(0xF04E6)
        tooltipText: view.vault.remote ? "Sync now" : "No sync target set up"
        foreground: view.foreground
        fontFamily: view.fontFamily
        visible: view.vault.unlocked && (view.vault.config.sync || ["github"]).length > 0 && view.mode !== "settings"
        enabled: view.vault.remote && !view.vault.busy
        onClicked: view.vault.sync()

        // Spins while a sync runs; the button's own glyph is blanked meanwhile.
        // It rotates around the glyph's ink, not its text box: the two
        // centers differ, and spinning around the box makes it wobble.
        Item {
          anchors.centerIn: parent
          visible: view.vault.syncing
          width: spinMetrics.tightBoundingRect.width
          height: spinMetrics.tightBoundingRect.height

          TextMetrics {
            id: spinMetrics
            text: spinGlyph.text
            font: spinGlyph.font
          }

          Text {
            id: spinGlyph
            x: -spinMetrics.tightBoundingRect.x
            y: -(baselineOffset + spinMetrics.tightBoundingRect.y)
            text: String.fromCodePoint(0xF04E6)
            color: view.foreground
            font.family: view.fontFamily
            font.pixelSize: Style.font.icon
          }

          // Counter-clockwise, the way the glyph's arrows point.
          RotationAnimation on rotation {
            from: 0
            to: -360
            duration: 900
            loops: Animation.Infinite
            running: view.vault.syncing
          }
        }
      }
      PanelActionButton {
        iconText: String.fromCodePoint(0xF033E)
        tooltipText: "Lock now"
        foreground: view.foreground
        fontFamily: view.fontFamily
        visible: view.vault.unlocked && view.mode !== "settings"
        onClicked: view.vault.lock()
      }
      PanelActionButton {
        iconText: String.fromCodePoint(0xF0493)
        tooltipText: "Settings (Ctrl+,)"
        foreground: view.foreground
        fontFamily: view.fontFamily
        visible: view.mode !== "settings" && view.mode !== "loading"
        onClicked: view.openSettings()
      }
    }
  }

  // --- setup ------------------------------------------------------------------

  Column {
    width: parent.width
    spacing: Style.space(8)
    visible: view.mode === "setup"

    Text {
      width: parent.width
      wrapMode: Text.Wrap
      text: "Pick a passphrase. It protects the key that encrypts everything, and it can't be recovered, so keep it somewhere safe."
      color: Util.alpha(view.foreground, 0.72)
      font.family: view.fontFamily
      font.pixelSize: Style.font.caption
    }

    TextField {
      id: setupPass
      width: parent.width
      password: true
      placeholderText: "passphrase"
      foreground: view.foreground
      font.family: view.fontFamily
      onAccepted: setupConfirm.forceActiveFocus()
    }

    TextField {
      id: setupConfirm
      width: parent.width
      password: true
      placeholderText: "again"
      foreground: view.foreground
      font.family: view.fontFamily
      onAccepted: view.submitSetup()
    }

    Button {
      text: "Create"
      bordered: true
      foreground: view.foreground
      fontFamily: view.fontFamily
      enabled: !view.vault.busy
      onClicked: view.submitSetup()
    }
  }

  // --- locked -----------------------------------------------------------------

  TextField {
    id: unlockPass
    width: parent.width
    visible: view.mode === "locked"
    enabled: !view.vault.busy
    password: true
    placeholderText: view.vault.busy ? "unlocking…" : "passphrase"
    foreground: view.foreground
    font.family: view.fontFamily
    onAccepted: view.submitUnlock()
  }

  // --- list -------------------------------------------------------------------

  TextField {
    id: search
    width: parent.width
    visible: view.mode === "list"
    placeholderText: "search..."
    foreground: view.foreground
    font.family: view.fontFamily
    onTextChanged: view.selectedIndex = 0
    // Before the field's own handling, which takes Ctrl+E as end-of-line.
    // Enter copies the value, Shift+Enter the name, Ctrl+Enter KEY=value.
    Keys.onPressed: function(event) {
      var ctrl = (event.modifiers & Qt.ControlModifier) !== 0
      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
        var e = view.filtered[view.selectedIndex]
        if (e) view.copyEntry(e, ctrl ? "line" : ((event.modifiers & Qt.ShiftModifier) ? "name" : "value"))
        event.accepted = true
      }
      else if (event.key === Qt.Key_F2) {
        var current = view.filtered[view.selectedIndex]
        if (current) view.startRename(current.env)
        event.accepted = true
      }
      else if (ctrl && event.key === Qt.Key_N) { view.startAdd(); event.accepted = true }
      else if (ctrl && event.key === Qt.Key_Comma) { view.openSettings(); event.accepted = true }
      else if (ctrl && event.key === Qt.Key_E) { view.editSelected(); event.accepted = true }
      else if (event.key === Qt.Key_Insert) { view.editSelected(); event.accepted = true }
    }
  }

  Text {
    width: parent.width
    visible: view.mode === "list" && view.filtered.length === 0
    horizontalAlignment: Text.AlignHCenter
    topPadding: Style.space(6)
    bottomPadding: Style.space(6)
    text: view.vault.entries.length === 0 ? "Nothing here yet. Press + to add a secret." : "No matches"
    color: Util.alpha(view.foreground, 0.5)
    font.family: view.fontFamily
    font.pixelSize: Style.font.caption
  }

  ListView {
    id: list
    width: parent.width
    visible: view.mode === "list" && count > 0
    // Fills what the window leaves between the search field and the footer.
    height: Math.max(0, view.height - y - footer.height - view.spacing)
    spacing: Style.spacing.xxs
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    model: view.rows

    delegate: Item {
      id: row
      required property var modelData
      required property int index
      readonly property bool header: modelData.header === true
      readonly property string rowId: view.entryId(modelData)
      readonly property bool selected: !header && view.selectedIndex === modelData.entryIndex
      readonly property string copied: view.copiedId === rowId ? view.copiedWhat : ""

      width: ListView.view.width
      readonly property bool renaming: header && view.renamingEnv === modelData.env

      height: header
        ? (index === 0 ? Style.space(renaming ? 34 : 24) : Style.space(44))
        : Style.spacing.popupRowHeight + Style.spacing.rowPaddingX

      function select() { view.selectedIndex = row.modelData.entryIndex }

      // --- group header ---

      Item {
        anchors.fill: parent
        visible: row.header

        PanelSeparator {
          visible: row.index > 0
          anchors.top: parent.top
          anchors.topMargin: Style.spacing.lg
          foreground: view.foreground
        }

        // Clicking the name renames the group.
        PanelSectionHeader {
          id: sectionTitle
          visible: !row.renaming
          anchors.left: parent.left
          anchors.leftMargin: Style.spacing.xl
          anchors.right: sectionCount.left
          anchors.rightMargin: Style.spacing.lg
          anchors.bottom: parent.bottom
          anchors.bottomMargin: Style.spacing.sm
          elide: Text.ElideRight
          text: row.modelData.env
          foreground: view.foreground
          fontFamily: view.fontFamily
          color: titleMouse.containsMouse ? Color.accent : Qt.darker(view.foreground, 1.4)

          MouseArea {
            id: titleMouse
            width: Math.min(parent.width, parent.contentWidth)
            height: parent.height
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            enabled: !view.vault.busy
            onClicked: view.startRename(row.modelData.env)
          }
        }

        TextField {
          id: renameField
          visible: row.renaming
          anchors.left: parent.left
          anchors.right: sectionCount.left
          anchors.rightMargin: Style.spacing.lg
          anchors.bottom: parent.bottom
          verticalPadding: Style.spacing.xxs
          foreground: view.foreground
          font.family: view.fontFamily
          font.pixelSize: Style.font.caption
          onVisibleChanged: if (visible) {
            text = row.modelData.env
            selectAll()
            forceActiveFocus()
          }
          onAccepted: view.submitRename(row.modelData.env, text)
          Keys.onPressed: function(event) {
            if (event.key === Qt.Key_D && (event.modifiers & Qt.ControlModifier)) {
              view.deleteGroup(row.modelData.env)
              event.accepted = true
            }
          }
        }

        // Adds a key to the group; while renaming, deletes the group.
        PanelActionButton {
          id: groupAction
          anchors.right: parent.right
          anchors.rightMargin: Style.spacing.md
          anchors.verticalCenter: sectionCount.verticalCenter
          iconText: String.fromCodePoint(row.renaming ? 0xF01B4 : 0xF0415)
          tooltipText: (row.renaming ? "Delete " : "Add to ") + row.modelData.env
          foreground: row.renaming ? Color.urgent : Util.alpha(view.foreground, 0.4)
          hoverColor: row.renaming ? Color.urgent : view.foreground
          fontFamily: view.fontFamily
          enabled: !view.vault.busy
          visible: row.header
          onClicked: row.renaming ? view.deleteGroup(row.modelData.env) : view.startAdd(row.modelData.env)
        }

        Text {
          id: sectionCount
          anchors.right: groupAction.left
          anchors.rightMargin: Style.spacing.lg
          anchors.verticalCenter: row.renaming ? renameField.verticalCenter : sectionTitle.verticalCenter
          text: row.header ? row.modelData.count + (row.modelData.count === 1 ? " key" : " keys") : ""
          color: Qt.darker(view.foreground, 1.6)
          font.family: view.fontFamily
          font.pixelSize: Style.font.caption
        }
      }

      // --- entry ---

      CursorSurface {
        anchors.fill: parent
        visible: !row.header
        hasCursor: row.selected
        foreground: view.foreground

        // Anywhere on the row copies the value; the name and the dots are
        // the explicit targets.
        MouseArea {
          id: rowMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onContainsMouseChanged: if (containsMouse) row.select()
          onClicked: view.copyEntry(row.modelData, "value")
        }

        Text {
          id: keyText
          anchors.left: parent.left
          anchors.leftMargin: Style.spacing.xl
          anchors.right: valueText.left
          anchors.rightMargin: Style.spacing.xxl
          anchors.verticalCenter: parent.verticalCenter
          elide: Text.ElideRight
          text: row.modelData.key || ""
          color: row.copied === "name" || row.copied === "line" || keyMouse.containsMouse ? Color.accent : view.foreground
          font.family: view.fontFamily
          font.pixelSize: Style.font.body

          MouseArea {
            id: keyMouse
            width: Math.min(parent.width, parent.contentWidth)
            height: parent.height
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onContainsMouseChanged: if (containsMouse) row.select()
            onClicked: view.copyEntry(row.modelData, "name")
          }
        }

        Text {
          id: valueText
          anchors.right: divider.left
          anchors.rightMargin: Style.spacing.xxl
          anchors.verticalCenter: parent.verticalCenter
          text: row.modelData.codes ? row.modelData.codes.left + " of " + row.modelData.codes.total + " left" : "••••••••"
          color: valueMouse.containsMouse || row.copied === "value" || row.copied === "line" ? Color.accent
            : (row.selected ? view.foreground : Util.alpha(view.foreground, 0.5))
          font.family: view.fontFamily
          font.pixelSize: Style.font.caption

          MouseArea {
            id: valueMouse
            anchors.fill: parent
            anchors.margins: -Style.spacing.sm
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onContainsMouseChanged: if (containsMouse) row.select()
            onClicked: view.copyEntry(row.modelData, "value")
          }
        }

        Rectangle {
          id: divider
          anchors.right: actions.left
          anchors.rightMargin: Style.spacing.lg
          anchors.verticalCenter: parent.verticalCenter
          width: Style.spacing.hairline
          height: Style.font.body
          color: Util.alpha(view.foreground, 0.14)
        }

        Row {
          id: actions
          anchors.right: parent.right
          anchors.rightMargin: Style.spacing.md
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.xs

          PanelActionButton {
            iconText: String.fromCodePoint(0xF03EB)
            foreground: row.selected ? view.foreground : Util.alpha(view.foreground, 0.4)
            fontFamily: view.fontFamily
            enabled: !view.vault.busy
            onHovered: function(isHovered) { if (isHovered) row.select() }
            onClicked: view.startEdit(row.modelData)
          }
        }
      }
    }
  }

  // --- editor -----------------------------------------------------------------

  Column {
    width: parent.width
    spacing: Style.spacing.lg
    visible: view.mode === "edit"

    // Above the fields below it, so the group list can drop over them.
    Item {
      width: parent.width
      height: editEnv.height
      z: 1

      TextField {
        id: editEnv
        width: parent.width
        placeholderText: "project/env, e.g. acme-api/production"
        foreground: view.foreground
        font.family: view.fontFamily
        onTextChanged: {
          view.envIndex = -1
          view.envListClosed = false
          view.splitAssignment(editEnv)
        }
        onActiveFocusChanged: if (activeFocus) view.envListClosed = false
        Keys.onPressed: function(event) { view.editorKey(event) }
        // A highlighted group is picked; otherwise what's typed stays.
        onAccepted: {
          if (view.envListOpen && view.envIndex >= 0) view.pickEnv(view.envSuggestions[view.envIndex])
          else editKey.forceActiveFocus()
        }
      }

      BorderSurface {
        anchors.top: editEnv.bottom
        anchors.topMargin: Style.spacing.xs
        width: parent.width
        height: envList.height + 2 * Style.spacing.xs
        visible: view.envListOpen
        color: Color.popups.background
        borderSpec: Border.controlSpec("normal", view.foreground, Color.accent)
        radius: Style.cornerRadius

        ListView {
          id: envList
          x: Style.spacing.xs
          y: Style.spacing.xs
          width: parent.width - 2 * Style.spacing.xs
          height: Math.min(count, 6) * Style.spacing.popupRowHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          model: view.envSuggestions

          delegate: CursorSurface {
            id: envRow
            required property var modelData
            required property int index
            width: ListView.view.width
            height: Style.spacing.popupRowHeight
            hasCursor: view.envIndex === index
            foreground: view.foreground

            Text {
              anchors.left: parent.left
              anchors.leftMargin: Style.spacing.xl
              anchors.right: parent.right
              anchors.rightMargin: Style.spacing.xl
              anchors.verticalCenter: parent.verticalCenter
              elide: Text.ElideRight
              text: envRow.modelData
              color: view.foreground
              font.family: view.fontFamily
              font.pixelSize: Style.font.body
            }

            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onContainsMouseChanged: if (containsMouse) view.envIndex = envRow.index
              onClicked: view.pickEnv(envRow.modelData)
            }
          }
        }
      }
    }

    TextField {
      id: editKey
      width: parent.width
      placeholderText: "KEY_NAME, or paste KEY=value"
      foreground: view.foreground
      font.family: view.fontFamily
      onTextChanged: view.splitAssignment(editKey)
      onAccepted: (view.editCodes ? codesArea : editValue).forceActiveFocus()
      Keys.onPressed: function(event) { view.editorKey(event) }
    }

    // A plain row like the settings' toggle.
    Item {
      id: codesToggle
      width: parent.width
      height: Math.max(codesToggleText.height, codesSwitch.height)
      activeFocusOnTab: true
      Keys.onSpacePressed: view.setEditCodes(!view.editCodes)
      Keys.onReturnPressed: view.setEditCodes(!view.editCodes)

      FieldLabel {
        id: codesToggleText
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        text: "2FA backup codes"
      }

      ToggleSwitch {
        id: codesSwitch
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        checked: view.editCodes
        interactive: false
        hasCursor: codesToggle.activeFocus
        foreground: view.foreground
      }

      MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: view.setEditCodes(!view.editCodes)
      }
    }

    QQC.ScrollView {
      width: parent.width
      height: Style.space(180)
      visible: view.editCodes

      QQC.TextArea {
        id: codesArea
        placeholderText: "One code per line. Used ones start with ~"
        color: view.foreground
        placeholderTextColor: Qt.darker(view.foreground, 1.6)
        selectionColor: Style.selectionFillFor(view.foreground, Color.accent)
        selectedTextColor: view.foreground
        font.family: view.fontFamily
        font.pixelSize: Style.font.body
        leftPadding: Style.spacing.controlPaddingX
        rightPadding: Style.spacing.controlPaddingX
        topPadding: Style.spacing.inputPaddingY
        bottomPadding: Style.spacing.inputPaddingY
        background: BorderSurface {
          color: Style.controlFill(codesArea.activeFocus, codesArea.hovered, view.foreground, Color.accent)
          borderSpec: Border.controlSpec(codesArea.activeFocus ? "focus" : (codesArea.hovered ? "hover-cursor" : "normal"), view.foreground, Color.accent)
          radius: Style.cornerRadius
        }
        // Enter starts a new line, so Ctrl+Enter saves; Tab moves on
        // rather than typing a tab.
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            view.cycleFocus(event.key === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier) ? -1 : 1)
            event.accepted = true
          }
          else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && (event.modifiers & Qt.ControlModifier)) {
            view.save()
            event.accepted = true
          }
          else view.editorKey(event)
        }
      }
    }

    Item {
      width: parent.width
      height: editValue.height
      visible: !view.editCodes

      TextField {
        id: editValue
        anchors.left: parent.left
        anchors.right: eye.left
        anchors.rightMargin: Style.spacing.md
        password: !view.showValue
        placeholderText: "value"
        foreground: view.foreground
        font.family: view.fontFamily
        onAccepted: view.save()
        Keys.onPressed: function(event) { view.editorKey(event) }
      }

      PanelActionButton {
        id: eye
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        iconText: String.fromCodePoint(view.showValue ? 0xF0209 : 0xF0208)
        foreground: view.foreground
        fontFamily: view.fontFamily
        onClicked: view.showValue = !view.showValue
      }
    }

    Item {
      width: parent.width
      height: editButtons.height

      Row {
        id: editButtons
        spacing: Style.spacing.controlGap

        Button {
          text: view.editOldKey === "" ? "Add" : "Save"
          bordered: true
          foreground: view.foreground
          fontFamily: view.fontFamily
          enabled: !view.vault.busy
          onClicked: view.save()
        }
        Button {
          text: "Cancel"
          foreground: view.foreground
          fontFamily: view.fontFamily
          onClicked: view.cancelEdit()
        }
      }

      // Only for a key that exists; it deletes the saved key, whatever the
      // fields have been changed to.
      Button {
        anchors.right: parent.right
        visible: view.editOldKey !== ""
        text: "Delete"
        foreground: Color.urgent
        fontFamily: view.fontFamily
        enabled: !view.vault.busy
        onClicked: view.deleteEditing()
      }
    }

    // The text fields call this themselves, before they can take Ctrl+D
    // as delete-forward; other items let it bubble up to here.
    Keys.onPressed: function(event) { view.editorKey(event) }
  }

  // --- backup codes -------------------------------------------------------------

  Item {
    width: parent.width
    visible: view.mode === "codes"
    height: visible ? Math.max(0, view.height - y - footer.height - view.spacing) : 0

    Item {
      id: codesHead
      width: parent.width
      height: Math.max(codesTitle.height, codesEye.height)

      PanelSectionHeader {
        id: codesTitle
        anchors.left: parent.left
        anchors.leftMargin: Style.spacing.xl
        anchors.right: codesLeft.left
        anchors.rightMargin: Style.spacing.lg
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
        text: view.codesEntry ? view.codesEntry.env + " · " + view.codesEntry.key : ""
        foreground: view.foreground
        fontFamily: view.fontFamily
      }

      Text {
        id: codesLeft
        anchors.right: codesEye.left
        anchors.rightMargin: Style.spacing.lg
        anchors.verticalCenter: parent.verticalCenter
        readonly property int unused: view.codes.filter(function(c) { return !c.used }).length
        text: unused + " of " + view.codes.length + " left"
        color: unused === 0 ? Color.urgent : Qt.darker(view.foreground, 1.6)
        font.family: view.fontFamily
        font.pixelSize: Style.font.caption
      }

      PanelActionButton {
        id: codesEye
        anchors.right: parent.right
        anchors.rightMargin: Style.spacing.md
        anchors.verticalCenter: parent.verticalCenter
        iconText: String.fromCodePoint(view.showValue ? 0xF0209 : 0xF0208)
        tooltipText: view.showValue ? "Hide codes" : "Show codes"
        foreground: view.foreground
        fontFamily: view.fontFamily
        onClicked: view.showValue = !view.showValue
      }
    }

    Text {
      anchors.top: codesHead.bottom
      anchors.topMargin: Style.spacing.lg
      width: parent.width
      visible: view.codes.length === 0
      horizontalAlignment: Text.AlignHCenter
      text: "No codes yet. Edit the key to add some."
      color: Util.alpha(view.foreground, 0.5)
      font.family: view.fontFamily
      font.pixelSize: Style.font.caption
    }

    ListView {
      id: codesList
      anchors.top: codesHead.bottom
      anchors.topMargin: Style.spacing.lg
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      spacing: Style.spacing.xxs
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      // Up/Down go to the host, which moves view.codeIndex.
      keyNavigationEnabled: false
      model: view.codes

      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { view.copyCode(view.codeIndex); event.accepted = true }
        else if (event.key === Qt.Key_Space) { view.toggleCode(view.codeIndex); event.accepted = true }
      }

      delegate: CursorSurface {
        id: codeRow
        required property var modelData
        required property int index
        readonly property bool selected: view.codeIndex === index
        readonly property bool copied: view.copiedId === "code\n" + index

        width: ListView.view.width
        height: Style.spacing.popupRowHeight + Style.spacing.rowPaddingX
        hasCursor: selected
        foreground: view.foreground

        MouseArea {
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onContainsMouseChanged: if (containsMouse) view.codeIndex = codeRow.index
          onClicked: view.copyCode(codeRow.index)
        }

        Text {
          id: codeNumber
          anchors.left: parent.left
          anchors.leftMargin: Style.spacing.xl
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(28)
          text: (codeRow.index + 1) + "."
          color: Qt.darker(view.foreground, 1.6)
          font.family: view.fontFamily
          font.pixelSize: Style.font.caption
        }

        Text {
          anchors.left: codeNumber.right
          anchors.right: codeAction.left
          anchors.rightMargin: Style.spacing.xxl
          anchors.verticalCenter: parent.verticalCenter
          elide: Text.ElideRight
          text: view.showValue ? codeRow.modelData.code : "••••••••"
          font.strikeout: codeRow.modelData.used
          color: codeRow.copied ? Color.accent
            : (codeRow.modelData.used ? Util.alpha(view.foreground, 0.4) : view.foreground)
          font.family: view.fontFamily
          font.pixelSize: Style.font.body
        }

        PanelActionButton {
          id: codeAction
          anchors.right: parent.right
          anchors.rightMargin: Style.spacing.md
          anchors.verticalCenter: parent.verticalCenter
          iconText: String.fromCodePoint(codeRow.modelData.used ? 0xF054C : 0xF012C)
          tooltipText: codeRow.modelData.used ? "Mark unused" : "Mark used"
          foreground: codeRow.selected ? view.foreground : Util.alpha(view.foreground, 0.4)
          fontFamily: view.fontFamily
          enabled: !view.vault.busy
          onHovered: function(isHovered) { if (isHovered) view.codeIndex = codeRow.index }
          onClicked: view.toggleCode(codeRow.index)
        }
      }
    }
  }

  // --- settings -----------------------------------------------------------------

  component FieldLabel: Text {
    color: view.foreground
    font.family: view.fontFamily
    font.pixelSize: Style.font.bodySmall
    font.bold: true
  }

  component FieldHelp: Text {
    width: parent ? parent.width : implicitWidth
    wrapMode: Text.Wrap
    color: Qt.darker(view.foreground, 1.6)
    font.family: view.fontFamily
    font.pixelSize: Style.font.caption
  }

  // A settings switch with a label and help text, laid out like the lock
  // toggle below.
  component SettingToggle: Item {
    id: toggle
    property bool checked: false
    property string label: ""
    property string help: ""
    width: parent ? parent.width : implicitWidth
    height: Math.max(toggleText.height, toggleSwitch.height)
    activeFocusOnTab: true
    onActiveFocusChanged: if (activeFocus) view.revealSetting(toggle)
    Keys.onSpacePressed: toggle.checked = !toggle.checked
    Keys.onReturnPressed: toggle.checked = !toggle.checked

    Column {
      id: toggleText
      anchors.left: parent.left
      anchors.right: toggleSwitch.left
      anchors.rightMargin: Style.spacing.xxl
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.spacing.sm

      FieldLabel { text: toggle.label }
      FieldHelp { text: toggle.help; visible: toggle.help !== "" }
    }

    ToggleSwitch {
      id: toggleSwitch
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      checked: toggle.checked
      interactive: false
      hasCursor: toggle.activeFocus
      foreground: view.foreground
    }

    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      onClicked: toggle.checked = !toggle.checked
    }
  }

  // Scrolls the settings so a field reached with Tab isn't hidden. Qt moves
  // focus between fields itself, so each field calls this when it gets focus.
  function revealSetting(item) {
    if (!item || view.mode !== "settings") return
    // The whole field (label, control, help), not just the control.
    if (item.parent && item.parent !== settingsForm) item = item.parent
    var p = item.mapToItem(settingsForm, 0, 0)
    var top = p.y - Style.spacing.lg
    if (top < Style.space(48)) top = 0
    var bottom = p.y + item.height + Style.spacing.lg
    if (top < settingsScroll.contentY) settingsScroll.contentY = Math.max(0, top)
    else if (bottom > settingsScroll.contentY + settingsScroll.height)
      settingsScroll.contentY = Math.min(settingsScroll.contentHeight - settingsScroll.height, bottom - settingsScroll.height)
  }

  Item {
    id: settingsPane
    width: parent.width
    visible: view.mode === "settings"
    height: visible ? Math.max(0, view.height - y - footer.height - view.spacing) : 0

    Flickable {
      id: settingsScroll
      anchors.top: parent.top
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: settingsButtons.top
      anchors.bottomMargin: Style.spacing.xl
      contentHeight: settingsForm.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds

      Column {
        id: settingsForm
        width: settingsScroll.width
        spacing: Style.spacing.huge

        // --- storage ---

        Column {
          width: parent.width
          spacing: Style.spacing.xxl

          PanelSectionHeader {
            text: "Storage"
            foreground: view.foreground
            fontFamily: view.fontFamily
          }

          Column {
            width: parent.width
            spacing: Style.spacing.sm

            FieldLabel { text: "Repo folder" }
            TextField {
              id: settingsDir
              onActiveFocusChanged: if (activeFocus) view.revealSetting(settingsDir)
              width: parent.width
              placeholderText: "~/.local/share/secrets"
              foreground: view.foreground
              font.family: view.fontFamily
              onAccepted: view.saveSettings()
            }
            FieldHelp { text: "An existing secrets repo, or an empty folder to start a new one." }
          }
        }

        PanelSeparator { foreground: view.foreground }

        // --- sync ---

        // Every change is pushed to each target that's on.
        Column {
          width: parent.width
          spacing: Style.spacing.xxl

          PanelSectionHeader {
            text: "Sync"
            foreground: view.foreground
            fontFamily: view.fontFamily
          }

          Column {
            width: parent.width
            spacing: Style.spacing.lg

            SettingToggle {
              id: githubToggle
              label: "GitHub"
              help: view.vault.config.githubUser
                ? "Signed in with gh as " + view.vault.config.githubUser + "."
                : "Not signed in with gh (gh auth login), but any git URL you can push to works."
            }

            TextField {
              id: settingsRemote
              onActiveFocusChanged: if (activeFocus) view.revealSetting(settingsRemote)
              visible: githubToggle.checked
              width: parent.width
              placeholderText: "repo URL, e.g. git@github.com:" + (view.vault.config.githubUser || "you") + "/secrets.git"
              foreground: view.foreground
              font.family: view.fontFamily
              onAccepted: view.saveSettings()
            }

            Row {
              visible: githubToggle.checked
              width: parent.width
              spacing: Style.spacing.controlGap

              Button {
                visible: settingsRemote.text.trim() === "" && !!view.vault.config.githubUser
                text: "Create private repo"
                bordered: true
                foreground: view.foreground
                fontFamily: view.fontFamily
                enabled: !view.vault.busy
                onClicked: view.vault.createGithubRepo(function(url) { settingsRemote.text = url })
              }
              FieldHelp {
                anchors.verticalCenter: parent.verticalCenter
                width: undefined
                text: settingsRemote.text.trim() === "" && view.vault.config.githubUser
                  ? "named secrets, or paste a repo URL"
                  : "Use a private repo."
              }
            }
          }

          Column {
            width: parent.width
            spacing: Style.spacing.lg

            SettingToggle {
              id: driveToggle
              label: "Network drive"
              help: "A git repo in a folder, like a mounted share. If the drive isn't mounted, changes wait for the next sync."
            }

            TextField {
              id: settingsDrive
              onActiveFocusChanged: if (activeFocus) view.revealSetting(settingsDrive)
              visible: driveToggle.checked
              width: parent.width
              placeholderText: "folder, e.g. /mnt/barracuda/secrets"
              foreground: view.foreground
              font.family: view.fontFamily
              onAccepted: view.saveSettings()
            }

            SettingToggle {
              id: driveIdentityToggle
              visible: driveToggle.checked
              label: "Keep a copy of my identity there"
              help: "So a lost laptop doesn't lock you out. Your passphrase protects it, but anyone who can read the share could try to guess it."
            }
          }

          FieldHelp {
            visible: !githubToggle.checked && !driveToggle.checked
            text: "Changes are committed on this machine and never pushed."
          }
        }

        PanelSeparator { foreground: view.foreground }

        // --- locking ---

        Column {
          width: parent.width
          spacing: Style.spacing.xxl

          PanelSectionHeader {
            text: "Locking"
            foreground: view.foreground
            fontFamily: view.fontFamily
          }

          Column {
            width: parent.width
            spacing: Style.spacing.sm

            Item {
              width: parent.width
              height: lockTitle.height

              FieldLabel { id: lockTitle; text: "Auto-lock after" }
              Text {
                anchors.right: parent.right
                anchors.baseline: lockTitle.baseline
                text: view.lockStopIndex === -1 ? "Custom: " + view.lockLabel(view.settingsTtl) : view.lockLabel(view.settingsTtl)
                color: Color.accent
                font.family: view.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }
            }

            // Preset stops from 5 minutes up to never; ←/→ step through them.
            PanelSlider {
              id: lockSlider
              onActiveFocusChanged: if (activeFocus) view.revealSetting(lockSlider)
              // Inset so the knob's hover growth isn't clipped at either end.
              x: Style.spacing.sm
              width: parent.width - 2 * Style.spacing.sm
              minimum: 0
              maximum: view.lockStops.length - 1
              integer: true
              step: 1
              tickCount: view.lockStops.length
              value: view.lockStopIndex === -1 ? view.nearestLockStop(view.settingsTtl) : view.lockStopIndex
              trackColor: Style.selectedFillFor(view.foreground, Color.accent)
              fillColor: activeFocus ? Color.accent : view.foreground
              knobColor: activeFocus ? Color.accent : view.foreground
              tickColor: Color.popups.background
              activeFocusOnTab: true
              onMoved: function(v) { view.settingsTtl = view.lockStops[Math.round(v)] }
              Keys.onPressed: function(event) {
                var i = Math.round(lockSlider.value)
                if (event.key === Qt.Key_Left && i > 0) view.settingsTtl = view.lockStops[i - 1]
                else if (event.key === Qt.Key_Right && i < view.lockStops.length - 1) view.settingsTtl = view.lockStops[i + 1]
                else return
                event.accepted = true
              }
            }

            Row {
              spacing: Style.spacing.lg

              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: "Or exactly"
                color: Qt.darker(view.foreground, 1.6)
                font.family: view.fontFamily
                font.pixelSize: Style.font.caption
              }
              NumberField {
                id: ttlField
                anchors.verticalCenter: parent.verticalCenter
                fieldWidth: Style.space(110)
                from: 0
                to: 10080
                stepSize: 5
                value: view.settingsTtl
                foreground: view.foreground
                fontFamily: view.fontFamily
                onModified: function(v) { view.settingsTtl = v }

                Connections {
                  target: ttlField.field
                  function onActiveFocusChanged() { if (ttlField.field.activeFocus) view.revealSetting(ttlField) }
                }
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: "minutes (0 = never)"
                color: Qt.darker(view.foreground, 1.6)
                font.family: view.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }

          // A plain row like the other fields rather than the kit's carded Toggle.
          Item {
            id: lockToggle
            onActiveFocusChanged: if (activeFocus) view.revealSetting(lockToggle)
            property bool checked: true
            width: parent.width
            height: Math.max(lockToggleText.height, lockSwitch.height)
            activeFocusOnTab: true
            Keys.onSpacePressed: lockToggle.checked = !lockToggle.checked
            Keys.onReturnPressed: lockToggle.checked = !lockToggle.checked

            Column {
              id: lockToggleText
              anchors.left: parent.left
              anchors.right: lockSwitch.left
              anchors.rightMargin: Style.spacing.xxl
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.spacing.sm

              FieldLabel { text: "Lock when the screen locks" }
              FieldHelp { text: "Suspending locks the screen first, so this covers it too." }
            }

            ToggleSwitch {
              id: lockSwitch
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              checked: lockToggle.checked
              interactive: false
              hasCursor: lockToggle.activeFocus
              foreground: view.foreground
            }

            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: lockToggle.checked = !lockToggle.checked
            }
          }
        }
      }
    }

    Row {
      id: settingsButtons
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      spacing: Style.spacing.controlGap

      Button {
        text: "Cancel"
        foreground: view.foreground
        fontFamily: view.fontFamily
        onClicked: view.settingsOpen = false
      }
      Button {
        text: "Save"
        bordered: true
        foreground: view.foreground
        fontFamily: view.fontFamily
        enabled: !view.vault.busy
        onClicked: view.saveSettings()
      }
    }
  }

  // --- footer -----------------------------------------------------------------

  // Status line: errors, then notices, then hints.
  Column {
    id: footer
    width: parent.width
    spacing: Style.spacing.md

    readonly property string hint: {
      if (view.mode === "settings") return "↵ save   Tab move   Esc cancel"
      if (view.renamingEnv !== "") return "↵ rename   ⌃D delete group   Esc cancel"
      if (view.mode === "list") return "↵ value  ⇧↵ name  ⌃↵ line  ⌃N new  Ins edit"
      if (view.mode === "codes") return "↵ copy & mark used   Space mark used/unused   Esc back"
      if (view.envListOpen) return "↑↓ pick a group   ↵ choose   Esc close"
      if (view.mode === "edit")
        return (view.editCodes ? "⌃↵ save" : "↵ next / save") + "   Tab move" + (view.editOldKey !== "" ? "   ⌃D delete" : "") + "   Esc cancel"
      return ""
    }

    PanelSeparator {
      foreground: view.foreground
      visible: footerText.text !== ""
    }

    Text {
      id: footerText
      width: parent.width
      visible: text !== ""
      elide: Text.ElideRight
      text: view.vault.error
        || (view.vault.trusted ? "" : ".age-recipients changed upstream: review it, then run secrets trust")
        || view.vault.notice
        || footer.hint
      color: view.vault.error || !view.vault.trusted ? Color.urgent
        : (view.vault.notice ? Color.accent : Qt.darker(view.foreground, 1.6))
      font.family: view.fontFamily
      font.pixelSize: Style.font.caption
    }
  }
}
