import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Subscriptions: what your recurring payments cost and when each renews.
// The bar shows a card icon, and the name of the next subscription when it
// renews within three days. Click for the totals, the list sorted by the
// next charge, and a form to add one; each row has an × to delete it.
//
// Kept in $XDG_DATA_HOME/omarchy-subscriptions/subscriptions.json (by
// default ~/.local/share/...), shared by every bar on every monitor. It
// never goes online and never converts currencies: totals are per currency.
//
// Summon from a key: omarchy-shell io.github.taatzone.subscriptions toggle
BarWidget {
  id: root
  moduleName: "io.github.taatzone.subscriptions"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string icon: "\u{F0EE2}"
  readonly property int warnDays: 3
  readonly property var formatLocale: Qt.locale(Commons.I18n.formatLocale)

  readonly property string storePath: {
    var data = Quickshell.env("XDG_DATA_HOME") || ""
    if (data.charAt(0) !== "/") {
      var home = Quickshell.env("HOME") || ""
      if (home.charAt(0) !== "/") return ""
      data = home + "/.local/share"
    }
    return data + "/omarchy-subscriptions/subscriptions.json"
  }

  // Today's date, moved on at midnight so "in 2 days" stays true.
  property var today: Model.localDay(new Date())
  readonly property var scheduled: Model.schedule(store.items, today)
  readonly property var totals: Model.totals(store.items)
  readonly property var soon: scheduled.length > 0 && scheduled[0].days <= warnDays ? scheduled[0] : null

  Timer {
    id: midnight
    running: true
    onTriggered: root.newDay()
  }

  function newDay() {
    var now = new Date()
    var next = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, 0, 0, 5)
    root.today = Model.localDay(now)
    midnight.interval = Math.max(1000, next.getTime() - now.getTime())
    midnight.restart()
  }

  Component.onCompleted: newDay()

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Panel contract
  property bool panelOpen: false
  readonly property bool opened: panelOpen
  property bool popoutSwitchClosing: false
  function open() { panelOpen = true }
  function close() { panelOpen = false }
  function toggle() { panelOpen ? close() : open() }
  function closeForPopoutSwitch() {
    popoutSwitchClosing = true
    close()
    Qt.callLater(function() { root.popoutSwitchClosing = false })
  }

  Commons.ShellIpc {
    target: "io.github.taatzone.subscriptions"
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
  }

  // ---- Store
  Store {
    id: store
    path: root.storePath
    onChangeSettled: function(token, saved) {
      if (token !== root.pendingToken) return
      root.pendingToken = ""
      root.addSettled(saved)
    }
  }

  property string pendingToken: ""
  signal addSettled(bool saved)

  // Returns "saved", "refused" or "pending" (addSettled follows).
  function addSubscription(input) {
    var now = Date.now()
    var result = store.change(function(entries) { return Model.add(entries, input, now) })
    if (result === "saved" || result === "refused") return result
    root.pendingToken = result
    return "pending"
  }

  // ---- Text
  function money(amount, currency) {
    return strings.t("money").arg(Commons.I18n.formatNumber(amount, 2)).arg(currency)
  }

  function dateText(d) {
    return new Date(d.y, d.m - 1, d.d).toLocaleDateString(root.formatLocale, Locale.ShortFormat)
  }

  function dueText(days) {
    if (days <= 0) return strings.t("due.today")
    if (days === 1) return strings.t("due.tomorrow")
    return strings.tn("due.days", days).arg(Commons.I18n.formatNumber(days))
  }

  function errorText(error) {
    var file = root.storePath
    switch (error) {
    case "access": case "emptyFile": case "invalid": case "tooLarge": case "wouldBeTooLarge": case "write":
      return strings.t("error." + error).arg(file)
    case "busy":
      return strings.t("error.busy")
    case "name": case "amount": case "currency": case "start": case "period":
      return strings.t("error." + error)
    case "full":
      return strings.tn("error.full", Model.MAX_ITEMS).arg(Commons.I18n.formatNumber(Model.MAX_ITEMS))
    }
    return ""
  }

  // The currency a new subscription starts with: the one most used so far,
  // else the language's own, else USD.
  function defaultCurrency() {
    var counts = {}, best = "", bestCount = 0
    for (var i = 0; i < store.items.length; i++) {
      var c = store.items[i].currency
      counts[c] = (counts[c] || 0) + 1
      if (counts[c] > bestCount) { best = c; bestCount = counts[c] }
    }
    if (best !== "") return best
    var own = String(root.formatLocale.currencySymbol(Locale.CurrencyIsoCode) || "")
    return /^[A-Z]{3}$/.test(own) ? own : "USD"
  }

  // ---- Bar
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.soon ? root.icon + " " + (root.soon.name.length > 14 ? root.soon.name.slice(0, 13) + "…" : root.soon.name)
                    : root.icon
    tooltipText: root.soon
      ? strings.t("tooltip.soon").arg(root.soon.name).arg(root.dueText(root.soon.days).toLowerCase())
          .arg(root.money(root.soon.amount, root.soon.currency))
      : root.totals.length > 0
        ? strings.t("tooltip.total").arg(root.money(root.totals[0].monthly, root.totals[0].currency))
        : strings.t("title")
    onPressed: function(mouseButton) { root.toggle() }
  }

  // ---- Panel
  component Label: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
  }

  component Caption: Label {
    color: Commons.Color.muted
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.panelOpen
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: FocusScope {
      id: body
      anchors.fill: parent
      implicitHeight: column.implicitHeight

      property string period: "month"
      property var pendingInput: null

      function resetForm(all) {
        nameField.text = ""
        amountField.text = ""
        startField.text = Model.formatDate(root.today)
        if (all) {
          currencyField.text = root.defaultCurrency()
          body.period = "month"
        }
        nameField.forceActiveFocus()
      }

      function submit() {
        var input = { name: nameField.text, amount: amountField.text, currency: currencyField.text,
                      period: body.period, start: startField.text }
        var result = root.addSubscription(input)
        if (result === "saved") resetForm(false)
        else if (result === "pending") body.pendingInput = input
      }

      // The content loads on the first open, after panelOpen changed, so the
      // first open is handled here and later ones by the Connections below.
      function opening() {
        root.newDay()
        store.clearTransientError()
        store.refresh()
        body.resetForm(true)
      }
      Component.onCompleted: if (root.panelOpen) opening()

      Connections {
        target: root
        function onPanelOpenChanged() { if (root.panelOpen) body.opening() }
        function onAddSettled(saved) {
          var p = body.pendingInput
          body.pendingInput = null
          // Clear only if the user hasn't changed the form meanwhile.
          if (saved && p && nameField.text === p.name && amountField.text === p.amount) body.resetForm(false)
        }
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(10)

        Row {
          width: parent.width
          Label {
            width: parent.width - countLabel.width
            text: strings.t("title")
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }
          Label {
            id: countLabel
            anchors.verticalCenter: parent.verticalCenter
            text: strings.tn("count", store.items.length).arg(Commons.I18n.formatNumber(store.items.length))
            color: Commons.Color.muted
            font.pixelSize: Style.font.bodySmall
          }
        }

        // Totals, one line per currency.
        Repeater {
          model: root.totals
          delegate: Label {
            required property var modelData
            width: column.width
            wrapMode: Text.Wrap
            text: strings.t("total").arg(root.money(modelData.monthly, modelData.currency))
                                    .arg(root.money(modelData.yearly, modelData.currency))
            font.bold: true
          }
        }

        // ---- Add form
        Row {
          width: parent.width
          spacing: Style.space(6)
          TextField {
            id: nameField
            width: parent.width - amountField.width - currencyField.width - parent.spacing * 2
            focus: true
            maximumLength: Model.MAX_NAME
            placeholderText: strings.t("field.name")
            foreground: Commons.Color.popups.text
            KeyNavigation.tab: amountField
            Keys.onReturnPressed: body.submit()
            Keys.onEnterPressed: body.submit()
            Keys.onEscapePressed: root.close()
          }
          TextField {
            id: amountField
            width: Style.space(84)
            maximumLength: 13
            placeholderText: strings.t("field.amount")
            foreground: Commons.Color.popups.text
            inputMethodHints: Qt.ImhFormattedNumbersOnly
            KeyNavigation.tab: currencyField
            Keys.onReturnPressed: body.submit()
            Keys.onEnterPressed: body.submit()
            Keys.onEscapePressed: root.close()
          }
          TextField {
            id: currencyField
            width: Style.space(60)
            maximumLength: 3
            placeholderText: "USD"
            foreground: Commons.Color.popups.text
            inputMethodHints: Qt.ImhUppercaseOnly
            onTextEdited: if (text !== text.toUpperCase()) text = text.toUpperCase()
            KeyNavigation.tab: periodGroup
            Keys.onReturnPressed: body.submit()
            Keys.onEnterPressed: body.submit()
            Keys.onEscapePressed: root.close()
          }
        }

        Row {
          width: parent.width
          spacing: Style.space(6)
          ButtonGroup {
            id: periodGroup
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)
            value: body.period
            foreground: Commons.Color.popups.text
            background: Commons.Color.popups.background
            options: [
              { value: "month", label: strings.t("period.month") },
              { value: "year", label: strings.t("period.year") },
              { value: "week", label: strings.t("period.week") }
            ]
            onChanged: function(value) { body.period = value }
            KeyNavigation.tab: startField
          }
          TextField {
            id: startField
            width: parent.width - periodGroup.width - addButton.width - parent.spacing * 2
            maximumLength: 10
            placeholderText: "YYYY-MM-DD"
            foreground: Commons.Color.popups.text
            KeyNavigation.tab: nameField
            Keys.onReturnPressed: body.submit()
            Keys.onEnterPressed: body.submit()
            Keys.onEscapePressed: root.close()
          }
          Button {
            id: addButton
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("add")
            foreground: Commons.Color.popups.text
            bordered: true
            onClicked: body.submit()
          }
        }

        Caption {
          width: parent.width
          text: strings.t("field.hint")
        }

        Label {
          visible: text !== ""
          width: parent.width
          wrapMode: Text.Wrap
          text: root.errorText(store.error)
          color: Commons.Color.urgent
          font.pixelSize: Style.font.bodySmall
        }

        Label {
          visible: store.items.length === 0 && store.error === ""
          width: parent.width
          text: strings.t("empty")
          color: Commons.Color.muted
          horizontalAlignment: Text.AlignHCenter
          topPadding: Style.space(4)
          bottomPadding: Style.space(4)
        }

        // ---- List, soonest charge first
        ListView {
          id: list
          visible: root.scheduled.length > 0
          width: parent.width
          height: Math.min(contentHeight, Style.space(300))
          clip: true
          spacing: Style.space(6)
          boundsBehavior: Flickable.StopAtBounds
          model: root.scheduled

          delegate: Item {
            id: row
            required property var modelData
            width: list.width
            height: Math.max(info.implicitHeight, due.implicitHeight) + Style.space(12)
            readonly property bool isSoon: modelData.days <= root.warnDays

            Rectangle {
              anchors.fill: parent
              radius: Style.cornerRadius
              color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b,
                             rowMouse.containsMouse ? 0.10 : 0.05)
            }

            MouseArea {
              id: rowMouse
              anchors.fill: parent
              hoverEnabled: true
              acceptedButtons: Qt.NoButton
            }

            Column {
              id: info
              anchors {
                left: parent.left; right: due.left
                verticalCenter: parent.verticalCenter
                leftMargin: Style.space(10); rightMargin: Style.space(8)
              }
              spacing: Style.space(2)
              Label {
                width: parent.width
                elide: Text.ElideRight
                text: row.modelData.name
                font.bold: true
              }
              Caption {
                width: parent.width
                text: strings.t("amount." + row.modelData.period).arg(root.money(row.modelData.amount, row.modelData.currency))
              }
            }

            Column {
              id: due
              anchors {
                right: deleteButton.left; rightMargin: Style.space(8)
                verticalCenter: parent.verticalCenter
              }
              spacing: Style.space(2)
              Label {
                anchors.right: parent.right
                text: root.dueText(row.modelData.days)
                color: row.isSoon ? Commons.Color.warning : Commons.Color.popups.text
                font.pixelSize: Style.font.bodySmall
                font.bold: row.isSoon
              }
              Caption {
                anchors.right: parent.right
                wrapMode: Text.NoWrap
                text: root.dateText(row.modelData.next)
              }
            }

            Text {
              id: deleteButton
              anchors { right: parent.right; rightMargin: Style.space(8); verticalCenter: parent.verticalCenter }
              textFormat: Text.PlainText
              text: "\u{F0156}"
              color: deleteMouse.containsMouse ? Commons.Color.accent : Commons.Color.muted
              opacity: rowMouse.containsMouse || deleteMouse.containsMouse ? 1 : 0.5
              font.family: Style.font.family
              font.pixelSize: Style.font.subtitle

              Accessible.role: Accessible.Button
              Accessible.name: strings.t("delete").arg(row.modelData.name)

              MouseArea {
                id: deleteMouse
                anchors.fill: parent
                anchors.margins: -Style.space(4)
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: store.remove(row.modelData.id)
              }
            }
          }
        }
      }
    }
  }
}
