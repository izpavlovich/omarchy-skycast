// weather.json holds {"name": ..., "latitude": ..., "longitude": ...} (see
// omarchy-weather-location, which owns the format). Missing, blank, or
// unparseable means the location is auto-detected (see isAutoLocation).
function parseLocationFile(raw) {
  var unset = { name: "", latitude: null, longitude: null }
  try {
    var data = JSON.parse(String(raw || ""))
    if (!data || typeof data !== "object") return unset

    var latitude = parseFloat(data.latitude)
    var longitude = parseFloat(data.longitude)
    var hasCoordinates = !isNaN(latitude) && !isNaN(longitude)
    return {
      name: typeof data.name === "string" ? data.name.replace(/^\s+|\s+$/g, "") : "",
      latitude: hasCoordinates ? latitude : null,
      longitude: hasCoordinates ? longitude : null
    }
  } catch (e) {
    return unset
  }
}

// True when weather.json names no place: the panel then reports for wherever
// geo.omarchy.org places this network.
function isAutoLocation(state) {
  var s = state || {}
  return String(s.name || "") === "" && (s.latitude === null || s.latitude === undefined)
}

// The location to report for: the stored one, or with none stored, the one
// geo.omarchy.org detected. geo.omarchy.org answers in weather.json's shape, so
// both come from parseLocationFile.
function effectiveLocation(configured, detected) {
  return isAutoLocation(configured) && detected ? detected : configured
}

// wttr.in path segment for a configured location: exact coordinates when
// both are present, the URL-encoded name as a fallback (hand-edited
// weather.loc files may only carry a name), empty for IP auto-detect.
function wttrLocationQuery(location, latitude, longitude) {
  var lat = parseFloat(String(latitude))
  var lon = parseFloat(String(longitude))
  if (!isNaN(lat) && !isNaN(lon)) return lat + "," + lon

  var name = String(location || "").replace(/^\s+|\s+$/g, "")
  return name === "" ? "" : encodeURIComponent(name)
}

// Open-Meteo geocoding response → suggestion rows for the location picker.
function parseGeocodingResults(raw) {
  try {
    var data = JSON.parse(String(raw || "{}"))
    var results = data.results
    if (!results || !results.length) return []

    var out = []
    for (var i = 0; i < results.length; i++) {
      var r = results[i]
      if (!r || !r.name || r.latitude === undefined || r.longitude === undefined) continue
      var region = [r.admin1, r.country].filter(function(part) { return !!part }).join(", ")
      out.push({
        name: String(r.name),
        description: region,
        latitude: r.latitude,
        longitude: r.longitude
      })
    }
    return out
  } catch (e) {
    return []
  }
}

function locationCommit(text, suggestions, selectedIndex) {
  var name = String(text || "").replace(/^\s+|\s+$/g, "")
  if (name === "") return { name: "", latitude: null, longitude: null }

  var choices = suggestions || []
  var index = Math.max(0, Math.min(parseInt(selectedIndex, 10) || 0, choices.length - 1))
  var suggestion = choices[index]
  if (suggestion) return suggestion

  return { name: name, latitude: null, longitude: null }
}

function isFutureForecastDate(dateString, todayString) {
  if (!dateString) return false
  return String(dateString).slice(0, 10) > String(todayString || "")
}

function roundedTemp(value) {
  if (value === undefined || value === null || value === "") return ""
  var n = parseFloat(String(value))
  return isNaN(n) ? "" : String(Math.round(n))
}

function celsiusToFahrenheit(value) {
  if (value === undefined || value === null || value === "") return ""
  var n = parseFloat(String(value))
  return isNaN(n) ? "" : (n * 9 / 5) + 32
}

// fmt writes the number for display (QML passes I18n.formatNumber, so a
// Persian reading gets Persian digits); left out, it is written as it is.
function displayNumber(fmt) {
  return typeof fmt === "function" ? fmt : function(v, d) { return d === undefined ? String(v) : Number(v).toFixed(d) }
}

function formatTemp(value, useImperial, fmt) {
  if (value === undefined || value === null || value === "") return ""
  return displayNumber(fmt)(value) + "°" + (useImperial ? "F" : "C")
}

function normalizedUnit(value) {
  return String(value || "").replace(/^\s+|\s+$/g, "").toLowerCase()
}

function localeUsesImperial(localeName) {
  var name = String(localeName || "").replace(".", "_")
  return /^en[_-]US($|[_.-])/.test(name) || /^en[_-]LR($|[_.-])/.test(name) || /^my($|[_.-])/.test(name)
}

function countryUsesImperial(countryName) {
  var country = String(countryName || "")
    .replace(/^\s+|\s+$/g, "")
    .replace(/[._-]+/g, " ")
    .toLowerCase()
  if (!country) return null
  if (country === "us" || country === "usa" || country === "united states" || country === "united states of america") return true
  if (country === "liberia" || country === "myanmar" || country === "burma") return true
  return false
}

function shouldUseImperial(unitOverride, localeName, countryName) {
  var unit = normalizedUnit(unitOverride)
  if (unit === "imperial") return true
  if (unit === "metric") return false

  var countryPreference = countryUsesImperial(countryName)
  if (countryPreference !== null) return countryPreference

  return localeUsesImperial(localeName)
}

function dayName(dateString, formatter) {
  if (!dateString) return ""
  var d = new Date(dateString + "T12:00:00")
  if (isNaN(d.getTime())) return ""
  if (formatter) return formatter(d)
  return ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"][d.getDay()]
}

function openMeteoForecastDays(dailyForecastReport, todayString) {
  var daily = dailyForecastReport && dailyForecastReport.daily ? dailyForecastReport.daily : null
  if (!daily || !daily.time) return []

  var result = []
  for (var i = 0; i < daily.time.length && result.length < 3; ++i) {
    var date = daily.time[i]
    if (!isFutureForecastDate(date, todayString)) continue

    var maxC = daily.temperature_2m_max ? daily.temperature_2m_max[i] : ""
    var minC = daily.temperature_2m_min ? daily.temperature_2m_min[i] : ""
    result.push({
      date: date,
      maxtempC: roundedTemp(maxC),
      mintempC: roundedTemp(minC),
      maxtempF: roundedTemp(celsiusToFahrenheit(maxC)),
      mintempF: roundedTemp(celsiusToFahrenheit(minC)),
      openMeteoWeatherCode: daily.weather_code ? daily.weather_code[i] : null
    })
  }
  return result
}

// Open-Meteo bundles current conditions with the daily forecast request and
// answers far faster than wttr.in. Normalize them to wttr's
// current_condition shape so the panel can use either source
// interchangeably. Open-Meteo reports metric (°C, km/h).
function openMeteoCurrentCondition(dailyForecastReport) {
  var current = dailyForecastReport && dailyForecastReport.current ? dailyForecastReport.current : null
  if (!current || current.temperature_2m === undefined || current.temperature_2m === null) return null
  return {
    temp_C: roundedTemp(current.temperature_2m),
    temp_F: roundedTemp(celsiusToFahrenheit(current.temperature_2m)),
    FeelsLikeC: roundedTemp(current.apparent_temperature),
    FeelsLikeF: roundedTemp(celsiusToFahrenheit(current.apparent_temperature)),
    windspeedKmph: roundedTemp(current.wind_speed_10m),
    windspeedMiles: roundedTemp(current.wind_speed_10m * 0.621371),
    humidity: roundedTemp(current.relative_humidity_2m),
    openMeteoWeatherCode: current.weather_code,
    isDay: current.is_day,
    time: typeof current.time === "string" ? current.time.slice(0, 16) : "",
    tempValueC: num(current.temperature_2m),
    feelsValueC: num(current.apparent_temperature),
    windKmh: num(current.wind_speed_10m),
    windDir: num(current.wind_direction_10m),
    gustKmh: num(current.wind_gusts_10m),
    pressureHpa: num(current.pressure_msl),
    visibilityM: num(current.visibility),
    dewPointC: num(current.dew_point_2m),
    uv: num(current.uv_index),
    precipMm: num(current.precipitation),
    humidityValue: num(current.relative_humidity_2m)
  }
}

// ---- Extended (iPhone-style) details. Everything numeric goes through num()
//      so malformed API values become null instead of NaN or strings.
function num(v) {
  if (v === undefined || v === null || v === "") return null
  var n = parseFloat(String(v))
  return isNaN(n) || !isFinite(n) ? null : n
}

function arr(a, i) {
  return a && i < a.length ? a[i] : null
}

function isoMinute(v) {
  var s = typeof v === "string" ? v : ""
  return /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/.test(s) ? s.slice(0, 16) : ""
}

// Next 24 hours (open-meteo forecast_hours=24 starts at the current hour).
function hourlyItems(report) {
  var h = report && report.hourly ? report.hourly : null
  if (!h || !h.time) return []
  var out = []
  for (var i = 0; i < h.time.length && out.length < 24; ++i) {
    var t = isoMinute(h.time[i])
    var temp = num(arr(h.temperature_2m, i))
    if (!t || temp === null) continue
    out.push({
      time: t,
      tempC: temp,
      code: num(arr(h.weather_code, i)),
      isDay: num(arr(h.is_day, i)),
      pop: num(arr(h.precipitation_probability, i)),
      pressure: num(arr(h.pressure_msl, i))
    })
  }
  return out
}

// Up to 10 days, today included.
function dailyItems(report) {
  var d = report && report.daily ? report.daily : null
  if (!d || !d.time) return []
  var out = []
  for (var i = 0; i < d.time.length && out.length < 10; ++i) {
    var date = /^\d{4}-\d{2}-\d{2}$/.test(String(d.time[i])) ? String(d.time[i]) : ""
    var maxC = num(arr(d.temperature_2m_max, i))
    var minC = num(arr(d.temperature_2m_min, i))
    if (!date || maxC === null || minC === null) continue
    out.push({
      date: date,
      maxC: maxC,
      minC: minC,
      code: num(arr(d.weather_code, i)),
      pop: num(arr(d.precipitation_probability_max, i)),
      precipMm: num(arr(d.precipitation_sum, i)),
      uvMax: num(arr(d.uv_index_max, i)),
      sunrise: isoMinute(arr(d.sunrise, i)),
      sunset: isoMinute(arr(d.sunset, i))
    })
  }
  return out
}

function conditionText(code) {
  var c = parseInt(String(code), 10)
  if (isNaN(c)) return ""
  if (c === 0) return "Clear"
  if (c === 1) return "Mostly Clear"
  if (c === 2) return "Partly Cloudy"
  if (c === 3) return "Cloudy"
  if (c === 45 || c === 48) return "Fog"
  if (c === 51 || c === 53 || c === 55) return "Drizzle"
  if (c === 56 || c === 57) return "Freezing Drizzle"
  if (c === 61 || c === 63) return "Rain"
  if (c === 65) return "Heavy Rain"
  if (c === 66 || c === 67) return "Freezing Rain"
  if (c === 71 || c === 73) return "Snow"
  if (c === 75) return "Heavy Snow"
  if (c === 77) return "Snow Grains"
  if (c === 80 || c === 81) return "Rain Showers"
  if (c === 82) return "Heavy Showers"
  if (c === 85 || c === 86) return "Snow Showers"
  if (c === 95) return "Thunderstorms"
  if (c === 96 || c === 99) return "Thunderstorms with Hail"
  return ""
}

function uvLabel(uv) {
  if (uv === null || uv === undefined) return ""
  if (uv < 3) return "Low"
  if (uv < 6) return "Moderate"
  if (uv < 8) return "High"
  if (uv < 11) return "Very High"
  return "Extreme"
}

function aqiLabel(value, us) {
  if (value === null || value === undefined) return ""
  if (us) {
    if (value <= 50) return "Good"
    if (value <= 100) return "Moderate"
    if (value <= 150) return "Unhealthy for Sensitive Groups"
    if (value <= 200) return "Unhealthy"
    if (value <= 300) return "Very Unhealthy"
    return "Hazardous"
  }
  if (value <= 20) return "Good"
  if (value <= 40) return "Fair"
  if (value <= 60) return "Moderate"
  if (value <= 80) return "Poor"
  if (value <= 100) return "Very Poor"
  return "Extremely Poor"
}

function parseAirQuality(raw) {
  try {
    var data = JSON.parse(String(raw || "{}"))
    var c = data && data.current ? data.current : null
    if (!c) return null
    return { us: num(c.us_aqi), eu: num(c.european_aqi) }
  } catch (e) {
    return null
  }
}

function cardinal(deg) {
  if (deg === null || deg === undefined) return ""
  var names = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
  return names[Math.round(((deg % 360) + 360) % 360 / 22.5) % 16]
}

// Apple-ish temperature colour ramp, used by the 10-day range bars.
function tempColor(c) {
  var stops = [[-15, [123, 108, 246]], [0, [74, 168, 255]], [8, [90, 209, 196]],
               [15, [166, 216, 74]], [22, [247, 201, 72]], [29, [247, 140, 56]], [36, [229, 72, 77]]]
  if (c === null || c === undefined || isNaN(c)) c = 10
  if (c <= stops[0][0]) return rgbHex(stops[0][1])
  for (var i = 1; i < stops.length; ++i) {
    if (c <= stops[i][0]) {
      var a = stops[i - 1], b = stops[i]
      var t = (c - a[0]) / (b[0] - a[0])
      return rgbHex([0, 1, 2].map(function(k) { return a[1][k] + (b[1][k] - a[1][k]) * t }))
    }
  }
  return rgbHex(stops[stops.length - 1][1])
}

function rgbHex(rgb) {
  return "#" + rgb.map(function(v) {
    var h = Math.max(0, Math.min(255, Math.round(v))).toString(16)
    return h.length < 2 ? "0" + h : h
  }).join("")
}

function currentIcon(current, fallback) {
  if (!current) return fallback || ""
  if (current.openMeteoWeatherCode !== undefined && current.openMeteoWeatherCode !== null)
    return iconForOpenMeteoCode(current.openMeteoWeatherCode, Number(current.isDay) === 0)
  if (current.weatherCode !== undefined && current.weatherCode !== null)
    return iconForCode(current.weatherCode, false)
  return fallback || ""
}

// wttr.in has no day/night flag. Use its icon only to fill an empty initial
// state, never to replace a day/night-aware icon resolved by Open-Meteo.
function provisionalCurrentIcon(current, resolvedIcon) {
  return resolvedIcon || currentIcon(current, "")
}

function weatherResponseCompletesSave(hasConfiguredCoordinates, source) {
  return hasConfiguredCoordinates ? source === "open-meteo" : source === "wttr"
}

function wttrNextForecastDays(report, todayString) {
  var days = report && report.weather ? report.weather : []
  var result = []
  for (var i = 0; i < days.length && result.length < 3; ++i) {
    if (isFutureForecastDate(days[i].date, todayString)) result.push(days[i])
  }
  return result
}

function buildForecastDays(report, dailyForecastReport, todayString) {
  var days = openMeteoForecastDays(dailyForecastReport, todayString)
  return days.length > 0 ? days : wttrNextForecastDays(report, todayString)
}

function bareTempForDay(day, kind, useImperial, fmt) {
  if (!day) return ""
  var v = useImperial
    ? (kind === "max" ? day.maxtempF : day.mintempF)
    : (kind === "max" ? day.maxtempC : day.mintempC)
  if (v === undefined || v === null || v === "") return ""
  return displayNumber(fmt)(v) + "°"
}

function dayIcon(day) {
  if (!day) return ""
  if (day.openMeteoWeatherCode !== undefined && day.openMeteoWeatherCode !== null)
    return iconForOpenMeteoCode(day.openMeteoWeatherCode)
  if (!day.hourly || day.hourly.length === 0) return ""

  var best = day.hourly[0]
  var bestDist = 9999
  for (var i = 0; i < day.hourly.length; ++i) {
    var t = parseInt(String(day.hourly[i].time || "0"), 10)
    var dist = Math.abs(t - 1200)
    if (dist < bestDist) {
      bestDist = dist
      best = day.hourly[i]
    }
  }
  return iconForCode(best.weatherCode, false)
}

function iconForOpenMeteoCode(code, night) {
  var c = parseInt(String(code || "0"), 10)
  if (c === 0) return iconForCode(113, night)
  if (c === 1 || c === 2) return iconForCode(116, night)
  if (c === 3) return iconForCode(119, night)
  if (c === 45 || c === 48) return iconForCode(143, night)
  if (c === 51 || c === 53 || c === 55 || c === 56 || c === 57 || c === 61) return iconForCode(266, night)
  if (c === 63 || c === 65 || c === 66 || c === 67 || c === 80 || c === 81 || c === 82) return iconForCode(308, night)
  if (c === 71 || c === 73 || c === 75 || c === 77 || c === 85 || c === 86) return iconForCode(338, night)
  if (c === 95 || c === 96 || c === 99) return iconForCode(389, night)
  return iconForCode(119, night)
}

function iconForCode(code, night) {
  var c = parseInt(String(code || "0"), 10)
  switch (c) {
    case 113: return night ? "" : ""
    case 116: return night ? "" : ""
    case 119: case 122: return ""
    case 143: case 248: case 260: return night ? "\ue346" : "\ue313"
    case 176: case 263: case 353: return night ? "" : ""
    case 179: case 227: case 230: case 323: case 326: case 368: return night ? "" : ""
    case 182: case 185: case 281: case 284: case 311: case 314:
    case 317: case 320: case 350: case 362: case 365: case 374: case 377: return ""
    case 200: case 386: case 389: case 392: case 395: return ""
    case 266: case 293: case 296: case 299: case 302: case 305: case 308: case 356: case 359: return ""
    case 329: case 332: case 335: case 338: case 371: return ""
    default: return ""
  }
}

if (typeof module !== "undefined") {
  module.exports = {
    parseLocationFile: parseLocationFile,
    isAutoLocation: isAutoLocation,
    effectiveLocation: effectiveLocation,
    wttrLocationQuery: wttrLocationQuery,
    parseGeocodingResults: parseGeocodingResults,
    locationCommit: locationCommit,
    isFutureForecastDate: isFutureForecastDate,
    roundedTemp: roundedTemp,
    celsiusToFahrenheit: celsiusToFahrenheit,
    formatTemp: formatTemp,
    normalizedUnit: normalizedUnit,
    localeUsesImperial: localeUsesImperial,
    countryUsesImperial: countryUsesImperial,
    shouldUseImperial: shouldUseImperial,
    dayName: dayName,
    openMeteoForecastDays: openMeteoForecastDays,
    openMeteoCurrentCondition: openMeteoCurrentCondition,
    currentIcon: currentIcon,
    provisionalCurrentIcon: provisionalCurrentIcon,
    weatherResponseCompletesSave: weatherResponseCompletesSave,
    wttrNextForecastDays: wttrNextForecastDays,
    buildForecastDays: buildForecastDays,
    bareTempForDay: bareTempForDay,
    dayIcon: dayIcon,
    iconForOpenMeteoCode: iconForOpenMeteoCode,
    iconForCode: iconForCode,
    num: num,
    hourlyItems: hourlyItems,
    dailyItems: dailyItems,
    conditionText: conditionText,
    uvLabel: uvLabel,
    aqiLabel: aqiLabel,
    parseAirQuality: parseAirQuality,
    cardinal: cardinal,
    tempColor: tempColor
  }
}
