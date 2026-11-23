import { test } from "node:test"
import assert from "node:assert/strict"
import { createRequire } from "node:module"
const Model = createRequire(import.meta.url)("../Model.js")

const status = (over = {}) => ({
  helper: "ok",
  battery: { onBattery: true, watts: 15, capacity: 50, hoursLeft: 2 },
  advice: [
    { level: "high", title: "Draining fast: 15.0 W", detail: "x" },
    { level: "high", title: "chromium is busy (~3.1 W)", detail: "Close tabs." },
    { level: "medium", title: "2 power settings not tuned", detail: "y" },
  ],
  ...over,
})

test("notifies with the main culprit, not the generic headline", () => {
  const p = Model.notifyPlan(status(), null, 1000, 60, 12)
  assert.equal(p.notify, true)
  assert.match(p.body, /chromium is busy/)
  assert.match(p.body, /\+1 more/)
})

test("cooldown suppresses the same culprit even if its wattage changes", () => {
  const first = Model.notifyPlan(status(), null, 1000, 60, 12)
  const again = status()
  again.advice[1] = { level: "high", title: "chromium is busy (~4.0 W)", detail: "" }
  assert.equal(Model.notifyPlan(again, { key: first.key, at: 1000 }, 1000 + 1800, 60, 12).notify, false)
  assert.equal(Model.notifyPlan(again, { key: first.key, at: 1000 }, 1000 + 3700, 60, 12).notify, true)
})

test("quiet on AC, below threshold without high advice, or without powertop", () => {
  assert.equal(Model.notifyPlan(status({ battery: { onBattery: false, watts: 20 } }), null, 0, 60, 12).notify, false)
  assert.equal(Model.notifyPlan(status({ battery: { onBattery: true, watts: 5 }, advice: [{ level: "medium", title: "a", detail: "" }] }), null, 0, 60, 12).notify, false)
  assert.equal(Model.notifyPlan(status({ helper: "not-installed" }), null, 0, 60, 12).notify, false)
})

test("a busy app alone does not notify below the threshold", () => {
  const busy = status({ battery: { onBattery: true, watts: 8 } })
  assert.equal(Model.notifyPlan(busy, null, 0, 60, 12).notify, false)
})

test("formatting", () => {
  assert.equal(Model.hoursText(1.35), "1h 21m")
  assert.equal(Model.hoursText(0.5), "30m")
  assert.equal(Model.wattsText(20.51), "21W")
  assert.equal(Model.wattsText(7.26), "7.3W")
  assert.equal(Model.parse("not json"), null)
})

test("measurement length snaps to what the helper allows", () => {
  assert.equal(Model.duration("30"), 30)
  assert.equal(Model.duration(45), 30)
  assert.equal(Model.duration("abc"), 20)
  assert.equal(Model.duration(500), 60)
})
