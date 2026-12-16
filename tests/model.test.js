// Run with: node tests/model.test.js
const fs = require("fs")
const path = require("path")
const assert = require("assert")

const source = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8").replace(/^\.pragma library\s*/, "")
const M = new Function(source + "\nreturn { parseFile, serialise, parseDate, formatDate, nextCharge, view, schedule, totals, parseAmount, add, remove, idsOf, MAX_ITEMS }")()

let passed = 0
function test(name, fn) {
  try { fn(); passed++ } catch (e) { console.error("FAIL " + name + "\n  " + e.message); process.exitCode = 1 }
}

const D = s => M.parseDate(s)
const next = (start, period, today) => M.formatDate(M.nextCharge(D(start), period, D(today)))

test("dates are strict", () => {
  assert.deepStrictEqual(D("2026-12-16"), { y: 2026, m: 12, d: 16 })
  assert.deepStrictEqual(D("2028-02-29"), { y: 2028, m: 2, d: 29 })
  for (const bad of ["2026-02-29", "2026-13-01", "2026-00-10", "2026-1-5", "16/12/2026", "", null, "1969-12-31", " x"])
    assert.strictEqual(D(bad), null, String(bad))
})

test("monthly charges", () => {
  assert.strictEqual(next("2026-03-14", "month", "2026-12-16"), "2027-01-14")
  assert.strictEqual(next("2026-03-14", "month", "2026-12-14"), "2026-12-14")   // due today
  assert.strictEqual(next("2026-03-14", "month", "2026-12-13"), "2026-12-14")
  assert.strictEqual(next("2027-05-01", "month", "2026-12-16"), "2027-05-01")   // starts later
})

test("the 31st falls on the last day of short months, and comes back", () => {
  assert.strictEqual(next("2026-01-31", "month", "2026-02-01"), "2026-02-28")
  assert.strictEqual(next("2026-01-31", "month", "2026-03-01"), "2026-03-31")
  assert.strictEqual(next("2026-01-31", "month", "2026-04-01"), "2026-04-30")
  assert.strictEqual(next("2026-01-31", "month", "2028-02-01"), "2028-02-29")
})

test("yearly charges, including 29 February", () => {
  assert.strictEqual(next("2024-02-29", "year", "2026-01-01"), "2026-02-28")
  assert.strictEqual(next("2024-02-29", "year", "2027-03-01"), "2028-02-29")
  assert.strictEqual(next("2020-06-10", "year", "2026-06-10"), "2026-06-10")
  assert.strictEqual(next("2020-06-10", "year", "2026-06-11"), "2027-06-10")
})

test("weekly charges", () => {
  assert.strictEqual(next("2026-12-01", "week", "2026-12-16"), "2026-12-22")
  assert.strictEqual(next("2026-12-02", "week", "2026-12-16"), "2026-12-16")
  assert.strictEqual(next("2026-12-02", "week", "2027-01-01"), "2027-01-06")
})

test("every charge for years stays on the right day across DST and leap years", () => {
  // Brute force against a day-by-day walk.
  for (const start of ["2023-01-31", "2024-02-29", "2023-03-26", "2023-10-29", "2025-08-15"]) {
    for (const period of ["month", "year", "week"]) {
      const s = D(start)
      let day = new Date(Date.UTC(s.y, s.m - 1, s.d))
      for (let i = 0; i < 1200; i += 7) {
        const today = { y: day.getUTCFullYear(), m: day.getUTCMonth() + 1, d: day.getUTCDate() }
        const n = M.nextCharge(s, period, today)
        const nd = Date.UTC(n.y, n.m - 1, n.d), td = Date.UTC(today.y, today.m - 1, today.d)
        assert.ok(nd >= td, start + " " + period)
        const limit = period === "week" ? 7 : period === "month" ? 31 : 366
        assert.ok((nd - td) / 86400000 < limit, start + " " + period + " " + M.formatDate(today) + " -> " + M.formatDate(n))
        if (period !== "week") assert.ok(n.d === s.d || n.d >= 28, "day " + n.d)
        day = new Date(day.getTime() + 7 * 86400000)
      }
    }
  }
})

test("amounts", () => {
  assert.strictEqual(M.parseAmount("15.99"), 15.99)
  assert.strictEqual(M.parseAmount("15,99"), 15.99)
  assert.strictEqual(M.parseAmount(" 1200 "), 1200)
  assert.strictEqual(M.parseAmount("0"), 0)
  assert.strictEqual(M.parseAmount("9.5"), 9.5)
  for (const bad of ["", "-3", "1,200.50", "1.234", "abc", "1e5", "Infinity", "99999999999"])
    assert.strictEqual(M.parseAmount(bad), -1, bad)
})

const form = o => Object.assign({ name: "Netflix", amount: "15.99", currency: "usd", period: "month", start: "2026-03-14" }, o)

test("add validates every field and keeps the rest of the file", () => {
  const odd = { something: "kept as is" }
  const r = M.add([odd], form(), 1000, "fixed")
  assert.strictEqual(r.ok, true)
  assert.deepStrictEqual(r.entries[0], odd)
  assert.deepStrictEqual(r.entries[1], { id: "fixed", name: "Netflix", amount: 15.99, currency: "USD", period: "month", start: "2026-03-14" })
  assert.strictEqual(M.add([], form({ name: "   " }), 1).error, "name")
  assert.strictEqual(M.add([], form({ amount: "x" }), 1).error, "amount")
  assert.strictEqual(M.add([], form({ currency: "dollars" }), 1).error, "currency")
  assert.strictEqual(M.add([], form({ period: "day" }), 1).error, "period")
  assert.strictEqual(M.add([], form({ start: "2026-02-30" }), 1).error, "start")
  assert.strictEqual(M.add([], form({ name: "x".repeat(200) }), 1).entries[0].name.length, 60)
})

test("add never drops an entry to make room", () => {
  let entries = []
  for (let i = 0; i < M.MAX_ITEMS; i++) entries = M.add(entries, form({ name: "S" + i }), i).entries
  const r = M.add(entries, form(), 1)
  assert.strictEqual(r.ok, false)
  assert.strictEqual(r.error, "full")
})

test("view skips what can't be shown, ids are stable and unique", () => {
  const entries = [
    { name: "A", amount: 5, currency: "EUR", period: "month", start: "2026-01-01" },
    { name: "A", amount: 5, currency: "EUR", period: "month", start: "2026-01-01" },
    { name: "<b>Bad</b>", amount: "5", currency: "EUR", period: "month", start: "2026-01-01" },
    { name: "Neg", amount: -1, currency: "EUR", period: "month", start: "2026-01-01" },
    { name: "Cur", amount: 1, currency: "eur", period: "month", start: "2026-01-01" },
    null, 42, "x",
    { id: "keep-me", name: "B", amount: 1, currency: "USD", period: "week", start: "2026-12-01" }
  ]
  const v = M.view(entries)
  assert.deepStrictEqual(v.map(x => x.name), ["A", "A", "B"])
  assert.notStrictEqual(v[0].id, v[1].id)
  assert.deepStrictEqual(M.view(entries).map(x => x.id), v.map(x => x.id))
  assert.strictEqual(v[2].id, "keep-me")
})

test("remove by id, and a missing id changes nothing", () => {
  const entries = M.add(M.add([], form({ name: "A" }), 1, "a").entries, form({ name: "B" }), 2, "b").entries
  assert.deepStrictEqual(M.remove(entries, "a").map(e => e.name), ["B"])
  assert.strictEqual(M.remove(entries, "zzz"), entries)
})

test("schedule sorts by next charge", () => {
  const items = M.view([
    { id: "y", name: "Yearly", amount: 100, currency: "USD", period: "year", start: "2026-01-10" },
    { id: "m", name: "Monthly", amount: 10, currency: "USD", period: "month", start: "2026-01-20" },
    { id: "w", name: "Weekly", amount: 1, currency: "USD", period: "week", start: "2026-12-14" }
  ])
  const s = M.schedule(items, D("2026-12-16"))
  assert.deepStrictEqual(s.map(x => [x.id, x.days]), [["m", 4], ["w", 5], ["y", 25]])
})

test("totals per currency, never converted", () => {
  const t = M.totals([
    { amount: 15.99, currency: "USD", period: "month" },
    { amount: 120, currency: "USD", period: "year" },
    { amount: 2, currency: "EUR", period: "week" }
  ])
  assert.deepStrictEqual(t, [
    { currency: "EUR", monthly: 8.67, yearly: 104 },
    { currency: "USD", monthly: 25.99, yearly: 311.88 }
  ])
  assert.deepStrictEqual(M.totals([]), [])
})

test("parseFile is strict", () => {
  assert.deepStrictEqual(M.parseFile(""), { ok: true, entries: [] })
  assert.strictEqual(M.parseFile("{}").ok, false)
  assert.strictEqual(M.parseFile("[1,").ok, false)
  assert.strictEqual(M.parseFile("x".repeat(1000001)).error, "tooLarge")
})

console.log(passed + " tests passed")
