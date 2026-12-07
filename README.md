# Skycast

A weather bar widget for the [Omarchy](https://omarchy.org/) shell. Shows the
current conditions in the bar and opens a detailed panel with hourly and
10-day forecasts, feels-like temperature, wind, UV, pressure, visibility,
sunrise/sunset and air quality.

Based on Omarchy's built-in `omarchy.weather` widget.

## Install

```
omarchy plugin add https://github.com/izpavlovich/omarchy-skycast.git --enable
```

## Use

- Left click: open the forecast panel
- Middle click: refresh
- Right click: send the current weather as a notification

The location comes from Omarchy's weather setting (`omarchy-weather-location`);
when none is set, it is detected from your network.

## Requirements and data sources

- A recent Omarchy release. Skycast calls Omarchy's `omarchy-weather-status`
  and `omarchy-weather-location` commands, so a future Omarchy change to those
  could break it.
- Weather data from [Open-Meteo](https://open-meteo.com/) and
  [wttr.in](https://wttr.in/); location detection from geo.omarchy.org.
- UI text is English only for now.

## License

MIT. Includes code from [Omarchy](https://github.com/basecamp/omarchy),
copyright David Heinemeier Hansson. See [LICENSE](LICENSE).
