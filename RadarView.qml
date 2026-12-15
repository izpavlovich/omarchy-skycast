import QtQuick
import qs.Commons

// Precipitation radar: a CARTO dark base map with RainViewer radar frames on
// top, centred on the forecast location. Fetches only while `active` (the
// panel is open), and loops the last hour of frames.
Rectangle {
  id: radar

  property real lat: NaN
  property real lon: NaN
  property bool active: false
  property color fg: "#ffffff"
  property color dim: "#999999"
  property string ff: Style.fontFamily
  property string title: "RADAR"
  property string timeFormat: "HH:mm"

  // RainViewer's free radar tiles stop at zoom 7.
  readonly property int zoom: 7
  readonly property int tileSize: 256
  readonly property int maxFrames: 7
  readonly property string radarHost: "https://tilecache.rainviewer.com"
  readonly property string esri: "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/"

  property var frames: []
  property int frameIndex: -1
  property double lastFetch: 0
  property bool failed: false

  readonly property bool hasLocation: !isNaN(lat) && !isNaN(lon) && Math.abs(lat) < 85
  readonly property real worldSize: Math.pow(2, zoom) * tileSize
  readonly property real centerX: hasLocation ? (lon + 180) / 360 * worldSize : 0
  readonly property real centerY: {
    if (!hasLocation) return 0
    var r = lat * Math.PI / 180
    return (1 - Math.log(Math.tan(r) + 1 / Math.cos(r)) / Math.PI) / 2 * worldSize
  }

  // Tiles needed to cover the view, with their on-screen offsets.
  readonly property var tiles: {
    if (!hasLocation || map.width <= 0 || map.height <= 0) return []
    var n = Math.pow(2, zoom)
    var left = centerX - map.width / 2
    var top = centerY - map.height / 2
    var list = []
    for (var ty = Math.floor(top / tileSize); ty <= Math.floor((top + map.height) / tileSize); ty++) {
      if (ty < 0 || ty >= n) continue
      for (var tx = Math.floor(left / tileSize); tx <= Math.floor((left + map.width) / tileSize); tx++) {
        list.push({ x: tx * tileSize - left, y: ty * tileSize - top, tx: ((tx % n) + n) % n, ty: ty })
      }
    }
    return list
  }

  radius: Style.cornerRadius
  color: Qt.rgba(fg.r, fg.g, fg.b, 0.06)

  function fetchFrames() {
    if (!active || !hasLocation) return
    if (Date.now() - lastFetch < 5 * 60 * 1000 && frames.length > 0) return
    lastFetch = Date.now()
    var xhr = new XMLHttpRequest()
    xhr.timeout = 10000
    xhr.onreadystatechange = function() {
      if (xhr.readyState !== XMLHttpRequest.DONE) return
      if (xhr.status !== 200 || xhr.responseText.length > 65536) { radar.failed = frames.length === 0; return }
      try {
        var data = JSON.parse(xhr.responseText)
        if (data.host !== radar.radarHost || !data.radar || !Array.isArray(data.radar.past)) throw "bad"
        var list = []
        var past = data.radar.past.slice(-radar.maxFrames)
        for (var i = 0; i < past.length; i++) {
          var p = past[i]
          if (typeof p.path === "string" && /^\/v2\/radar\/[0-9a-f]{1,32}$/.test(p.path) && typeof p.time === "number")
            list.push({ time: p.time, path: p.path })
        }
        if (list.length === 0) throw "empty"
        radar.frames = list
        radar.frameIndex = list.length - 1
        radar.failed = false
      } catch (e) {
        radar.failed = frames.length === 0
      }
    }
    xhr.open("GET", "https://api.rainviewer.com/public/weather-maps.json")
    xhr.send()
  }

  onActiveChanged: if (active) fetchFrames()
  onHasLocationChanged: fetchFrames()

  // Loop through the frames, holding on the newest one a little longer.
  Timer {
    running: radar.active && radar.visible && radar.frames.length > 1 && !Style.reduceMotion
    interval: radar.frameIndex === radar.frames.length - 1 ? 1600 : 450
    repeat: true
    onTriggered: radar.frameIndex = (radar.frameIndex + 1) % radar.frames.length
  }

  Item {
    id: map
    anchors.fill: parent
    anchors.margins: Style.space(1)
    clip: true

    Repeater {
      model: radar.tiles
      Image {
        required property var modelData
        x: modelData.x
        y: modelData.y
        width: radar.tileSize
        height: radar.tileSize
        asynchronous: true
        cache: true
        source: radar.active ? radar.esri + "World_Dark_Gray_Base/MapServer/tile/" + radar.zoom + "/" + modelData.ty + "/" + modelData.tx : ""
      }
    }

    Repeater {
      model: radar.frames
      Item {
        id: frameLayer
        required property var modelData
        required property int index
        anchors.fill: parent
        opacity: index === radar.frameIndex ? 0.7 : 0
        Repeater {
          model: radar.tiles
          Image {
            required property var modelData
            x: modelData.x
            y: modelData.y
            width: radar.tileSize
            height: radar.tileSize
            sourceSize.width: radar.tileSize * 2
            sourceSize.height: radar.tileSize * 2
            asynchronous: true
            cache: true
            smooth: true
            source: radar.active ? radar.radarHost + frameLayer.modelData.path + "/512/" + radar.zoom + "/" + modelData.tx + "/" + modelData.ty + "/2/1_1.png" : ""
          }
        }
      }
    }

    // Place names and borders above the radar
    Repeater {
      model: radar.tiles
      Image {
        required property var modelData
        x: modelData.x
        y: modelData.y
        width: radar.tileSize
        height: radar.tileSize
        asynchronous: true
        cache: true
        source: radar.active ? radar.esri + "World_Dark_Gray_Reference/MapServer/tile/" + radar.zoom + "/" + modelData.ty + "/" + modelData.tx : ""
      }
    }

    // You are here
    Rectangle {
      visible: radar.hasLocation
      width: Style.space(10)
      height: width
      radius: width / 2
      x: map.width / 2 - width / 2
      y: map.height / 2 - height / 2
      color: "#ffffff"
      border.width: 2
      border.color: Qt.rgba(0, 0, 0, 0.6)
    }
  }

  // Header
  Rectangle {
    x: Style.space(8)
    y: Style.space(8)
    width: header.implicitWidth + Style.space(12)
    height: header.implicitHeight + Style.space(6)
    radius: Math.min(4, Style.cornerRadius)
    color: Qt.rgba(0, 0, 0, 0.55)
    Row {
      id: header
      anchors.centerIn: parent
      spacing: Style.space(6)
      Text {
        textFormat: Text.PlainText
        text: String.fromCodePoint(0xF0437)
        color: radar.fg
        font.family: radar.ff
        font.pixelSize: Style.font.bodySmall
        anchors.verticalCenter: parent.verticalCenter
      }
      Text {
        textFormat: Text.PlainText
        text: radar.title + (radar.frameIndex >= 0 && radar.frames[radar.frameIndex]
          ? "  ·  " + Qt.formatTime(new Date(radar.frames[radar.frameIndex].time * 1000), radar.timeFormat)
          : "")
        color: radar.fg
        font.family: radar.ff
        font.pixelSize: Style.font.caption
        font.letterSpacing: 1
        anchors.verticalCenter: parent.verticalCenter
      }
    }
  }

  // Progress through the loop
  Row {
    visible: radar.frames.length > 1
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.bottom: parent.bottom
    anchors.bottomMargin: Style.space(10)
    spacing: Style.space(4)
    Repeater {
      model: radar.frames.length
      Rectangle {
        required property int index
        width: Style.space(14)
        height: Style.space(3)
        radius: height / 2
        color: "#ffffff"
        opacity: index === radar.frameIndex ? 0.9 : 0.3
      }
    }
  }

  Text {
    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.margins: Style.space(6)
    textFormat: Text.PlainText
    text: "Esri · RainViewer"
    color: radar.dim
    font.family: radar.ff
    font.pixelSize: Style.font.caption * 0.85
  }

  Text {
    visible: !radar.hasLocation || radar.failed
    anchors.centerIn: parent
    textFormat: Text.PlainText
    text: radar.hasLocation ? "Radar unavailable" : "No location"
    color: radar.dim
    font.family: radar.ff
    font.pixelSize: Style.font.bodySmall
  }
}
