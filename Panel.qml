import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "igor.skycast"
  ipcTarget: "igor.skycast"
  manageIpc: false

  property var anchorItem: null
  property bool openedFromHotkey: false

  // The bar tracks the widget mounted in its slot — BarWidget.qml — not this
  // nested panel. Everything the bar identifies a panel by has to be that
  // widget: the popout coordinator (and with it the open-panel dot under the
  // pill) compares against `slot.activeItem`, and switchPanelFrom looks the
  // slot up the same way.
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  function resetScroll() {
    if (panel.loadedContent && panel.loadedContent.resetScroll) panel.loadedContent.resetScroll()
  }
  onOpenedChanged: if (opened) { Qt.callLater(resetScroll); scrollResetTimer.restart() }
  Timer { id: scrollResetTimer; interval: 250; onTriggered: root.resetScroll() }

  function open() {
    openedFromHotkey = false
    setCenterHoverRevealSuppressed(false)
    root.controller.show()
    locationFile.reload()
    root.refresh()
  }

  function openFromHotkey() {
    openedFromHotkey = true
    root.controller.show()
    locationFile.reload()
    root.refresh()
    // Set after showing, not before: showing hands the popout coordinator
    // over, which closes whichever panel was open, and that close clears the
    // shared flag. Deferring means the panel taking over always wins, while
    // a handoff to a panel that does not manage the flag still leaves it
    // cleared rather than stuck on.
    Qt.callLater(function() {
      if (root.opened) setCenterHoverRevealSuppressed(true)
    })
  }

  function close() {
    setCenterHoverRevealSuppressed(false)
    if (root.editingLocation) root.cancelEditingLocation()
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.openFromHotkey()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  function setCenterHoverRevealSuppressed(value) {
    if (root.bar && typeof root.bar.setCenterHoverRevealSuppressed === "function")
      root.bar.setCenterHoverRevealSuppressed(value)
    else if (root.bar && "centerHoverRevealSuppressed" in root.bar)
      root.bar.centerHoverRevealSuppressed = value
  }

  // Parsed wttr.in j1 response. Kept on failure so stale data stays visible.
  property var report: null
  property var dailyForecastReport: null

  // Configured location, read from the weather.json state file (owned by
  // omarchy-weather-location). The watch makes hand edits take effect live.
  property var configuredLocationState: ({ name: "", latitude: null, longitude: null })
  readonly property string configuredLocation: configuredLocationState.name

  // With nothing configured, where geo.omarchy.org places this network, in the
  // same shape. Kept when a later lookup fails.
  property var detectedLocationState: ({ name: "", latitude: null, longitude: null })
  property bool detectingLocation: false
  readonly property bool autoLocation: Model.isAutoLocation(configuredLocationState)
  onAutoLocationChanged: if (autoLocation) detectLocation()

  // The query is the wttr.in path segment (coordinates when known, else the
  // encoded name); empty means wttr.in's own IP auto-detect, used only when
  // geo.omarchy.org could not answer.
  readonly property var locationState: Model.effectiveLocation(configuredLocationState, detectedLocationState)
  readonly property string locationQuery: Model.wttrLocationQuery(locationState.name, locationState.latitude, locationState.longitude)

  // Keep the previous report visible while the new location loads. The
  // editor remains open with a spinner, so stale data is never presented
  // under the newly configured location label.
  onLocationQueryChanged: {
    if (savingLocation) savingLocationQueryStarted = true
    forecastRetries = 0
    dailyForecastRetries = 0
    forecastProc.running = false
    dailyForecastProc.running = false
    Qt.callLater(refresh)
  }

  property FileView locationFile: FileView {
    path: Quickshell.env("HOME") + "/.local/state/omarchy/settings/weather.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.configuredLocationState = Model.parseLocationFile(text())
    onLoadFailed: root.configuredLocationState = Model.parseLocationFile("")
  }

  // The first read can race shell startup (observed sporadically), leaving a
  // stored location unhonored until the next file write. One delayed reload
  // self-corrects; if the first read was fine it's a no-op, since identical
  // state doesn't change locationQuery and so triggers no refetch.
  Timer {
    interval: 1500
    running: true
    onTriggered: locationFile.reload()
  }

  property int forecastRetries: 0
  property int dailyForecastRetries: 0

  // Click-to-edit state for the location label.
  property bool editingLocation: false
  property bool savingLocation: false
  property bool savingLocationQueryStarted: false
  property var locationSuggestions: []
  property int suggestionIndex: 0
  property string geocodePendingQuery: ""
  property string geocodeActiveQuery: ""

  // Shared hero/bar icon state, updated with each successful weather response.
  property string label: ""

  // wttr's current conditions when available; open-meteo's (bundled with the
  // much faster daily forecast fetch) fill the hero while wttr is in flight.
  readonly property bool hasConfiguredCoordinates: !isNaN(parseFloat(String(configuredLocationState.latitude))) && !isNaN(parseFloat(String(configuredLocationState.longitude)))
  readonly property bool hasCoordinates: !isNaN(parseFloat(String(locationState.latitude))) && !isNaN(parseFloat(String(locationState.longitude)))
  readonly property var openMeteoCurrent: Model.openMeteoCurrentCondition(dailyForecastReport)
  readonly property var current: (hasCoordinates && openMeteoCurrent) ? openMeteoCurrent : ((report && report.current_condition && report.current_condition[0]) ? report.current_condition[0] : openMeteoCurrent)
  readonly property var areaInfo: report && report.nearest_area && report.nearest_area[0] ? report.nearest_area[0] : null
  readonly property var forecastDays: buildForecastDays()
  readonly property string reportCountry: areaInfo && areaInfo.country && areaInfo.country[0] ? areaInfo.country[0].value : ""

  // Set by the °F/°C switch so the panel flips at once, before the saved setting comes back.
  property string unitOverride: ""
  readonly property bool useImperial: Model.shouldUseImperial(unitOverride || setting("unit", "metric"), Qt.locale().name, reportCountry)
  function setUnit(unit) {
    unitOverride = unit
    if (root.bar) root.bar.run("omarchy bar set igor.skycast unit " + (unit === "imperial" ? "imperial" : "metric"))
  }

  // Auto-refresh interval in minutes; clamped to a sane minimum.
  readonly property int refreshMinutes: Math.max(1, parseInt(setting("refreshMinutes", 15), 10) || 15)

  readonly property string reportLocation:  configuredLocation || (autoLocation ? detectedLocationState.name : "") || (areaInfo && areaInfo.areaName && areaInfo.areaName[0] ? areaInfo.areaName[0].value : "")
  readonly property string reportTempNum:   current ? displayNumber(useImperial ? current.temp_F : current.temp_C) : ""
  readonly property string tempUnit:        "°" + (useImperial ? "F" : "C")
  readonly property string reportFeels:     current ? formatTemp(useImperial ? current.FeelsLikeF : current.FeelsLikeC) : ""
  readonly property string reportWind:      current ? (useImperial ? (displayNumber(current.windspeedMiles) + " mph") : (displayNumber(current.windspeedKmph) + " km/h")) : ""
  readonly property string reportHumidity:  current ? (displayNumber(current.humidity) + "%") : ""

  // The report's numbers arrive as strings ("13"), and blank when missing.
  function displayNumber(value) {
    if (value === undefined || value === null || value === "") return ""
    return Commons.I18n.formatNumber(value)
  }

  // ---- Extended details (iPhone-style panel).
  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }
  function tr(text) { return strings.t(text, text) }

  property var airQuality: null
  readonly property var hourly: Model.hourlyItems(dailyForecastReport)
  readonly property var daily: Model.dailyItems(dailyForecastReport)
  readonly property var today: daily.length > 0 ? daily[0] : null
  readonly property var tomorrow: daily.length > 1 ? daily[1] : null
  readonly property real rangeMin: {
    var m = 999
    for (var i = 0; i < daily.length; ++i) m = Math.min(m, daily[i].minC)
    if (current && current.tempValueC !== undefined && current.tempValueC !== null) m = Math.min(m, current.tempValueC)
    return m === 999 ? 0 : m
  }
  readonly property real rangeMax: {
    var m = -999
    for (var i = 0; i < daily.length; ++i) m = Math.max(m, daily[i].maxC)
    if (current && current.tempValueC !== undefined && current.tempValueC !== null) m = Math.max(m, current.tempValueC)
    return m === -999 ? 1 : m
  }
  readonly property string conditionLabel: current ? tr(Model.conditionText(current.openMeteoWeatherCode)) : ""
  readonly property var tiles: buildTiles()
  readonly property var squares: buildSquares()

  readonly property color fg: root.bar ? root.bar.foreground : "#ffffff"
  readonly property string ff: root.bar ? root.bar.fontFamily : Style.fontFamily
  readonly property color dim: Qt.darker(fg, 1.5)
  readonly property color cardColor: Qt.rgba(fg.r, fg.g, fg.b, 0.06)
  readonly property real heroWidth: Style.space(320)
  // Sunrise/sunset moments (ms since epoch) for the hourly timeline.
  readonly property var sunEvents: {
    var list = []
    for (var i = 0; i < daily.length; i++) {
      var d = daily[i]
      if (d.sunrise) list.push({ t: new Date(d.sunrise).getTime(), rise: true, label: hhmm(d.sunrise) })
      if (d.sunset) list.push({ t: new Date(d.sunset).getTime(), rise: false, label: hhmm(d.sunset) })
    }
    list.sort(function(a, b) { return a.t - b.t })
    return list
  }
  // Night at a moment: after a sunset, or before the first sunrise we know of.
  function isNightAt(t) {
    var last = null
    for (var i = 0; i < sunEvents.length; i++) {
      if (sunEvents[i].t <= t) last = sunEvents[i]
      else if (last === null) return sunEvents[i].rise
    }
    return last ? !last.rise : false
  }
  readonly property var statTiles: tiles.filter(function(t) { return t.showMeter !== true })
  readonly property var aqiTile: {
    for (var i = 0; i < tiles.length; i++) if (tiles[i].showMeter === true) return tiles[i]
    return null
  }
  readonly property real aqiValue: airQuality ? (useImperial ? airQuality.us : airQuality.eu) : NaN
  readonly property real mapLat: hasCoordinates ? parseFloat(String(locationState.latitude)) : (areaInfo ? parseFloat(String(areaInfo.latitude || "")) : NaN)
  readonly property real mapLon: hasCoordinates ? parseFloat(String(locationState.longitude)) : (areaInfo ? parseFloat(String(areaInfo.longitude || "")) : NaN)
  readonly property color rainColor: "#6cb8ff"

  function glyph(cp) { return String.fromCodePoint(cp) }

  function tc(c) {
    if (c === null || c === undefined) return ""
    return Commons.I18n.formatNumber(Math.round(useImperial ? c * 9 / 5 + 32 : c)) + "°"
  }
  function speed(kmh) {
    if (kmh === null || kmh === undefined) return ""
    return useImperial ? Commons.I18n.formatNumber(Math.round(kmh * 0.621371)) + " mph"
                       : Commons.I18n.formatNumber(Math.round(kmh)) + " km/h"
  }
  function precip(mm) {
    if (mm === null || mm === undefined) return ""
    return useImperial ? Commons.I18n.formatNumber(mm / 25.4, 2) + " in"
                       : Commons.I18n.formatNumber(mm, mm < 10 && mm > 0 ? 1 : 0) + " mm"
  }
  function distance(m) {
    if (m === null || m === undefined) return ""
    var v = useImperial ? m / 1609.34 : m / 1000
    return Commons.I18n.formatNumber(v, v < 10 ? 1 : 0) + (useImperial ? " mi" : " km")
  }
  function pressure(hpa) {
    if (hpa === null || hpa === undefined) return ""
    return useImperial ? Commons.I18n.formatNumber(hpa * 0.02953, 2) + " inHg"
                       : Commons.I18n.formatNumber(Math.round(hpa)) + " hPa"
  }
  function hhmm(iso) { return iso ? iso.slice(11, 16) : "" }
  function nowIso() {
    return (current && current.time) ? current.time : Qt.formatDateTime(new Date(), "yyyy-MM-ddTHH:mm")
  }
  function shortDay(date, index) {
    if (index === 0) return tr("Today")
    var d = new Date(date + "T12:00:00")
    return Qt.locale(Commons.I18n.formatLocale).dayName(d.getDay(), Locale.ShortFormat)
  }
  function iconColor(code, isDay) {
    var c = parseInt(String(code), 10)
    var night = Number(isDay) === 0
    if (c <= 2) return night ? fg : "#f7c948"
    if (c >= 95) return "#f7c948"
    if ((c >= 51 && c <= 67) || (c >= 80 && c <= 82)) return rainColor
    return fg
  }

  // The four big squares beside the current temperature.
  function buildSquares() {
    var c = current
    if (!c || c.tempValueC === undefined) return []
    var list = []
    var aqiStops = ["#3bb54a", "#f7d038", "#f78c38", "#e5484d", "#9b5de5"]

    if (airQuality) {
      var us = useImperial
      var v = us ? airQuality.us : airQuality.eu
      if (v !== null && v !== undefined)
        list.push({ icon: glyph(0xF032A), title: tr("AIR QUALITY"),
          big: Commons.I18n.formatNumber(Math.round(v)), word: tr(Model.aqiLabel(v, us)),
          meter: Math.min(1, v / (us ? 300 : 100)), stops: aqiStops,
          sub: us ? tr("US AQI") : tr("European AQI") })
    }

    if (c.windKmh !== null) {
      var windSub = []
      if (c.gustKmh !== null) windSub.push(tr("Gusts %1").arg(speed(c.gustKmh)))
      if (c.windDir !== null) windSub.push(tr("from %1").arg(Model.cardinal(c.windDir)))
      list.push({ icon: glyph(0xF059D), title: tr("WIND"),
        big: Commons.I18n.formatNumber(Math.round(useImperial ? c.windKmh * 0.621371 : c.windKmh)),
        word: useImperial ? "mph" : "km/h",
        arrow: c.windDir !== null ? c.windDir : -1,
        meter: Math.min(1, c.windKmh / 60), stops: ["#6cb8ff", "#3bb54a", "#f7d038", "#e5484d"],
        sub: windSub.join(" · ") })
    }

    if (today && today.precipMm !== null) {
      var pSub
      if (tomorrow && tomorrow.precipMm !== null && tomorrow.precipMm > 0)
        pSub = tr("%1 tomorrow").arg(precip(tomorrow.precipMm))
          + (tomorrow.pop !== null ? " (" + Commons.I18n.formatNumber(Math.round(tomorrow.pop)) + "%)" : "")
      else
        pSub = tr("None expected tomorrow")
      var mm = today.precipMm
      list.push({ icon: glyph(0xF0597), title: tr("PRECIPITATION"),
        big: useImperial ? Commons.I18n.formatNumber(mm / 25.4, 2) : Commons.I18n.formatNumber(mm, mm < 10 && mm > 0 ? 1 : 0),
        word: (useImperial ? "in" : "mm") + " " + tr("today"),
        meter: today.pop !== null ? Math.min(1, today.pop / 100) : undefined,
        stops: ["#2a3a55", "#6cb8ff"],
        sub: pSub })
    }

    if (c.humidityValue !== null) {
      list.push({ icon: glyph(0xF058E), title: tr("HUMIDITY"),
        big: Commons.I18n.formatNumber(Math.round(c.humidityValue)), word: "%",
        meter: Math.min(1, c.humidityValue / 100), stops: ["#f7d038", "#3bb54a", "#6cb8ff"],
        sub: c.dewPointC !== null ? tr("Dew point %1").arg(tc(c.dewPointC)) : "" })
    }
    return list
  }

  function buildTiles() {
    var c = current
    if (!c || c.tempValueC === undefined) return []
    var list = []
    var now = nowIso()

    if (airQuality) {
      var us = useImperial
      var v = us ? airQuality.us : airQuality.eu
      if (v !== null && v !== undefined) {
        list.push({ showMeter: true, icon: glyph(0xF032A), title: tr("AIR QUALITY"),
          value: Commons.I18n.formatNumber(Math.round(v)) + " – " + tr(Model.aqiLabel(v, us)),
          sub: us ? tr("US AQI") : tr("European AQI"),
          meter: Math.min(1, v / (us ? 300 : 100)) })
      }
    }

    if (c.uv !== null) {
      var uvSub = today && today.uvMax !== null
        ? tr("Max today: %1 (%2)").arg(Commons.I18n.formatNumber(Math.round(today.uvMax))).arg(tr(Model.uvLabel(today.uvMax)))
        : ""
      list.push({ icon: glyph(0xF0599), title: tr("UV INDEX"),
        value: Commons.I18n.formatNumber(Math.round(c.uv)) + "  " + tr(Model.uvLabel(c.uv)),
        sub: uvSub, meter: Math.min(1, c.uv / 11) })
    }

    if (c.windKmh !== null) {
      var windSub = []
      if (c.gustKmh !== null) windSub.push(tr("Gusts %1").arg(speed(c.gustKmh)))
      if (c.windDir !== null) windSub.push(tr("from %1").arg(Model.cardinal(c.windDir)))
      list.push({ icon: glyph(0xF059D), title: tr("WIND"), value: speed(c.windKmh),
        sub: windSub.join(" · "), arrow: c.windDir !== null ? c.windDir : -1 })
    }

    if (today && today.precipMm !== null) {
      var pSub
      if (tomorrow && tomorrow.precipMm !== null && tomorrow.precipMm > 0)
        pSub = tr("%1 expected tomorrow").arg(precip(tomorrow.precipMm))
          + (tomorrow.pop !== null ? " (" + Commons.I18n.formatNumber(Math.round(tomorrow.pop)) + "%)" : "")
      else
        pSub = tr("None expected tomorrow")
      list.push({ icon: glyph(0xF0597), title: tr("PRECIPITATION"),
        value: tr("%1 today").arg(precip(today.precipMm)), sub: pSub })
    }

    if (c.humidityValue !== null) {
      list.push({ icon: glyph(0xF058E), title: tr("HUMIDITY"),
        value: Commons.I18n.formatNumber(Math.round(c.humidityValue)) + "%",
        sub: c.dewPointC !== null ? tr("The dew point is %1 right now.").arg(tc(c.dewPointC)) : "" })
    }

    if (c.visibilityM !== null) {
      var km = c.visibilityM / 1000
      var vSub = km >= 10 ? tr("Perfectly clear view.") : km >= 5 ? tr("Good visibility.")
        : km >= 1 ? tr("Haze is reducing visibility.") : tr("Poor visibility.")
      list.push({ icon: glyph(0xF0208), title: tr("VISIBILITY"), value: distance(c.visibilityM), sub: vSub })
    }

    if (c.pressureHpa !== null) {
      var trend = ""
      var later = hourly.length > 3 ? hourly[3] : null
      var h0 = hourly.length > 0 ? hourly[0] : null
      if (h0 && later && h0.pressure !== null && later.pressure !== null) {
        var d = later.pressure - h0.pressure
        trend = d > 0.6 ? tr("Rising") : d < -0.6 ? tr("Falling") : tr("Steady")
      }
      list.push({ icon: glyph(0xF029A), title: tr("PRESSURE"), value: pressure(c.pressureHpa), sub: trend })
    }

    return list
  }

  function refresh() {
    // Each full refresh cycle gets a fresh retry budget, so an earlier
    // exhausted round (e.g. waking with the network still down) doesn't
    // starve retries for the rest of the session.
    forecastRetries = 0
    dailyForecastRetries = 0
    // Until geo.omarchy.org answers there is nothing to ask for: wait for it
    // rather than have wttr.in look this machine up. Its answer, or its
    // failure, refreshes again.
    if (detectingLocation && locationQuery === "") return
    if (!forecastProc.running) forecastProc.running = true
    // With coordinates this fetches open-meteo right away — no need to wait
    // for the slow wttr response. Without them it's a no-op until wttr
    // reports the area.
    refreshDailyForecast(null)
  }

  function detectLocation() {
    if (locationProc.running) return
    detectingLocation = true
    locationProc.running = true
  }

  function refreshDailyForecast(sourceReport) {
    if (dailyForecastProc.running) return

    var lat = parseFloat(String(root.locationState.latitude))
    var lon = parseFloat(String(root.locationState.longitude))
    if (isNaN(lat) || isNaN(lon)) {
      var area = sourceReport && sourceReport.nearest_area && sourceReport.nearest_area[0] ? sourceReport.nearest_area[0] : root.areaInfo
      if (!area) return
      lat = parseFloat(String(area.latitude || ""))
      lon = parseFloat(String(area.longitude || ""))
    }
    if (isNaN(lat) || isNaN(lon)) return

    var url = "https://api.open-meteo.com/v1/forecast"
      + "?latitude=" + encodeURIComponent(String(lat))
      + "&longitude=" + encodeURIComponent(String(lon))
      + "&daily=weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,uv_index_max,precipitation_sum,precipitation_probability_max"
      + "&current=temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m,weather_code,is_day,pressure_msl,visibility,dew_point_2m,uv_index,precipitation"
      + "&hourly=temperature_2m,weather_code,precipitation_probability,is_day,pressure_msl"
      + "&forecast_days=10"
      + "&forecast_hours=72"
      + "&timezone=auto"
    dailyForecastProc.command = ["curl", "-fsS", "--max-time", "6", "--max-filesize", "200000", url]
    dailyForecastProc.running = true

    if (!airQualityProc.running) {
      airQualityProc.command = ["curl", "-fsS", "--max-time", "6", "--max-filesize", "20000",
        "https://air-quality-api.open-meteo.com/v1/air-quality"
        + "?latitude=" + encodeURIComponent(String(lat))
        + "&longitude=" + encodeURIComponent(String(lon))
        + "&current=us_aqi,european_aqi&timezone=auto"]
      airQualityProc.running = true
    }
  }

  // ---- Location editing. Clicking the location label swaps it for a search
  //      field; picking a geocoded suggestion persists name + coordinates to
  //      the module's shell.json entry. An empty commit returns to auto.
  // The search field lives in the panel's lazily built content.
  function locationInput() {
    return panel.loadedContent ? panel.loadedContent.locationField : null
  }

  function startEditingLocation() {
    editingLocation = true
    savingLocation = false
    savingLocationQueryStarted = false
    locationSuggestions = []
    suggestionIndex = 0
    Qt.callLater(function() {
      var locationField = root.locationInput()
      if (!locationField) return
      locationField.text = root.configuredLocation
      locationField.selectAll()
      locationField.forceActiveFocus()
    })
  }

  function cancelEditingLocation() {
    editingLocation = false
    savingLocation = false
    savingLocationQueryStarted = false
    locationSuggestions = []
    geocodeDebounce.stop()
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

  function commitLocation() {
    var locationField = root.locationInput()
    if (!locationField) return
    var location = Model.locationCommit(locationField.text, locationSuggestions, suggestionIndex)
    if (location.name === "") {
      clearLocation()
      return
    }
    savingLocation = true
    savingLocationQueryStarted = false
    configuredLocationState = {
      name: location.name,
      latitude: location.latitude,
      longitude: location.longitude
    }
    persistLocation(location.name, location.latitude, location.longitude)
  }

  function clearLocation() {
    persistLocation("", null, null)
    cancelEditingLocation()
  }

  function pickSuggestion(suggestion) {
    if (!suggestion) return
    savingLocation = true
    savingLocationQueryStarted = false
    configuredLocationState = {
      name: suggestion.name,
      latitude: suggestion.latitude,
      longitude: suggestion.longitude
    }
    persistLocation(suggestion.name, suggestion.latitude, suggestion.longitude)
  }

  function finishSavingLocation() {
    if (savingLocation && savingLocationQueryStarted) cancelEditingLocation()
  }

  function persistLocation(name, latitude, longitude) {
    if (name && latitude !== null && longitude !== null)
      locationSaveProc.command = ["omarchy-weather-location", "--set", name, latitude + "," + longitude]
    else if (name)
      locationSaveProc.command = ["omarchy-weather-location", "--set", name]
    else
      locationSaveProc.command = ["omarchy-weather-location", "--clear"]
    locationSaveProc.running = true
  }

  // Debounced geocoding. Only one curl runs at a time; if the query moved on
  // while a fetch was in flight, the latest query is fetched right after.
  function requestGeocode() {
    var locationField = root.locationInput()
    var query = locationField ? locationField.text.trim() : ""
    if (query.length < 2) {
      locationSuggestions = []
      return
    }
    geocodePendingQuery = query
    if (!geocodeProc.running) startGeocode()
  }

  function startGeocode() {
    geocodeActiveQuery = geocodePendingQuery
    geocodeProc.command = ["curl", "-fsS", "--max-time", "5",
      "https://geocoding-api.open-meteo.com/v1/search?name=" + encodeURIComponent(geocodeActiveQuery) + "&count=5&language=en&format=json"]
    geocodeProc.running = true
  }

  function buildForecastDays() {
    return Model.buildForecastDays(report, dailyForecastReport, Qt.formatDate(new Date(), "yyyy-MM-dd"))
  }

  function openMeteoForecastDays() {
    return Model.openMeteoForecastDays(dailyForecastReport, Qt.formatDate(new Date(), "yyyy-MM-dd"))
  }

  function wttrNextForecastDays() {
    return Model.wttrNextForecastDays(report, Qt.formatDate(new Date(), "yyyy-MM-dd"))
  }

  function isFutureForecastDate(dateString) {
    return Model.isFutureForecastDate(dateString, Qt.formatDate(new Date(), "yyyy-MM-dd"))
  }

  function roundedTemp(value) {
    return Model.roundedTemp(value)
  }

  function celsiusToFahrenheit(value) {
    return Model.celsiusToFahrenheit(value)
  }

  function formatTemp(value) {
    return Model.formatTemp(value, useImperial, Commons.I18n.formatNumber)
  }

  function dayName(dateString) {
    var locale = Qt.locale(Commons.I18n.formatLocale)
    return Model.dayName(dateString, function(date) { return locale.standaloneDayName(date.getDay(), Locale.LongFormat) })
  }

  // Bare degree value (no unit letter), used in the forecast row.
  function bareTempForDay(day, kind) {
    return Model.bareTempForDay(day, kind, useImperial, Commons.I18n.formatNumber)
  }

  // Representative icon for a forecast day: the hourly entry nearest noon.
  function dayIcon(day) {
    return Model.dayIcon(day)
  }

  function iconForOpenMeteoCode(code) {
    return Model.iconForOpenMeteoCode(code)
  }

  // Mirrors omarchy-weather-icon's wttr.in code → nerd-font glyph mapping.
  function iconForCode(code, night) {
    return Model.iconForCode(code, night)
  }

  Process {
    id: forecastProc
    command: ["curl", "-fsS", "--max-time", "10", "https://wttr.in/" + root.locationQuery + "?format=j1"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) {
          root.scheduleForecastRetry()
          return
        }
        try {
          var parsed = JSON.parse(raw)
          root.report = parsed
          if (!root.hasConfiguredCoordinates)
            root.label = Model.provisionalCurrentIcon(parsed.current_condition && parsed.current_condition[0], root.label)
          root.forecastRetries = 0
          if (Model.weatherResponseCompletesSave(root.hasConfiguredCoordinates, "wttr"))
            root.finishSavingLocation()
          // Known coordinates already drove the fast open-meteo fetch from
          // refresh(); only a name, or wttr's own IP lookup, needs the area
          // wttr reported.
          if (!root.hasCoordinates)
            root.refreshDailyForecast(parsed)
        } catch (e) {
          // Keep last-good report visible, but try again shortly.
          root.scheduleForecastRetry()
        }
      }
    }
  }

  // wttr.in can be slow or flaky, especially for a location it hasn't
  // cached yet. Retry a few times before leaving it to the refresh timer.
  function scheduleForecastRetry() {
    if (forecastRetries >= 3) return
    forecastRetries++
    forecastRetryTimer.restart()
  }

  Timer {
    id: forecastRetryTimer
    interval: 2500
    onTriggered: if (!forecastProc.running) forecastProc.running = true
  }

  // With configured coordinates this fetch is the only thing that updates the
  // bar icon, so a dropped response (e.g. waking before the network is back)
  // must retry rather than wait out the refresh timer with a stale icon.
  function scheduleDailyForecastRetry() {
    if (dailyForecastRetries >= 3) return
    dailyForecastRetries++
    dailyForecastRetryTimer.restart()
  }

  Timer {
    id: dailyForecastRetryTimer
    interval: 2500
    onTriggered: root.refreshDailyForecast(null)
  }

  Process {
    id: dailyForecastProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) {
          root.scheduleDailyForecastRetry()
          return
        }
        try {
          var parsed = JSON.parse(raw)
          var parsedCurrent = Model.openMeteoCurrentCondition(parsed)
          root.dailyForecastReport = parsed
          root.label = Model.currentIcon(parsedCurrent, root.label)
          root.dailyForecastRetries = 0
          if (Model.weatherResponseCompletesSave(root.hasConfiguredCoordinates, "open-meteo"))
            root.finishSavingLocation()
        } catch (e) {
          // Keep last-good daily forecast visible, but try again shortly.
          root.scheduleDailyForecastRetry()
        }
      }
    }
  }

  Process {
    id: airQualityProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var parsed = Model.parseAirQuality(text)
        if (parsed) root.airQuality = parsed
      }
    }
  }

  Process {
    id: geocodeProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.locationSuggestions = root.editingLocation ? Model.parseGeocodingResults(text) : []
        root.suggestionIndex = 0
        if (root.geocodePendingQuery !== root.geocodeActiveQuery) Qt.callLater(root.startGeocode)
      }
    }
  }

  Timer {
    id: geocodeDebounce
    interval: 300
    onTriggered: root.requestGeocode()
  }

  Process {
    id: locationSaveProc
    onExited: function(exitCode) {
      if (exitCode !== 0 || !root.savingLocation) return

      // FileView handles changed locations. Explicitly refresh here too so
      // saving the already-active location cannot strand the spinner.
      locationFile.reload()
      if (!root.savingLocationQueryStarted) {
        root.savingLocationQueryStarted = true
        root.forecastRetries = 0
        root.dailyForecastRetries = 0
        forecastProc.running = false
        dailyForecastProc.running = false
        Qt.callLater(root.refresh)
      }
    }
  }

  // Omarchy's own lookup: city and coordinates from Cloudflare's view of
  // this network, in weather.json's shape.
  Process {
    id: locationProc
    command: ["curl", "-fsS", "--max-time", "4", "https://geo.omarchy.org/"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.detectingLocation = false
        var detected = Model.parseLocationFile(text)
        var query = Model.wttrLocationQuery(detected.name, detected.latitude, detected.longitude)
        // A new place changes locationQuery, which refreshes. An unchanged
        // one was already fetched; a failure keeps the last place, or with
        // none falls back to wttr.in's own lookup.
        if (query !== "" && query !== root.locationQuery)
          root.detectedLocationState = detected
        else if (root.locationQuery === "")
          root.refresh()
      }
    }
  }

  Timer {
    id: refreshTimer
    interval: root.refreshMinutes * 60 * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      if (root.autoLocation) root.detectLocation()
      root.refresh()
    }
  }

  ShellIpc {
    target: root.ipcTarget

    function open(): void { root.openFromHotkey() }
    function close(): void { root.close() }
    function show(): void { root.openFromHotkey() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function edit(): void { root.openFromHotkey(); root.startEditingLocation() }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(1180))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias locationField: locationField
      implicitHeight: weatherColumn.implicitHeight
      anchors.fill: parent
      blocked: root.editingLocation
      onReturnRequested: root.startEditingLocation()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      function resetScroll() {
        weatherScroll.contentY = 0
        hourlyList.positionViewAtBeginning()
      }
      Keys.onDownPressed: weatherScroll.contentY = Math.min(Math.max(0, weatherScroll.contentHeight - weatherScroll.height), weatherScroll.contentY + 60)
      Keys.onUpPressed: weatherScroll.contentY = Math.max(0, weatherScroll.contentY - 60)

      Flickable {
        id: weatherScroll
        anchors.fill: parent
        contentWidth: width
        contentHeight: weatherColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: weatherColumn
          width: weatherScroll.width
          spacing: Style.space(10)

          Column {
            id: topRow
            width: parent.width
            spacing: Style.space(10)

            // ================= Hero =================
            Rectangle {
              id: heroCard
              width: parent.width
              height: heroCol.implicitHeight + Style.space(20)
              radius: Style.cornerRadius
              color: root.cardColor

              // Quick °C / °F switch
              Row {
                id: unitSwitch
                x: Style.space(10)
                y: Style.space(10)
                z: 1
                spacing: 0
                Repeater {
                  model: [{ unit: "metric", text: "°C" }, { unit: "imperial", text: "°F" }]
                  Rectangle {
                    required property var modelData
                    readonly property bool selected: (modelData.unit === "imperial") === root.useImperial
                    width: unitText.implicitWidth + Style.space(12)
                    height: unitText.implicitHeight + Style.space(4)
                    radius: Math.min(4, Style.cornerRadius)
                    color: selected ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.14)
                         : unitHover.hovered ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.07) : "transparent"
                    Text {
                      id: unitText
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: modelData.text
                      color: parent.selected ? root.fg : root.dim
                      font.family: root.ff
                      font.pixelSize: Style.font.caption
                      font.bold: parent.selected
                    }
                    HoverHandler { id: unitHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: if (!parent.selected) root.setUnit(modelData.unit) }
                  }
                }
              }

              Column {
                id: heroCol
                width: squaresRow.visible ? root.heroWidth : parent.width
                y: Math.round((parent.height - implicitHeight) / 2)
                spacing: Style.space(2)
                topPadding: Style.space(4)

                // Location (click to edit)
                Row {
                  anchors.horizontalCenter: parent.horizontalCenter
                  visible: !root.editingLocation && root.reportLocation !== ""
                  spacing: Style.space(6)
                  TapHandler { onTapped: root.startEditingLocation() }
                  HoverHandler { cursorShape: Qt.PointingHandCursor }
                  Text {
                    textFormat: Text.PlainText
                    text: ""
                    color: root.dim
                    font.family: root.ff
                    font.pixelSize: Style.font.body
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: (root.reportLocation || "").toUpperCase()
                    color: root.dim
                    font.family: root.ff
                    font.pixelSize: Style.font.body
                    font.letterSpacing: 1
                    anchors.verticalCenter: parent.verticalCenter
                  }
                }

                Row {
                  anchors.horizontalCenter: parent.horizontalCenter
                  visible: root.editingLocation
                  spacing: Style.space(6)

                  TextField {
                    id: locationField
                    width: Style.space(220)
                    enabled: !root.savingLocation
                    placeholderText: Commons.I18n.t("weather.searchCity")
                    foreground: root.fg
                    font.family: root.ff
                    onTextChanged: if (root.editingLocation && !root.savingLocation) geocodeDebounce.restart()
                    Keys.onPressed: function(event) {
                      if (event.key === Qt.Key_Escape) {
                        root.cancelEditingLocation(); event.accepted = true
                      } else if (event.key === Qt.Key_Down) {
                        if (root.suggestionIndex < root.locationSuggestions.length - 1) root.suggestionIndex++
                        event.accepted = true
                      } else if (event.key === Qt.Key_Up) {
                        if (root.suggestionIndex > 0) root.suggestionIndex--
                        event.accepted = true
                      } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        root.commitLocation(); event.accepted = true
                      }
                    }
                  }

                  Rectangle {
                    width: Style.space(18)
                    height: Style.space(18)
                    anchors.verticalCenter: parent.verticalCenter
                    radius: Math.min(4, Style.cornerRadius)
                    color: !root.savingLocation && clearLocationArea.containsMouse ? Style.hoverFillFor(root.fg, Commons.Color.accent) : "transparent"
                    Text {
                      textFormat: Text.PlainText
                      anchors.centerIn: parent
                      text: root.savingLocation ? "󰦖" : "✕"
                      font.family: root.ff
                      color: root.dim
                      font.pixelSize: Style.font.bodySmall
                      RotationAnimator on rotation {
                        running: root.savingLocation && !Style.reduceMotion
                        from: 0; to: 360
                        duration: Style.duration(800)
                        loops: Animation.Infinite
                      }
                    }
                    MouseArea {
                      id: clearLocationArea
                      anchors.fill: parent
                      enabled: !root.savingLocation
                      hoverEnabled: true
                      cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                      onClicked: root.clearLocation()
                    }
                  }
                }

                // Icon + big temperature
                Row {
                  anchors.horizontalCenter: parent.horizontalCenter
                  spacing: Style.space(14)
                  LayoutMirroring.enabled: false

                  Text {
                    textFormat: Text.PlainText
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.verticalCenterOffset: 4
                    text: root.label || "—"
                    color: root.current ? root.iconColor(root.current.openMeteoWeatherCode, root.current.isDay) : root.fg
                    font.family: root.ff
                    font.pixelSize: 56
                  }
                  Row {
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(2)
                    Text {
                      id: tempBig
                      textFormat: Text.PlainText
                      text: root.reportTempNum || "—"
                      color: root.fg
                      font.family: root.ff
                      font.pixelSize: 60
                      font.weight: Font.Light
                    }
                    // Unit on top, the same temperature in the other unit below it.
                    Item {
                      width: Math.max(unitLabel.implicitWidth, altTemp.implicitWidth)
                      height: tempBig.height
                      Text {
                        id: unitLabel
                        textFormat: Text.PlainText
                        text: root.current ? root.tempUnit : ""
                        color: root.fg
                        font.family: root.ff
                        font.pixelSize: Style.font.display
                        y: Style.space(10)
                      }
                      Text {
                        id: altTemp
                        textFormat: Text.PlainText
                        text: root.current
                          ? root.displayNumber(root.useImperial ? root.current.temp_C : root.current.temp_F) + (root.useImperial ? "°C" : "°F")
                          : ""
                        color: root.dim
                        font.family: root.ff
                        font.pixelSize: Style.font.bodySmall
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: Style.space(12)
                      }
                    }
                  }
                }

                Text {
                  anchors.horizontalCenter: parent.horizontalCenter
                  visible: text !== ""
                  textFormat: Text.PlainText
                  text: root.conditionLabel
                  color: root.fg
                  font.family: root.ff
                  font.pixelSize: Style.font.heading
                }

                Text {
                  anchors.horizontalCenter: parent.horizontalCenter
                  visible: !!root.today
                  textFormat: Text.PlainText
                  text: root.today
                    ? root.tr("H:%1  L:%2").arg(root.tc(root.today.maxC)).arg(root.tc(root.today.minC))
                      + (root.reportFeels ? "   ·   " + root.tr("Feels like %1").arg(root.reportFeels) : "")
                    : ""
                  color: root.dim
                  font.family: root.ff
                  font.pixelSize: Style.font.subtitle
                }

                // Fallback stats when only wttr.in data is available
                Text {
                  anchors.horizontalCenter: parent.horizontalCenter
                  visible: !root.today && !!root.current
                  textFormat: Text.PlainText
                  text: root.current ? root.tr("Feels %1 · Wind %2 · Humidity %3").arg(root.reportFeels).arg(root.reportWind).arg(root.reportHumidity) : ""
                  color: root.dim
                  font.family: root.ff
                  font.pixelSize: Style.font.subtitle
                }
              }

              // Current conditions at a glance (was the detail tiles)
              Rectangle {
                visible: squaresRow.visible
                x: root.heroWidth
                y: Style.space(14)
                width: Style.spacing.hairline
                height: parent.height - Style.space(28)
                color: root.fg
                opacity: 0.12
              }

              // Four big squares: air quality, wind, precipitation, humidity.
              Row {
                id: squaresRow
                visible: root.squares.length > 0
                x: root.heroWidth + Style.space(20)
                y: Style.space(10)
                width: parent.width - x - Style.space(10)
                height: parent.height - Style.space(20)
                spacing: Style.space(10)

                Repeater {
                  model: root.squares

                  Rectangle {
                    required property var modelData
                    width: Math.floor((squaresRow.width - 3 * squaresRow.spacing) / 4)
                    height: squaresRow.height
                    radius: Style.cornerRadius
                    color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.05)

                    Column {
                      x: Style.space(12)
                      width: parent.width - Style.space(24)
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.space(6)

                      Row {
                        spacing: Style.space(6)
                        Text {
                          textFormat: Text.PlainText
                          text: modelData.icon
                          color: root.dim
                          font.family: root.ff
                          font.pixelSize: Style.font.bodySmall
                          anchors.verticalCenter: parent.verticalCenter
                        }
                        Text {
                          textFormat: Text.PlainText
                          text: modelData.title
                          color: root.dim
                          font.family: root.ff
                          font.pixelSize: Style.font.caption
                          font.letterSpacing: 1
                          anchors.verticalCenter: parent.verticalCenter
                        }
                      }
                      Row {
                        spacing: Style.space(8)
                        Text {
                          id: bigNum
                          textFormat: Text.PlainText
                          text: modelData.big
                          color: root.fg
                          font.family: root.ff
                          font.pixelSize: Style.font.display * 1.4
                          font.bold: true
                        }
                        Text {
                          textFormat: Text.PlainText
                          text: modelData.word || ""
                          color: root.fg
                          font.family: root.ff
                          font.pixelSize: Style.font.subtitle
                          font.bold: true
                          anchors.baseline: bigNum.baseline
                        }
                        // Wind direction: points where the wind blows to
                        Text {
                          visible: modelData.arrow !== undefined && modelData.arrow >= 0
                          textFormat: Text.PlainText
                          text: "↓"
                          rotation: visible ? modelData.arrow : 0
                          color: root.fg
                          font.family: root.ff
                          font.pixelSize: Style.font.heading
                          font.bold: true
                          anchors.verticalCenter: bigNum.verticalCenter
                        }
                      }
                      Item {
                        visible: modelData.meter !== undefined
                        width: parent.width
                        height: Style.space(9)
                        Rectangle {
                          anchors.verticalCenter: parent.verticalCenter
                          width: parent.width
                          height: Style.space(4)
                          radius: height / 2
                          gradient: Gradient {
                            orientation: Gradient.Horizontal
                            stops: {
                              var out = []
                              var c = modelData.stops || []
                              for (var i = 0; i < c.length; i++)
                                out.push(Qt.createQmlObject("import QtQuick; GradientStop {}", this))
                              for (var j = 0; j < out.length; j++) {
                                out[j].position = c.length > 1 ? j / (c.length - 1) : 0
                                out[j].color = c[j]
                              }
                              return out
                            }
                          }
                        }
                        Rectangle {
                          width: Style.space(9)
                          height: width
                          radius: width / 2
                          anchors.verticalCenter: parent.verticalCenter
                          x: modelData.meter !== undefined ? Math.max(0, Math.min(parent.width - width, modelData.meter * parent.width - width / 2)) : 0
                          color: "#ffffff"
                          border.width: 2
                          border.color: Qt.rgba(0, 0, 0, 0.45)
                        }
                      }
                      Text {
                        width: parent.width
                        visible: text !== ""
                        textFormat: Text.PlainText
                        text: modelData.sub || ""
                        color: root.dim
                        font.family: root.ff
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                      }
                    }
                  }
                }
              }
            }

            // ================= Hourly forecast =================
            Rectangle {
              id: hourlyCard
              visible: root.hourly.length > 0
              width: parent.width
              height: hourlyCol.implicitHeight + Style.space(20)
              radius: Style.cornerRadius
              color: root.cardColor

              Column {
                id: hourlyCol
                x: Style.space(12)
                y: Style.space(10)
                width: parent.width - Style.space(24)
                spacing: Style.space(8)

                Row {
                  id: hourlyHeader
                  spacing: Style.space(6)
                  Text {
                    textFormat: Text.PlainText
                    text: root.glyph(0xF0150)
                    color: root.dim
                    font.family: root.ff
                    font.pixelSize: Style.font.bodySmall
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: root.tr("HOURLY FORECAST")
                    color: root.dim
                    font.family: root.ff
                    font.pixelSize: Style.font.caption
                    font.letterSpacing: 1
                    anchors.verticalCenter: parent.verticalCenter
                  }
                }
                Rectangle { width: parent.width; height: Style.spacing.hairline; color: root.fg; opacity: 0.12 }

                ListView {
                  id: hourlyList
                  width: parent.width
                  readonly property real cellWidth: Style.space(48)
                  height: Math.round(Style.font.caption * 1.5 + Style.font.display * 1.4 + Style.font.caption * 1.5 + Style.font.body * 1.5 + Style.space(12))
                  orientation: ListView.Horizontal
                  clip: true
                  boundsBehavior: Flickable.StopAtBounds
                  spacing: 0
                  model: root.hourly

                  // Vertical mouse wheel scrolls the strip sideways.
                  WheelHandler {
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: function(event) {
                      var delta = event.angleDelta.y !== 0 ? event.angleDelta.y : event.angleDelta.x
                      var maxX = Math.max(0, hourlyList.contentWidth - hourlyList.width)
                      hourlyList.contentX = Math.max(0, Math.min(maxX, hourlyList.contentX - delta / 2))
                    }
                  }

                  delegate: Item {
                    id: hourCell
                    required property var modelData
                    required property int index
                    width: hourlyList.cellWidth
                    height: hourlyList.height
                    readonly property var sunEvent: {
                      var start = new Date(modelData.time).getTime() - 1800000
                      for (var i = 0; i < root.sunEvents.length; i++) {
                        var e = root.sunEvents[i]
                        if (e.t >= start && e.t < start + 3600000) return e
                      }
                      return null
                    }
                    // Each cell covers its hour ±30 min; markerX is where the sun event falls in it.
                    readonly property real markerX: sunEvent ? (sunEvent.t - (new Date(modelData.time).getTime() - 1800000)) / 3600000 * width : 0
                    readonly property bool night: sunEvent ? false : root.sunEvents.length > 0 ? root.isNightAt(new Date(modelData.time).getTime()) : Number(modelData.isDay) === 0

                    // Night sits on a darker band that breaks exactly at sunrise and sunset.
                    Rectangle {
                      visible: hourCell.night || hourCell.sunEvent !== null
                      color: Qt.rgba(0, 0, 0, 0.28)
                      height: parent.height
                      x: hourCell.sunEvent && !hourCell.sunEvent.rise ? hourCell.markerX : 0
                      width: !hourCell.sunEvent ? parent.width
                        : hourCell.sunEvent.rise ? hourCell.markerX : parent.width - hourCell.markerX
                    }

                  Column {
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: Style.space(6)
                    width: parent.width
                    spacing: Style.space(4)

                    Text {
                      anchors.horizontalCenter: parent.horizontalCenter
                      textFormat: Text.PlainText
                      readonly property bool midnight: index > 0 && modelData.time.slice(11, 13) === "00"
                      // Midnight shows the day name, so the start of each day stands out.
                      text: index === 0 ? root.tr("Now") : midnight ? root.shortDay(modelData.time.slice(0, 10), 1) : modelData.time.slice(11, 13)
                      color: index === 0 || midnight ? root.fg : root.dim
                      font.bold: index === 0 || midnight
                      font.family: root.ff
                      font.pixelSize: Style.font.caption
                    }
                    Text {
                      anchors.horizontalCenter: parent.horizontalCenter
                      textFormat: Text.PlainText
                      text: Model.iconForOpenMeteoCode(modelData.code, Number(modelData.isDay) === 0)
                      color: root.iconColor(modelData.code, modelData.isDay)
                      font.family: root.ff
                      font.pixelSize: Style.font.display
                    }
                    Text {
                      anchors.horizontalCenter: parent.horizontalCenter
                      textFormat: Text.PlainText
                      opacity: modelData.pop !== null && modelData.pop >= 20 ? 1 : 0
                      text: modelData.pop !== null ? Commons.I18n.formatNumber(Math.round(modelData.pop / 10) * 10) + "%" : ""
                      color: root.rainColor
                      font.family: root.ff
                      font.pixelSize: Style.font.caption
                    }
                    Text {
                      anchors.horizontalCenter: parent.horizontalCenter
                      textFormat: Text.PlainText
                      text: root.tc(modelData.tempC)
                      color: root.fg
                      font.family: root.ff
                      font.pixelSize: Style.font.body
                    }
                  }

                  // Sunrise / sunset marker at the minute it happens, measured from this hour's centre.
                  Item {
                    visible: hourCell.sunEvent !== null
                    x: hourCell.markerX
                    width: 1
                    height: parent.height
                    readonly property color tint: hourCell.sunEvent && hourCell.sunEvent.rise ? "#f7c948" : "#f78c38"

                    Rectangle {
                      x: 0
                      y: 0
                      width: 1
                      height: parent.height - y
                      color: parent.tint
                      opacity: 0.6
                    }
                  }
                  }
                }
              }

              // "Midnight" / "Noon" labels in the header row, centred over their hour.
              Repeater {
                model: root.hourly
                Text {
                  required property var modelData
                  required property int index
                  readonly property string hh: modelData.time.slice(11, 13)
                  readonly property bool mark: index > 0 && (hh === "00" || hh === "12")
                  readonly property real centerX: (index + 0.5) * hourlyList.cellWidth - hourlyList.contentX
                  visible: mark && centerX - width / 2 >= hourlyHeader.width + Style.space(12) && centerX + width / 2 <= hourlyList.width
                  x: hourlyCol.x + hourlyList.x + centerX - width / 2
                  y: hourlyCol.y
                  height: hourlyHeader.height
                  verticalAlignment: Text.AlignVCenter
                  textFormat: Text.PlainText
                  text: !mark ? "" : hh === "00" ? root.tr("MIDNIGHT") : root.tr("NOON")
                  color: hh === "00" ? "#7f9cff" : "#8fd3ff"
                  font.family: root.ff
                  font.pixelSize: Style.font.caption
                  font.letterSpacing: 1
                }
              }

              // Sunrise / sunset times, in the header row above their marker lines.
              Repeater {
                model: root.sunEvents
                Row {
                  id: sunLabel
                  required property var modelData
                  readonly property real lineX: root.hourly.length === 0 ? -1
                    : (modelData.t - (new Date(root.hourly[0].time).getTime() - 1800000)) / 3600000 * hourlyList.cellWidth - hourlyList.contentX
                  readonly property color tint: modelData.rise ? "#f7c948" : "#f78c38"
                  // Hidden once it would run into the "HOURLY FORECAST" heading or past the right edge.
                  visible: lineX - width / 2 >= hourlyHeader.width + Style.space(12) && lineX + width / 2 <= hourlyList.width
                  x: hourlyCol.x + hourlyList.x + lineX - width / 2
                  y: hourlyCol.y
                  height: hourlyHeader.height
                  spacing: Style.space(6)
                  Text {
                    textFormat: Text.PlainText
                    text: sunLabel.modelData.rise ? root.glyph(0xF059C) : root.glyph(0xF059B)
                    color: sunLabel.tint
                    font.family: root.ff
                    font.pixelSize: Style.font.bodySmall
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: sunLabel.modelData.label
                    color: sunLabel.tint
                    font.family: root.ff
                    font.pixelSize: Style.font.caption
                    font.letterSpacing: 1
                    anchors.verticalCenter: parent.verticalCenter
                  }
                }
              }
            }
          }

          // ---- Geocoding suggestions while editing the location.
          Column {
            visible: root.editingLocation && !root.savingLocation && root.locationSuggestions.length > 0
            width: parent.width
            spacing: 0
            Repeater {
              model: root.locationSuggestions
              Rectangle {
                required property var modelData
                required property int index
                width: parent.width
                height: suggestionRow.implicitHeight + Style.space(12)
                radius: Style.cornerRadius
                color: index === root.suggestionIndex ? Style.hoverFillFor(root.fg, Commons.Color.accent) : "transparent"
                Row {
                  id: suggestionRow
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(16)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(8)
                  Text {
                    textFormat: Text.PlainText
                    text: modelData.name
                    color: index === root.suggestionIndex ? Style.hoverStateColor(root.fg, Commons.Color.accent) : root.fg
                    font.family: root.ff
                    font.pixelSize: Style.font.body
                  }
                  Text {
                    textFormat: Text.PlainText
                    visible: text !== ""
                    text: modelData.description
                    color: root.dim
                    font.family: root.ff
                    font.pixelSize: Style.font.bodySmall
                    anchors.verticalCenter: parent.verticalCenter
                  }
                }
                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onPositionChanged: root.suggestionIndex = index
                  onClicked: root.pickSuggestion(modelData)
                }
              }
            }
          }

          Text {
            visible: !root.current
            text: Commons.I18n.t("weather.fetching")
            textFormat: Text.PlainText
            color: root.dim
            font.family: root.ff
            font.pixelSize: Style.font.bodySmall
            font.italic: true
          }

          Row {
            id: bottomRow
            width: parent.width
            spacing: Style.space(10)

            // ================= 10-day forecast =================
            Rectangle {
              id: dailyCard
              visible: root.daily.length > 0
              width: Math.round(parent.width * 0.42)
              height: dailyCol.implicitHeight + Style.space(20)
              radius: Style.cornerRadius
              color: root.cardColor

              Column {
                id: dailyCol
                x: Style.space(12)
                y: Style.space(10)
                width: parent.width - Style.space(24)
                spacing: Style.space(4)

                Row {
                  spacing: Style.space(6)
                  Text {
                    textFormat: Text.PlainText
                    text: root.glyph(0xF00ED)
                    color: root.dim
                    font.family: root.ff
                    font.pixelSize: Style.font.bodySmall
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Text {
                    textFormat: Text.PlainText
                    text: root.tr("%1-DAY FORECAST").arg(Commons.I18n.formatNumber(root.daily.length))
                    color: root.dim
                    font.family: root.ff
                    font.pixelSize: Style.font.caption
                    font.letterSpacing: 1
                    anchors.verticalCenter: parent.verticalCenter
                  }
                }

                Repeater {
                  model: root.daily

                  Column {
                    required property var modelData
                    required property int index
                    width: dailyCol.width
                    spacing: Style.space(4)

                    Rectangle { width: parent.width; height: Style.spacing.hairline; color: root.fg; opacity: 0.12 }

                    Item {
                      id: dayRow
                      width: parent.width
                      height: Math.round(Style.font.display * 1.3)
                      readonly property real colDay: Style.space(56)
                      readonly property real colIcon: Style.space(52)
                      readonly property real colTemp: Style.space(40)

                      Text {
                        x: 0
                        width: dayRow.colDay
                        anchors.verticalCenter: parent.verticalCenter
                        textFormat: Text.PlainText
                        text: root.shortDay(modelData.date, index)
                        color: root.fg
                        font.family: root.ff
                        font.pixelSize: Style.font.title
                        font.bold: index === 0
                        elide: Text.ElideRight
                      }

                      Column {
                        x: dayRow.colDay
                        width: dayRow.colIcon
                        anchors.verticalCenter: parent.verticalCenter
                        Text {
                          anchors.horizontalCenter: parent.horizontalCenter
                          textFormat: Text.PlainText
                          text: Model.iconForOpenMeteoCode(modelData.code)
                          color: root.iconColor(modelData.code, 1)
                          font.family: root.ff
                          font.pixelSize: Style.font.display
                        }
                        Text {
                          anchors.horizontalCenter: parent.horizontalCenter
                          visible: modelData.pop !== null && modelData.pop >= 20
                          textFormat: Text.PlainText
                          text: modelData.pop !== null ? Commons.I18n.formatNumber(Math.round(modelData.pop / 10) * 10) + "%" : ""
                          color: root.rainColor
                          font.family: root.ff
                          font.pixelSize: Style.font.caption
                        }
                      }

                      Text {
                        x: dayRow.colDay + dayRow.colIcon
                        width: dayRow.colTemp
                        anchors.verticalCenter: parent.verticalCenter
                        horizontalAlignment: Text.AlignRight
                        textFormat: Text.PlainText
                        text: root.tc(modelData.minC)
                        color: root.dim
                        font.family: root.ff
                        font.pixelSize: Style.font.title
                      }

                      // Range bar
                      Rectangle {
                        id: track
                        x: dayRow.colDay + dayRow.colIcon + dayRow.colTemp + Style.space(10)
                        width: dayRow.width - x - dayRow.colTemp - Style.space(10)
                        height: Style.space(5)
                        radius: height / 2
                        anchors.verticalCenter: parent.verticalCenter
                        color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.12)

                        readonly property real span: Math.max(1, root.rangeMax - root.rangeMin)

                        Rectangle {
                          x: (modelData.minC - root.rangeMin) / track.span * track.width
                          width: Math.max(track.height, (modelData.maxC - modelData.minC) / track.span * track.width)
                          height: parent.height
                          radius: parent.radius
                          gradient: Gradient {
                            orientation: Gradient.Horizontal
                            GradientStop { position: 0; color: Model.tempColor(modelData.minC) }
                            GradientStop { position: 1; color: Model.tempColor(modelData.maxC) }
                          }
                        }

                        // Current temperature dot on today's bar
                        Rectangle {
                          visible: index === 0 && !!root.current && root.current.tempValueC !== undefined && root.current.tempValueC !== null
                          width: Style.space(9)
                          height: width
                          radius: width / 2
                          anchors.verticalCenter: parent.verticalCenter
                          x: visible ? (root.current.tempValueC - root.rangeMin) / track.span * track.width - width / 2 : 0
                          color: "#ffffff"
                          border.width: 2
                          border.color: Qt.rgba(0, 0, 0, 0.45)
                        }
                      }

                      Text {
                        x: dayRow.width - dayRow.colTemp
                        width: dayRow.colTemp
                        anchors.verticalCenter: parent.verticalCenter
                        horizontalAlignment: Text.AlignRight
                        textFormat: Text.PlainText
                        text: root.tc(modelData.maxC)
                        color: root.fg
                        font.family: root.ff
                        font.pixelSize: Style.font.title
                      }
                    }
                  }
                }
              }
            }

            Column {
            id: sideCol
            width: parent.width - (dailyCard.visible ? dailyCard.width + bottomRow.spacing : 0)
            spacing: Style.space(10)

            // ================= Radar =================
            RadarView {
              width: parent.width
              height: dailyCard.visible ? dailyCard.height : Style.space(400)
              lat: root.mapLat
              lon: root.mapLon
              active: root.opened
              fg: root.fg
              dim: root.dim
              ff: root.ff
              title: root.tr("RADAR")
            }
            }
          }
        }
      }
    }
  }

}
