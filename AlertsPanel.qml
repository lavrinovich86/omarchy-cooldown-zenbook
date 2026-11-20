import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Alerts.js" as Alerts

// Two alerts, each with a switch and a threshold. Values live in the host's
// prefs (alerts.heat.on / .temp / .minutes, alerts.drain.on / .watts / .minutes).
Column {
  id: panel
  required property var host
  width: parent ? parent.width : 300
  spacing: Style.space(5)

  readonly property var heat: Alerts.heatConfig(panel.host.getPref)
  readonly property var drain: Alerts.drainConfig(panel.host.getPref)

  function t(key) { return panel.host.i18n.t(key) }

  function options(list, key) {
    var out = []
    for (var i = 0; i < list.length; i++) out.push({ value: String(list[i]), label: panel.t(key).arg(list[i]) })
    return out
  }

  PanelSectionHeader { text: panel.t("alerts.title").toUpperCase() }

  SwitchRow {
    width: parent.width
    label: panel.t("alerts.heat.label")
    description: panel.t("alerts.heat.desc").arg(panel.heat.minutes)
    checked: panel.heat.on
    onClicked: panel.host.setPref("alerts.heat.on", !panel.heat.on)
  }
  ButtonGroup {
    focusable: false
    enabled: panel.heat.on
    opacity: panel.heat.on ? 1 : 0.5
    options: panel.options([80, 85, 90, 95], "alerts.heat.unit")
    value: String(panel.heat.temp)
    onChanged: function(v) { panel.host.setPref("alerts.heat.temp", parseInt(v, 10)) }
  }

  SwitchRow {
    width: parent.width
    label: panel.t("alerts.drain.label")
    description: panel.t("alerts.drain.desc").arg(panel.drain.minutes)
    checked: panel.drain.on
    onClicked: panel.host.setPref("alerts.drain.on", !panel.drain.on)
  }
  ButtonGroup {
    focusable: false
    enabled: panel.drain.on
    opacity: panel.drain.on ? 1 : 0.5
    options: panel.options([10, 15, 20, 25], "alerts.drain.unit")
    value: String(panel.drain.watts)
    onChanged: function(v) { panel.host.setPref("alerts.drain.watts", parseInt(v, 10)) }
  }
}
