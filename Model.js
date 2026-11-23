// Pure logic for Wattson: no QML, no clock reads (callers pass `now`
// in epoch seconds), so it runs unchanged in the shell and under node --test.

function parse(text) {
  try {
    var s = JSON.parse(String(text || ""))
    if (!s || typeof s !== "object" || !s.battery) return null
    if (!Array.isArray(s.advice)) s.advice = []
    return s
  } catch (e) {
    return null
  }
}

// Measurement length in seconds, snapped to what the root helper allows.
var DURATIONS = [10, 20, 30, 60]
function duration(value) {
  var v = parseInt(value, 10)
  if (!isFinite(v)) return 20
  var best = 20
  for (var i = 0; i < DURATIONS.length; i++) {
    var d = DURATIONS[i]
    if (Math.abs(d - v) < Math.abs(best - v) || (Math.abs(d - v) === Math.abs(best - v) && d < best)) best = d
  }
  return best
}

function hoursText(h) {
  if (typeof h !== "number" || !isFinite(h) || h <= 0) return ""
  var m = Math.round(h * 60)
  if (m < 60) return m + "m"
  var mm = m % 60
  return Math.floor(m / 60) + "h " + (mm < 10 ? "0" : "") + mm + "m"
}

function wattsText(w) {
  if (typeof w !== "number" || !isFinite(w)) return ""
  return w >= 10 ? Math.round(w) + "W" : (Math.round(w * 10) / 10) + "W"
}

// The single most important finding, used as the notification and tooltip.
function headline(status) {
  if (!status || !status.advice || status.advice.length === 0) return null
  var a = status.advice
  for (var i = 0; i < a.length; i++) if (a[i].level === "high" && !/^Draining fast/.test(a[i].title)) return a[i]
  return a[0]
}

// Decide whether a finished check deserves a notification. Remembers the
// last culprit so the same thing doesn't nag more than once per cooldown.
function notifyPlan(status, last, now, cooldownMinutes, thresholdWatts) {
  var none = { notify: false }
  if (!status || !status.battery || !status.battery.onBattery) return none
  if (status.helper !== "ok") return none
  var w = status.battery.watts
  if (w === null || w === undefined) w = status.report ? status.report.dischargeWatts : null
  var hasHigh = status.advice.some(function(a) { return a.level === "high" })
  if (!(typeof w === "number" && w >= thresholdWatts) && !hasHigh) return none

  var top = headline(status)
  if (!top) return none
  var key = top.title.replace(/\s*\(~[^)]*\)$/, "").replace(/[\d.]+\s*m?W/g, "")
  if (last && last.key === key && now - last.at < cooldownMinutes * 60) return none

  var lines = []
  if (typeof w === "number") {
    var left = hoursText(status.battery.hoursLeft)
    lines.push("Drawing " + wattsText(w) + (left ? ", about " + left + " left." : "."))
  }
  lines.push(top.title + ". " + top.detail)
  var others = status.advice.filter(function(a) { return a !== top && !/^Draining fast/.test(a.title) })
  if (others.length > 0) lines.push("+" + others.length + " more in the panel.")
  return { notify: true, key: key, title: "Battery draining", body: lines.join("\n") }
}

function tooltip(status, checking) {
  if (checking) return "Measuring with powertop…"
  if (!status) return "Wattson"
  var b = status.battery
  if (!b.present) return "No battery found"
  var parts = []
  if (!b.onBattery) parts.push("On AC power" + (typeof b.capacity === "number" ? " · " + b.capacity + "%" : ""))
  else {
    parts.push(wattsText(b.watts) + (typeof b.capacity === "number" ? " · " + b.capacity + "%" : "")
      + (b.hoursLeft ? " · " + hoursText(b.hoursLeft) + " left" : ""))
  }
  var top = headline(status)
  if (top && b.onBattery) parts.push(top.title)
  return parts.join("\n")
}

if (typeof module !== "undefined") {
  module.exports = { duration: duration, parse: parse, hoursText: hoursText, wattsText: wattsText, headline: headline, notifyPlan: notifyPlan, tooltip: tooltip }
}
