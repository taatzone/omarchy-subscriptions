.pragma library

// Subscriptions are stored as a JSON list:
//   [{ "id": "m4x1k2-7f3a9c", "name": "Netflix", "amount": 15.99,
//      "currency": "USD", "period": "month", "start": "2026-03-14" }, ...]
//
// `start` is the date of a charge, usually the first; every later charge
// falls one period after the one before. A charge on the 31st falls on the
// last day of shorter months, and one on 29 February on the 28th in other
// years; each charge is counted from `start`, so a short month never moves
// the charges after it.
//
// The file can be edited by hand, so it is read as Quick Notes reads its
// notes: anything that isn't a JSON list is an error and the file is left
// alone, and every entry a change doesn't touch (including ones that can't
// be shown) is written back exactly as it was. Totals are kept per currency:
// the plugin never converts money, and never goes online.

var MAX_ITEMS = 100
var MAX_NAME = 60
var MAX_AMOUNT = 1000000000
var MAX_FILE_CHARS = 1000000
var ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/
var PERIODS = ["month", "year", "week"]

function hash(s) {
  var h = 0x811c9dc5
  for (var i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i)
    h = Math.imul(h, 0x01000193) >>> 0
  }
  return h.toString(36)
}

function newId(now, random) {
  var r = Math.floor((random === undefined ? Math.random() : random) * 0x7fffffff)
  return Math.max(0, Math.floor(now)).toString(36) + "-" + r.toString(36)
}

function parseFile(raw) {
  var text = raw === undefined || raw === null ? "" : String(raw)
  if (text.length > MAX_FILE_CHARS) return { ok: false, error: "tooLarge" }
  if (text.trim() === "") return { ok: true, entries: [] }
  var data
  try { data = JSON.parse(text) } catch (e) { return { ok: false, error: "invalid" } }
  if (!Array.isArray(data)) return { ok: false, error: "invalid" }
  return { ok: true, entries: data }
}

function serialise(entries) {
  return JSON.stringify(entries, null, 2) + "\n"
}

// ---- Dates, as plain calendar days. A day number counts days since
// 1970-01-01 in the proleptic Gregorian calendar, so no time zone or
// daylight-saving change can move a charge to another day.

function daysInMonth(y, m) {   // m: 1-12
  return new Date(Date.UTC(y, m, 0)).getUTCDate()
}

function dayNumber(y, m, d) {
  return Math.round(Date.UTC(y, m - 1, d) / 86400000)
}

function fromDayNumber(n) {
  var t = new Date(n * 86400000)
  return { y: t.getUTCFullYear(), m: t.getUTCMonth() + 1, d: t.getUTCDate() }
}

// "YYYY-MM-DD" -> { y, m, d }, or null for anything that isn't a real date
// between the years 1970 and 9999.
function parseDate(s) {
  var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(typeof s === "string" ? s.trim() : "")
  if (!m) return null
  var y = Number(m[1]), mo = Number(m[2]), d = Number(m[3])
  if (y < 1970 || mo < 1 || mo > 12 || d < 1 || d > daysInMonth(y, mo)) return null
  return { y: y, m: mo, d: d }
}

function pad(n, width) {
  var s = String(n)
  while (s.length < width) s = "0" + s
  return s
}

function formatDate(date) {
  return pad(date.y, 4) + "-" + pad(date.m, 2) + "-" + pad(date.d, 2)
}

// A JS Date's local calendar day as { y, m, d }.
function localDay(jsDate) {
  return { y: jsDate.getFullYear(), m: jsDate.getMonth() + 1, d: jsDate.getDate() }
}

// The date `months` months after start, on start's day of the month or the
// month's last day if it is shorter.
function addMonths(start, months) {
  var index = start.m - 1 + months
  var y = start.y + Math.floor(index / 12)
  var m = ((index % 12) + 12) % 12 + 1
  return { y: y, m: m, d: Math.min(start.d, daysInMonth(y, m)) }
}

// The first charge on or after `today` (both { y, m, d }).
function nextCharge(start, period, today) {
  var s = dayNumber(start.y, start.m, start.d)
  var t = dayNumber(today.y, today.m, today.d)
  if (s >= t) return start
  if (period === "week") return fromDayNumber(s + Math.ceil((t - s) / 7) * 7)
  var step = period === "year" ? 12 : 1
  var months = (today.y - start.y) * 12 + (today.m - start.m)
  var k = Math.max(0, Math.floor(months / step) - 1)
  var date = addMonths(start, k * step)
  while (dayNumber(date.y, date.m, date.d) < t) date = addMonths(start, ++k * step)
  return date
}

// ---- Entries

function cleanName(value) {
  return String(value === undefined || value === null ? "" : value).replace(/\s+/g, " ").trim()
}

// The subscription an entry shows as, or null for one that can't be shown.
function itemOf(entry) {
  if (!entry || typeof entry !== "object") return null
  var name = typeof entry.name === "string" ? cleanName(entry.name).slice(0, MAX_NAME) : ""
  var amount = entry.amount
  var start = parseDate(entry.start)
  if (name === "" || typeof amount !== "number" || !isFinite(amount) || amount < 0 || amount > MAX_AMOUNT) return null
  if (typeof entry.currency !== "string" || !/^[A-Z]{3}$/.test(entry.currency)) return null
  if (PERIODS.indexOf(entry.period) < 0 || !start) return null
  return { name: name, amount: amount, currency: entry.currency, period: entry.period, start: start }
}

// Ids, as in Quick Notes: an entry's own id when it has a valid one, else
// one derived from its content, the same in every bar; repeats get a suffix.
function idsOf(entries) {
  var ids = []
  var seen = {}
  for (var i = 0; i < entries.length; i++) {
    var item = itemOf(entries[i])
    if (!item) { ids.push(null); continue }
    var raw = entries[i].id
    var id = typeof raw === "string" && ID_PATTERN.test(raw) ? raw
      : "h" + hash([item.name, item.amount, item.currency, item.period, formatDate(item.start)].join("\n"))
    var base = id
    for (var k = 2; Object.prototype.hasOwnProperty.call(seen, id); k++) id = base.slice(0, 60) + "-" + k
    seen[id] = true
    ids.push(id)
  }
  return ids
}

// The subscriptions to show: [{ id, name, amount, currency, period, start }]
// in file order, at most MAX_ITEMS. `schedule` adds the dates.
function view(entries) {
  var ids = idsOf(entries)
  var items = []
  for (var i = 0; i < entries.length && items.length < MAX_ITEMS; i++) {
    if (ids[i] === null) continue
    var item = itemOf(entries[i])
    item.id = ids[i]
    items.push(item)
  }
  return items
}

// The items with their next charge, soonest first:
// adds { next: { y, m, d }, days } (days from today to the charge).
function schedule(items, today) {
  var t = dayNumber(today.y, today.m, today.d)
  var out = []
  for (var i = 0; i < items.length; i++) {
    var it = items[i]
    var next = nextCharge(it.start, it.period, today)
    out.push({ id: it.id, name: it.name, amount: it.amount, currency: it.currency, period: it.period,
               start: it.start, next: next, days: dayNumber(next.y, next.m, next.d) - t })
  }
  out.sort(function(a, b) { return a.days - b.days || (a.name < b.name ? -1 : a.name > b.name ? 1 : 0) })
  return out
}

// What each currency costs: [{ currency, monthly, yearly }], by currency.
// A yearly charge counts as a twelfth a month; a weekly one as 52 a year.
function totals(items) {
  var by = {}
  var order = []
  for (var i = 0; i < items.length; i++) {
    var it = items[i]
    var yearly = it.period === "year" ? it.amount : it.period === "week" ? it.amount * 52 : it.amount * 12
    if (!(it.currency in by)) { by[it.currency] = 0; order.push(it.currency) }
    by[it.currency] += yearly
  }
  order.sort()
  var out = []
  for (var j = 0; j < order.length; j++) {
    var y = Math.round(by[order[j]] * 100) / 100
    out.push({ currency: order[j], monthly: Math.round(by[order[j]] / 12 * 100) / 100, yearly: y })
  }
  return out
}

// "15.99", "15,99", "1200" -> 15.99, or -1. Up to two decimals, no
// thousands separators (they read differently in every language).
function parseAmount(text) {
  var s = String(text === undefined || text === null ? "" : text).trim()
  var m = /^(\d{1,10})(?:[.,](\d{1,2}))?$/.exec(s)
  if (!m) return -1
  var value = Number(m[1] + "." + (m[2] || "0"))
  return value <= MAX_AMOUNT ? Math.round(value * 100) / 100 : -1
}

// Adds a subscription from the form's text. Returns { ok: true, entries } or
// { ok: false, error }: "name", "amount", "currency", "period", "start"
// (that field isn't valid) or "full" (MAX_ITEMS already kept; nothing is
// ever dropped to make room).
function add(entries, input, now, id) {
  var name = cleanName(input && input.name).slice(0, MAX_NAME)
  if (name === "") return { ok: false, error: "name" }
  var amount = parseAmount(input.amount)
  if (amount < 0) return { ok: false, error: "amount" }
  var currency = String(input.currency || "").trim().toUpperCase()
  if (!/^[A-Z]{3}$/.test(currency)) return { ok: false, error: "currency" }
  if (PERIODS.indexOf(input.period) < 0) return { ok: false, error: "period" }
  var start = parseDate(input.start)
  if (!start) return { ok: false, error: "start" }
  var count = 0
  var ids = idsOf(entries)
  var taken = {}
  for (var i = 0; i < ids.length; i++) if (ids[i] !== null) { count++; taken[ids[i]] = true }
  if (count >= MAX_ITEMS) return { ok: false, error: "full" }
  var fresh = id || newId(now)
  while (Object.prototype.hasOwnProperty.call(taken, fresh)) fresh = newId(now)
  var entry = { id: fresh, name: name, amount: amount, currency: currency, period: input.period, start: formatDate(start) }
  return { ok: true, entries: entries.concat([entry]) }
}

// Removes the subscription with this id; the same array if none has it.
function remove(entries, id) {
  var ids = idsOf(entries)
  for (var i = 0; i < ids.length; i++)
    if (ids[i] !== null && ids[i] === id) return entries.slice(0, i).concat(entries.slice(i + 1))
  return entries
}
