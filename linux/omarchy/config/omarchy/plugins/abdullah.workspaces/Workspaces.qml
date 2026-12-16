import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import qs.Commons
import qs.Ui

// Mac-style workspace strip: "<focused> | <other occupied workspaces>".
// Only workspaces that hold windows are listed; the focused one always leads.
// The focused number sits in a filled accent capsule; the rest are bare and
// dimmed, so the current workspace reads at a glance the way the Mac dock does.
BarWidget {
  id: root
  moduleName: "abdullah.workspaces"

  // Omarchy gives every monitor its own workspaces 1-10, which Hyprland numbers
  // in blocks of ten: 1-10, 11-20, and so on. Show the number inside the block,
  // the one Super + number uses. Same mapping as the stock omarchy.workspaces.
  readonly property int slots: 10

  readonly property var monitor: {
    var window = root.QsWindow.window
    var screen = window ? window.screen : null
    return screen ? Hyprland.monitorFor(screen) : Hyprland.focusedMonitor
  }
  readonly property string monitorName: root.monitor ? root.monitor.name : ""

  // Connector -> block, from the file Hyprland keeps them in.
  property var blocks: ({})

  function readBlocks(text) {
    var next = {}
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var fields = lines[i].split("\t")
      if (fields.length >= 3 && fields[1] !== "") next[fields[1]] = parseInt(fields[0], 10)
    }
    root.blocks = next
  }

  FileView {
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/monitors/workspaces"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.readBlocks(text())
    onLoadFailed: root.readBlocks("")
  }

  // Quickshell misses some switches between monitors and renumbered workspaces,
  // so ask Hyprland again, as the stock widget does.
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      var switched = name === "workspacev2" && root.monitor !== null && root.monitor.focused
      if (switched || name === "moveworkspacev2" || name === "changeworkspaceid") {
        Hyprland.refreshMonitors()
        Hyprland.refreshWorkspaces()
      }
    }
  }

  function blockOf(id) { return Math.floor((id - 1) / root.slots) }
  function slotOf(id) { return (id - 1) % root.slots + 1 }
  function activeId() {
    return root.monitor && root.monitor.activeWorkspace ? root.monitor.activeWorkspace.id : -1
  }

  readonly property int block: {
    var block = root.blocks[root.monitorName]
    if (block !== undefined) return block
    var active = root.activeId()
    return active > 0 ? root.blockOf(active) : 0
  }

  function label(id) {
    var slot = root.slotOf(id)
    return slot === root.slots ? "0" : String(slot)
  }

  function entries() {
    var focusedId = root.activeId()
    var others = []
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      var ws = values[i]
      if (ws.id <= 0 || ws.id === focusedId) continue
      // This monitor's own, plus any visiting from an unplugged one.
      var here = ws.monitor && ws.monitor.name === root.monitorName
      if (root.blockOf(ws.id) !== root.block && !here) continue
      var count = ws.toplevels ? ws.toplevels.values.length : 0
      if (count === 0 && ws.lastIpcObject) count = Number(ws.lastIpcObject.windows) || 0
      if (count > 0) others.push(ws.id)
    }
    others.sort(function(a, b) { return a - b })

    var out = []
    if (focusedId > 0) out.push({ kind: "ws", id: focusedId, focused: true })
    if (focusedId > 0 && others.length) out.push({ kind: "sep" })
    for (var j = 0; j < others.length; j++) out.push({ kind: "ws", id: others[j], focused: false })
    return out
  }

  function focusWorkspace(id) {
    if (root.blockOf(id) === root.block)
      Hyprland.dispatch("o.workspaces.focus(" + root.slotOf(id) + ", \"" + root.monitorName + "\")")
    else
      Hyprland.dispatch("hl.dsp.focus({ workspace = \"" + id + "\" })")
  }

  readonly property real trailingGap: root.vertical ? 0 : Style.spaceReal(1.5)
  // How far the box sits inside the bar island, so it never touches its edge.
  readonly property int boxInset: Math.max(2, Math.round(root.barSize * 0.16))
  // Every workspace gets the same square box. Only the fill tells them apart.
  readonly property int boxSize: Math.max(8, root.barSize - boxInset * 2)
  // Gap between neighbouring boxes, carried in the slot width.
  readonly property int boxGap: Style.space(5)
  readonly property int numberSlot: boxSize + boxGap
  // Square, to match the islands and Hyprland's decoration:rounding = 0.
  property int boxRadius: 0

  implicitWidth: grid.implicitWidth + trailingGap
  implicitHeight: grid.implicitHeight

  GridLayout {
    id: grid
    anchors.fill: parent
    anchors.rightMargin: root.trailingGap
    columns: root.vertical ? 1 : Math.max(1, root.entries().length)
    columnSpacing: 0
    rowSpacing: root.vertical ? Style.space(2) : 0

    Repeater {
      model: root.entries()

      WidgetButton {
        id: wsButton
        required property var modelData

        readonly property bool isSep: modelData.kind === "sep"
        readonly property bool isFocused: !isSep && modelData.focused

        bar: root.bar
        text: isSep ? "|" : root.label(modelData.id)
        fontSize: Style.font.title
        // Dark text on the accent fill; the theme foreground everywhere else.
        readonly property color themeFg: root.bar ? root.bar.barForeground : Color.foreground
        foreground: isFocused
          ? Color.background
          : Qt.rgba(themeFg.r, themeFg.g, themeFg.b, 0.62)
        // WidgetButton does not expose weight; bolden its internal label.
        Component.onCompleted: {
          for (var i = 0; i < children.length; i++)
            if (children[i].font !== undefined) children[i].font.bold = !isSep
        }
        // Full opacity throughout; the dimming lives in the colors below so
        // the box does not fade along with its label.
        opacity: isSep ? 0.8 : 1
        interactive: !isSep
        pressable: !isSep
        horizontalMargin: isSep ? 2 : 4
        verticalPadding: 6
        fixedWidth: root.vertical
          ? root.barSize
          : (isSep ? Style.space(12) : root.numberSlot)
        fixedHeight: root.barSize
        onPressed: function() { if (!isSep) root.focusWorkspace(modelData.id) }

        HoverHandler { id: wsHover }

        // Behind the label: every workspace carries the same square box.
        // Solid accent marks the focused one; the rest get a dim lifted fill
        // that brightens on hover.
        Rectangle {
          z: -1
          anchors.centerIn: parent
          width: root.boxSize
          height: root.boxSize
          radius: root.boxRadius
          visible: !wsButton.isSep
          color: wsButton.isFocused
            ? Color.accent
            : Qt.rgba(wsButton.themeFg.r, wsButton.themeFg.g, wsButton.themeFg.b,
                      wsHover.hovered ? 0.20 : 0.10)

          Behavior on color { ColorAnimation { duration: 140; easing.type: Easing.OutCubic } }
        }
      }
    }
  }
}
