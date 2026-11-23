pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Wattson: while on battery, periodically runs powertop (through a
// root helper installed by ./setup), and tells you what is draining the
// battery and what to do about it.
//
// bin/wattson-status does the measuring, parsing and advice and prints
// one JSON document; this file schedules it, notifies, and draws the panel.
Panel {
  id: root
  moduleName: "dincercelik.wattson"
  ipcTarget: "dincercelik.wattson"
  manageIpc: false

  readonly property string pluginDir: decodeURIComponent(String(Qt.resolvedUrl(".")).replace(/^file:\/\//, ""))
  readonly property string statusScript: pluginDir + "bin/wattson-status"
  readonly property string setupCommand: "sudo " + (pluginDir + "setup").replace(Quickshell.env("HOME") + "/", "~/")

  readonly property int intervalMinutes: Math.max(5, setting("intervalMinutes", 15))
  readonly property int measureSeconds: Model.duration(setting("measureSeconds", "20"))
  readonly property real thresholdWatts: Math.max(1, setting("thresholdWatts", 12))
  readonly property int cooldownMinutes: Math.max(5, setting("cooldownMinutes", 60))
  readonly property bool notifyEnabled: setting("notify", true) !== false
  readonly property bool showWatts: setting("showWatts", true) !== false

  property var status: null
  property bool checking: false
  property var lastNotice: null
  property string copiedKey: ""
  property real now: Date.now() / 1000

  readonly property var battery: status ? status.battery : null
  readonly property bool unplugged: battery !== null && battery.onBattery === true
  readonly property real watts: battery && typeof battery.watts === "number" ? battery.watts : -1
  readonly property bool draining: unplugged && watts >= thresholdWatts
  readonly property var advice: status && status.advice ? status.advice : []
  readonly property var apps: status && status.report && status.report.apps ? status.report.apps : []
  // From the last measurement, or from a cheap `sudo -n -l` check at startup
  // so the setup notice shows before the first time you're on battery.
  property string helperState: ""
  readonly property bool needsSetup: helperState === "not-installed" || helperState === "denied"
  property real lastMeasuredAt: 0

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color muted: Qt.darker(foreground, 1.4)

  readonly property string glyphBolt: String.fromCodePoint(0xF140B)
  readonly property string glyphRefresh: String.fromCodePoint(0xF0450)
  readonly property string glyphCopy: String.fromCodePoint(0xF018F)
  readonly property string glyphCheck: String.fromCodePoint(0xF012C)

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function measure(force) {
    if (measureProc.running) return
    root.checking = true
    var cmd = [root.statusScript, "--threshold", String(root.thresholdWatts), "--duration", String(root.measureSeconds)]
    if (force) cmd.push("--force")
    measureProc.command = cmd
    measureProc.running = true
  }

  function applyMeasurement(text) {
    root.checking = false
    var next = Model.parse(text)
    if (!next) return
    root.status = next
    root.now = Date.now() / 1000
    if (next.helper === "ok") root.lastMeasuredAt = next.checkedAt
    if (next.helper && next.helper !== "skipped") root.helperState = next.helper
    maybeNotify()
  }

  function applyBattery(text) {
    var next = Model.parse(text)
    if (!next) return
    if (next.helper) root.helperState = next.helper
    var was = root.unplugged
    if (root.status) {
      const merged = Object.assign({}, root.status)
      merged.battery = next.battery
      root.status = merged
    } else {
      root.status = next
    }
    // Just unplugged: give the system a couple of minutes to settle first.
    if (!was && root.unplugged) settleTimer.restart()
    if (!root.unplugged) settleTimer.stop()
  }

  function maybeNotify() {
    if (!root.notifyEnabled) return
    var plan = Model.notifyPlan(root.status, root.lastNotice, Date.now() / 1000, root.cooldownMinutes, root.thresholdWatts)
    if (!plan.notify) return
    root.lastNotice = { key: plan.key, at: Date.now() / 1000 }
    Quickshell.execDetached([
      "omarchy-notification-send", "--app-name", "Wattson", "-g", String.fromCodePoint(0xF140B), "-u", "normal",
      plan.title, plan.body,
      "--exec", "omarchy-shell", "dincercelik.wattson", "open"
    ])
  }

  // Right-click on the bar icon: show or hide the watts label, saved to shell.json.
  function toggleWatts() {
    root.settings = Object.assign({}, root.settings, { showWatts: !root.showWatts })
    if (root.bar && root.bar.shell) root.bar.shell.updateEntryInline(root.moduleName, root.settings)
  }

  // The panel's "Check every" picker, saved to shell.json.
  function setInterval(minutes) {
    if (minutes === root.intervalMinutes) return
    root.settings = Object.assign({}, root.settings, { intervalMinutes: minutes })
    if (root.bar && root.bar.shell) root.bar.shell.updateEntryInline(root.moduleName, root.settings)
  }

  // The panel's "Measure for" picker, saved to shell.json.
  function setDuration(seconds) {
    var s = Model.duration(seconds)
    if (s === root.measureSeconds) return
    root.settings = Object.assign({}, root.settings, { measureSeconds: String(s) })
    if (root.bar && root.bar.shell) root.bar.shell.updateEntryInline(root.moduleName, root.settings)
  }

  function copy(key, text) {
    Quickshell.execDetached(["wl-copy", "--", text])
    root.copiedKey = key
    copiedTimer.restart()
  }

  function measuredText() {
    if (!root.lastMeasuredAt) return strings.t("measured.never")
    var mins = Math.floor((root.now - root.lastMeasuredAt) / 60)
    if (mins < 1) return strings.t("measured.justNow")
    return strings.tn("measured.minutes", mins).arg(Commons.I18n.formatNumber(mins))
  }

  function checkHelper() {
    if (batteryProc.running) return
    batteryProc.command = [root.statusScript, "--battery", "--helper"]
    batteryProc.running = true
  }

  onOpenedChanged: {
    if (!opened) return
    root.now = Date.now() / 1000
    if (root.helperState !== "ok") checkHelper()
  }

  IpcHandler {
    target: "dincercelik.wattson"
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function measure(): void { root.measure(true) }
    function toggleWatts(): void { root.toggleWatts() }
    function setInterval(minutes: int): void { root.setInterval(Math.max(5, Math.min(120, minutes))) }
    function setDuration(seconds: int): void { root.setDuration(seconds) }
  }

  Process {
    id: measureProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applyMeasurement(text) }
    onExited: function(exitCode) { if (exitCode !== 0) root.checking = false }
  }

  Process {
    id: batteryProc
    command: [root.statusScript, "--battery", "--helper"]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: root.applyBattery(text) }
  }

  // Cheap sysfs read: power draw for the bar label and plug/unplug detection.
  Timer {
    interval: 30000
    running: true
    repeat: true
    onTriggered: {
      if (batteryProc.running) return
      batteryProc.command = [root.statusScript, "--battery"]
      batteryProc.running = true
    }
  }

  Component.onCompleted: checkHelper()

  Timer { id: settleTimer; interval: 120000; onTriggered: root.measure(false) }

  // The full powertop measurement, only while on battery.
  Timer {
    interval: root.intervalMinutes * 60000
    running: root.unplugged
    repeat: true
    onTriggered: root.measure(false)
  }

  Timer { interval: 30000; running: root.opened; repeat: true; onTriggered: root.now = Date.now() / 1000 }
  Timer { id: copiedTimer; interval: 1500; onTriggered: root.copiedKey = "" }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  TextMetrics {
    id: labelMetrics
    font.family: button.fontFamily
    font.pixelSize: button.fontSize
    text: button.labelText
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.glyphBolt
    labelText: root.showWatts && root.unplugged && root.watts >= 0 && !vertical ? Model.wattsText(root.watts) : ""
    slotSize: Style.bar.iconSlot + (labelText !== "" ? labelMetrics.advanceWidth + Style.space(4) : 0)
    opacity: root.unplugged ? 1 : 0.55
    active: root.draining
    tooltipText: root.opened ? "" : Model.tooltip(root.status, root.checking)
    onPressed: function(b) {
      if (b === Qt.RightButton) root.toggleWatts()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onActivateRequested: root.measure(true)
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          // ---------- Hero ----------
          Item {
            width: parent.width
            implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight)

            Text {
              id: heroIcon
              textFormat: Text.PlainText
              text: root.glyphBolt
              color: root.draining ? root.urgent : root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
            }

            Column {
              id: heroLabels
              anchors.left: heroIcon.right
              anchors.leftMargin: Style.space(14)
              anchors.right: refreshButton.left
              anchors.rightMargin: Style.space(10)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)

              Text {
                textFormat: Text.PlainText
                text: strings.t("title")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.bold: true
                elide: Text.ElideRight
                width: parent.width
              }

              Text {
                textFormat: Text.PlainText
                text: (root.checking ? strings.t("status.measuring")
                  : !root.battery ? "…"
                  : !root.battery.present ? strings.t("status.noBattery")
                  : root.unplugged ? strings.t("status.onBattery") : strings.t("status.onAc")).toUpperCase()
                color: root.draining ? root.urgent : root.muted
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                font.letterSpacing: 1.2
                elide: Text.ElideRight
                width: parent.width
              }
            }

            PanelActionButton {
              id: refreshButton
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              iconText: root.glyphRefresh
              tooltipText: root.checking ? strings.t("measuring") : strings.t("measure.tooltip").arg(Commons.I18n.formatNumber(root.measureSeconds))
              foreground: root.foreground
              fontFamily: root.fontFamily
              enabled: !root.checking
              opacity: enabled ? 1 : 0.4
              onClicked: root.measure(true)
            }
          }

          // ---------- Numbers ----------
          Column {
            width: parent.width
            spacing: Style.spacing.labelGap

            InfoPair {
              visible: root.unplugged && root.watts >= 0
              label: strings.t("pair.power")
              value: Commons.I18n.formatNumber(root.watts, 1) + " W"
              valueColor: root.draining ? root.urgent : root.foreground
            }
            InfoPair {
              visible: root.battery !== null && typeof root.battery.capacity === "number"
              label: strings.t("pair.battery")
              value: root.battery && typeof root.battery.capacity === "number" ? root.battery.capacity + "%" : ""
            }
            InfoPair {
              visible: root.unplugged && !!root.battery.hoursLeft
              label: strings.t("pair.left")
              value: root.battery ? Model.hoursText(root.battery.hoursLeft) : ""
            }
            InfoPair { label: strings.t("pair.measured"); value: root.measuredText() }

            // Check every: 5 / 10 / 15 / 30 / 60 minutes
            Item {
              width: parent.width
              implicitHeight: intervalRow.implicitHeight

              Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: strings.t("pair.interval")
                color: root.foreground
                opacity: 0.6
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              Row {
                id: intervalRow
                anchors.right: parent.right
                spacing: Style.space(2)

                Repeater {
                  model: [5, 10, 15, 30, 60]

                  Button {
                    id: intervalChoice
                    required property int modelData
                    text: strings.t("interval.short").arg(Commons.I18n.formatNumber(intervalChoice.modelData))
                    tooltipText: strings.t("interval.tooltip")
                    fontSize: Style.font.caption
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    horizontalPadding: Style.space(6)
                    verticalPadding: Style.space(2)
                    selected: root.intervalMinutes === intervalChoice.modelData
                    onClicked: root.setInterval(intervalChoice.modelData)
                  }
                }
              }
            }

            // Measure for: 10 / 20 / 30 / 60 seconds
            Item {
              width: parent.width
              implicitHeight: durationRow.implicitHeight

              Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: strings.t("pair.duration")
                color: root.foreground
                opacity: 0.6
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              Row {
                id: durationRow
                anchors.right: parent.right
                spacing: Style.space(2)

                Repeater {
                  model: [10, 20, 30, 60]

                  Button {
                    id: durationChoice
                    required property int modelData
                    text: strings.t("duration.short").arg(Commons.I18n.formatNumber(durationChoice.modelData))
                    tooltipText: strings.t("duration.tooltip")
                    fontSize: Style.font.caption
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    horizontalPadding: Style.space(6)
                    verticalPadding: Style.space(2)
                    selected: root.measureSeconds === durationChoice.modelData
                    enabled: !root.checking
                    onClicked: root.setDuration(durationChoice.modelData)
                  }
                }
              }
            }
          }

          // ---------- Setup notice ----------
          Rectangle {
            visible: root.needsSetup
            width: parent.width
            implicitHeight: setupCol.implicitHeight + Style.space(16)
            radius: Style.space(6)
            color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.10)

            Column {
              id: setupCol
              anchors.fill: parent
              anchors.margins: Style.space(8)
              spacing: Style.space(6)

              Text {
                textFormat: Text.PlainText
                text: strings.t("setup.title")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }
              Text {
                width: parent.width
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                text: strings.t("setup.body")
                color: root.muted
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
              CommandRow { width: parent.width; key: "setup"; command: root.setupCommand }
            }
          }

          PanelSeparator { visible: adviceSection.visible; foreground: root.foreground }

          // ---------- Advice ----------
          Column {
            id: adviceSection
            visible: !(root.needsSetup && root.advice.length === 0)
            width: parent.width
            spacing: Style.space(8)

            PanelSectionHeader { text: strings.t("section.advice"); foreground: root.foreground; fontFamily: root.fontFamily }

            Text {
              visible: root.advice.length === 0 && !root.needsSetup
              width: parent.width
              textFormat: Text.PlainText
              wrapMode: Text.Wrap
              text: root.unplugged || !root.battery ? strings.t("advice.none") : strings.t("advice.ac")
              color: root.muted
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            Repeater {
              model: root.advice.slice(0, 6)

              Row {
                id: tip
                required property var modelData
                required property int index
                width: parent.width
                spacing: Style.space(8)

                Rectangle {
                  width: Style.space(6)
                  height: width
                  radius: width / 2
                  y: Style.space(6)
                  color: tip.modelData.level === "high" ? root.urgent : root.foreground
                  opacity: tip.modelData.level === "low" ? 0.35 : (tip.modelData.level === "medium" ? 0.7 : 1)
                }

                Column {
                  width: parent.width - Style.space(14)
                  spacing: Style.space(3)

                  Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    text: tip.modelData.title
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                  }
                  Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    text: tip.modelData.detail
                    color: root.muted
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                  CommandRow {
                    visible: !!tip.modelData.command
                    width: parent.width
                    key: "advice-" + tip.index
                    command: tip.modelData.command || ""
                  }
                }
              }
            }
          }

          // ---------- Top consumers ----------
          PanelSeparator { visible: root.apps.length > 0; foreground: root.foreground }

          Column {
            visible: root.apps.length > 0
            width: parent.width
            spacing: Style.space(4)

            PanelSectionHeader { text: strings.t("section.consumers"); foreground: root.foreground; fontFamily: root.fontFamily }

            Repeater {
              model: root.apps

              Row {
                id: consumer
                required property var modelData
                width: parent.width
                spacing: Style.space(8)

                Text {
                  id: consumerName
                  width: Math.min(implicitWidth, consumer.width * 0.5)
                  elide: Text.ElideRight
                  textFormat: Text.PlainText
                  text: consumer.modelData.name
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
                Text {
                  width: parent.width - consumerName.width - parent.spacing
                  horizontalAlignment: Text.AlignRight
                  elide: Text.ElideLeft
                  textFormat: Text.PlainText
                  text: typeof consumer.modelData.watts === "number"
                    ? Commons.I18n.formatNumber(consumer.modelData.watts, 2) + " W"
                    : strings.t("app.usage").arg(Commons.I18n.formatNumber(consumer.modelData.cpu, 1)).arg(Commons.I18n.formatNumber(consumer.modelData.events))
                  color: root.muted
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }
            }
          }

          PanelSeparator { foreground: root.foreground }

          // ---------- Footer ----------
          Item {
            width: parent.width
            implicitHeight: measureButton.implicitHeight

            Text {
              anchors.left: parent.left
              anchors.right: measureButton.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: root.status && root.status.helper === "failed" ? (root.status.error || "") : strings.t("footer").arg(Commons.I18n.formatNumber(root.measureSeconds))
              color: root.status && root.status.helper === "failed" ? root.urgent : root.muted
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }

            Button {
              id: measureButton
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              iconText: root.glyphRefresh
              iconSpinning: root.checking
              text: root.checking ? strings.t("measuring") : strings.t("measure")
              tooltipText: strings.t("measure.tooltip").arg(Commons.I18n.formatNumber(root.measureSeconds))
              fontSize: Style.font.bodySmall
              foreground: root.foreground
              fontFamily: root.fontFamily
              bordered: true
              enabled: !root.checking
              onClicked: root.measure(true)
            }
          }
        }
      }
    }
  }

  component InfoPair: Row {
    id: pair
    property string label: ""
    property string value: ""
    property color valueColor: root.foreground

    width: parent.width
    spacing: Style.space(8)

    Text {
      id: pairLabel
      textFormat: Text.PlainText
      text: pair.label
      color: root.foreground
      opacity: 0.6
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
    Text {
      width: pair.width - pairLabel.implicitWidth - pair.spacing
      horizontalAlignment: Text.AlignRight
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: pair.value
      color: pair.valueColor
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }

  // A command shown in monospace with a copy button. Never executed here.
  component CommandRow: Rectangle {
    id: commandRow
    property string key: ""
    property string command: ""

    implicitHeight: Math.max(cmdText.implicitHeight, copyButton.implicitHeight) + Style.space(6)
    radius: Style.space(4)
    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.06)

    Text {
      id: cmdText
      anchors.left: parent.left
      anchors.leftMargin: Style.space(6)
      anchors.right: copyButton.left
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      elide: Text.ElideRight
      text: commandRow.command
      color: root.foreground
      font.family: "monospace"
      font.pixelSize: Style.font.caption
    }

    PanelActionButton {
      id: copyButton
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      iconText: root.copiedKey === commandRow.key ? root.glyphCheck : root.glyphCopy
      tooltipText: root.copiedKey === commandRow.key ? strings.t("copied") : strings.t("copy")
      foreground: root.foreground
      fontFamily: root.fontFamily
      onClicked: root.copy(commandRow.key, commandRow.command)
    }
  }
}
