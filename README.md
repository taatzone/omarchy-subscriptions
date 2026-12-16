# Subscriptions

An Omarchy bar widget that keeps track of your recurring payments: what they cost a month and a year, and which one renews next.

![Subscriptions panel](preview.png)

- The bar shows a card icon. Three days before a charge, it shows that subscription's name too.
- Click it for the totals, every subscription sorted by its next charge ("Tomorrow", "In 11 days"), and a form to add one.
- Monthly, yearly and weekly payments. A charge on the 31st falls on the last day of shorter months, and one on 29 February on the 28th in other years.
- Totals are per currency. It never converts money and never goes online.

## Add a subscription

Type a name, an amount (`15.99` or `15,99`) and a three-letter currency code (`USD`, `EUR`, `AED`…), pick how often it's charged, and give the date of any charge, usually the first one. Press Enter or Add. Tab moves between fields; the × on a row deletes it.

## Install

```bash
omarchy plugin add https://github.com/taatzone/omarchy-subscriptions --enable
```

Bind a key to open it:

```
omarchy-shell io.github.taatzone.subscriptions toggle
```

## Where it's kept

`$XDG_DATA_HOME/omarchy-subscriptions/subscriptions.json` (by default `~/.local/share/omarchy-subscriptions/subscriptions.json`), a JSON list you can edit by hand:

```json
[
  { "id": "a1", "name": "Netflix", "amount": 15.99, "currency": "USD", "period": "month", "start": "2026-03-18" }
]
```

`period` is `month`, `year` or `week`; `start` is the date of a charge.

Every bar on every monitor reads and writes the same file, one change at a time, re-reading it before each change, so no bar overwrites another's. A file that isn't a valid list (a typo from a hand edit, say), is larger than 1 MB, or isn't a regular file is never replaced: the panel says what's wrong and changes are refused until it's fixed. It keeps up to 100 subscriptions and never deletes one to make room. The storage is the same as [Quick Notes](https://github.com/taatzone/omarchy-quicknotes).

Reading and writing happen in the background, never on the bar's own thread, through two short `sh` scripts limited to a few seconds by `timeout`, with the file's path passed as an argument. The reader reads only a regular file of at most 1 MB, checking the size before it reads anything, so a huge file, a pipe or a stuck network drive can't freeze the bar. The writer writes a new temporary file and renames it over the old one, under `flock`, and only if the file still holds exactly what was read: if another bar or a hand edit changed it meanwhile, the change is redone on the new contents. A missing file is created with `[]` by a temporary file hard-linked into place, which can never replace a file that appeared meanwhile.

## Tests

```bash
node tests/model.test.js
```

## Remove

```bash
omarchy plugin remove io.github.taatzone.subscriptions
```

Your list stays in `~/.local/share/omarchy-subscriptions/` until you delete that folder.

## License

MIT
