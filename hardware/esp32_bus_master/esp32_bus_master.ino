/**
 * SISTCAP Bus Safety & Telemetry Controller — Review 1 Master Firmware
 * Target Board : DOIT ESP32 DEVKIT V1 (30-Pin USB-C, esp32:esp32:esp32)
 *
 * Active Modules (Review 1):
 *   1. NEO-6M GPS (Serial2: RX2=16 <- GPS TX, TX2=17 -> GPS RX @ 9600 baud)
 *      -> Streams live lat/lng/speed/satellites/timestamp to Firebase RTDB
 *         (visible on BOTH Admin Dashboard & User Phone App)
 *   2. AI-Thinker ESP32-CAM (Serial1: RX1=27 <- U0T, TX1=26 -> U0R @ 115200 baud)
 *      -> Responds immediately when Admin or User clicks "Seat Occupancy"
 *         (polls /poll?busId=BUS-01 every 1.5s) AND triggers CAPTURE -> uploads JPEG to
 *         Cloudflare Workers AI (/analyze?busId=BUS-01&push=1) which stores frame & pushes %
 *
 * USB Serial Commands (115200 baud):
 *   SET_WIFI SSID|PASSWORD   -> Saves Wi-Fi credentials permanently into flash (NVS)
 *   PING_CAM                 -> Verifies DOIT ESP32 <-> ESP32-CAM UART link
 *   SNAP                     -> Immediately captures & uploads one test frame
 *   GPS_STATUS               -> Prints current raw NMEA/GPS lock & satellite count
 */

#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <HardwareSerial.h>
#include <Preferences.h>

// Default fallback Wi-Fi (can be updated anytime via USB Serial: SET_WIFI name|pass)
#define DEFAULT_WIFI_SSID      "123456789"
#define DEFAULT_WIFI_PASSWORD  "123456789"
#define BUS_ID                 "BUS-01"

#define WORKER_BASE_URL   "https://sistcap-occupancy.sistcap-bus-ai.workers.dev"
#define CLOUDFLARE_ANALYZE_URL WORKER_BASE_URL "/analyze?busId=" BUS_ID "&push=1"
#define CLOUDFLARE_POLL_URL    WORKER_BASE_URL "/poll?busId=" BUS_ID
#define FIREBASE_GPS_URL  "https://elderly-fall-detection-a0f34-default-rtdb.firebaseio.com/telemetry/live.json"

// Review 1 toggles: GPS + Camera active; Ultrasonic/Buzzer kept off cleanly
#define ULTRASONIC_ENABLED false
#define BUZZER_ENABLED     false

// Pin Assignments (DOIT ESP32 30-Pin USB-C)
#define CAM_RX_PIN    27   // Connects to ESP32-CAM U0T
#define CAM_TX_PIN    26   // Connects to ESP32-CAM U0R
#define GPS_RX_PIN    16   // RX2 -> Connects to NEO-6M TX
#define GPS_TX_PIN    17   // TX2 -> Connects to NEO-6M RX
#define US_TRIG_PIN    5
#define US_ECHO_PIN   18
#define BUZZER_PIN    19

HardwareSerial SerialCam(1);
Preferences prefs;

static String wifiSsid = DEFAULT_WIFI_SSID;
static String wifiPass = DEFAULT_WIFI_PASSWORD;

// GPS state parsed from NMEA ($GPRMC / $GPGGA)
static double gpsLat = 0.0;
static double gpsLng = 0.0;
static double gpsSpeedKmh = 0.0;
static int    gpsSats = 0;
static int    gpsSatsInView = 0;
static bool   gpsHasFix = false;
static unsigned long nmeaByteCount = 0;
static String nmeaLine = "";
static String lastNmeaSample = "";
static String lastGgaLine = "";
static String lastGsvLine = "";

static unsigned long lastGpsPushMs = 0;
static unsigned long lastPollMs = 0;
static unsigned long lastWifiAttemptMs = 0;
static bool wifiAttemptStarted = false;
static bool wifiWasConnected = false;
static String usbCmd = "";

static double nmeaToDecimal(const String &coord, const String &hemi) {
  if (coord.length() < 4) return 0.0;
  int dotIdx = coord.indexOf('.');
  if (dotIdx < 2) return 0.0;
  int degDigits = dotIdx - 2;
  double degrees = coord.substring(0, degDigits).toDouble();
  double minutes = coord.substring(degDigits).toDouble();
  double dec = degrees + (minutes / 60.0);
  if (hemi == "S" || hemi == "W") dec = -dec;
  return dec;
}

static String splitField(const String &line, int targetIdx) {
  int start = 0;
  int idx = 0;
  for (int i = 0; i <= (int)line.length(); i++) {
    if (i == (int)line.length() || line[i] == ',') {
      if (idx == targetIdx) return line.substring(start, i);
      idx++;
      start = i + 1;
    }
  }
  return "";
}

static void parseNmeaSentence(const String &sentence) {
  if (!sentence.startsWith("$GP") && !sentence.startsWith("$GN")) return;

  if (sentence.indexOf("RMC,") > 0) {
    String status = splitField(sentence, 2);
    if (status == "A") {
      double lat = nmeaToDecimal(splitField(sentence, 3), splitField(sentence, 4));
      double lng = nmeaToDecimal(splitField(sentence, 5), splitField(sentence, 6));
      double knots = splitField(sentence, 7).toDouble();
      if (lat != 0.0 && lng != 0.0) {
        gpsLat = lat;
        gpsLng = lng;
        gpsSpeedKmh = knots * 1.852;
        gpsHasFix = true;
      }
    }
    } else if (sentence.indexOf("GSV,") > 0) {
    lastGsvLine = sentence.substring(0, 72);
    int inView = splitField(sentence, 3).toInt();
    if (inView >= 0) gpsSatsInView = inView;
  } else if (sentence.indexOf("GGA,") > 0) {
    lastGgaLine = sentence.substring(0, 72);
    int fixQual = splitField(sentence, 6).toInt();
    gpsSats = splitField(sentence, 7).toInt();
    if (fixQual > 0) {
      double lat = nmeaToDecimal(splitField(sentence, 2), splitField(sentence, 3));
      double lng = nmeaToDecimal(splitField(sentence, 4), splitField(sentence, 5));
      if (lat != 0.0 && lng != 0.0) {
        gpsLat = lat;
        gpsLng = lng;
        gpsHasFix = true;
      }
    }
  }
}

static void pollGps() {
  while (Serial2.available() > 0) {
    char c = (char)Serial2.read();
    nmeaByteCount++;
    if (c == '\n') {
      nmeaLine.trim();
      if (nmeaLine.length() > 6) {
        lastNmeaSample = nmeaLine.substring(0, 72);
        parseNmeaSentence(nmeaLine);
      }
      nmeaLine = "";
    } else if (c != '\r' && nmeaLine.length() < 120) {
      if ((c >= 32 && c <= 126)) {
        nmeaLine += c;
      } else {
        nmeaLine += '?';
      }
    }
  }
}

static void startWifiConnect(bool forceRestart = false) {
  if (wifiSsid.length() == 0 || wifiSsid == "YOUR_WIFI_SSID") return;
  if (WiFi.status() == WL_CONNECTED && !forceRestart) return;

  WiFi.mode(WIFI_STA);
  WiFi.setSleep(false);
  WiFi.setMinSecurity(WIFI_AUTH_WPA_PSK);
  WiFi.setAutoReconnect(true);
  WiFi.persistent(false);
  if (forceRestart || wifiAttemptStarted) {
    WiFi.disconnect(false, false);
    delay(120);
  }
  Serial.printf("[WiFi] Connecting to %s...\n", wifiSsid.c_str());
  WiFi.begin(wifiSsid.c_str(), wifiPass.c_str());
  wifiAttemptStarted = true;
  lastWifiAttemptMs = millis();
}

static void ensureWifi() {
  bool nowConnected = (WiFi.status() == WL_CONNECTED);
  if (nowConnected) {
    if (!wifiWasConnected) {
      wifiWasConnected = true;
      Serial.printf("[WiFi] Connected! IP=%s RSSI=%d\n",
                    WiFi.localIP().toString().c_str(), WiFi.RSSI());
    }
    return;
  }
  if (wifiWasConnected) {
    wifiWasConnected = false;
    Serial.println("[WiFi] Connection lost - retrying...");
  }
  if (wifiSsid.length() == 0 || wifiSsid == "YOUR_WIFI_SSID") return;

  // Non-blocking retry only every 25s so ESP-IDF DHCP never gets interrupted mid-handshake
  if (!wifiAttemptStarted || (millis() - lastWifiAttemptMs >= 25000)) {
    startWifiConnect(wifiAttemptStarted);
  }
}

static void pushGpsToFirebase() {
  if (!gpsHasFix) {
    Serial.printf("[GPS] Waiting satellite lock (nmeaBytes=%lu, sats=%d, sample=%s)\n",
                  nmeaByteCount, gpsSats, lastNmeaSample.c_str());
    return;
  }
  Serial.printf("[GPS] Fix: lat=%.6f lng=%.6f spd=%.1fkm/h sats=%d\n",
                gpsLat, gpsLng, gpsSpeedKmh, gpsSats);

  if (WiFi.status() != WL_CONNECTED) return;

  WiFiClientSecure client;
  client.setInsecure();
  HTTPClient http;
  if (http.begin(client, FIREBASE_GPS_URL)) {
    http.addHeader("Content-Type", "application/json");
    unsigned long ts = (unsigned long)(1797000000UL + (millis() / 1000UL));
    String json = "{";
    json += "\"lat\":" + String(gpsLat, 6) + ",";
    json += "\"lng\":" + String(gpsLng, 6) + ",";
    json += "\"lon\":" + String(gpsLng, 6) + ",";
    json += "\"speed\":" + String(gpsSpeedKmh, 1) + ",";
    json += "\"satellites\":" + String(gpsSats) + ",";
    json += "\"timestamp\":" + String(ts) + ",";
    json += "\"busId\":\"" + String(BUS_ID) + "\"";
    json += "}";
    int code = http.PATCH(json);
    Serial.printf("[Firebase GPS] PATCH HTTP %d\n", code);
    http.end();
  }
}

static void captureAndUploadToCloudflare() {
  while (SerialCam.available() > 0) SerialCam.read();

  Serial.println("[CAM] Requesting JPEG from ESP32-CAM...");
  SerialCam.println("CAPTURE");

  String header = "";
  size_t imgLen = 0;
  unsigned long deadline = millis() + 8000;
  while (millis() < deadline) {
    if (SerialCam.available() > 0) {
      char c = (char)SerialCam.read();
      if (c == '\n') {
        header.trim();
        if (header.startsWith("<<<IMG_START:") && header.endsWith(">>>")) {
          imgLen = (size_t)header.substring(13, header.length() - 3).toInt();
          break;
        }
        header = "";
      } else if (c != '\r' && header.length() < 80) {
        header += c;
      }
    }
  }

  if (imgLen == 0 || imgLen > 120000) {
    Serial.printf("[CAM] No valid frame received (len=%u)\n", (unsigned)imgLen);
    return;
  }

  uint8_t *buf = (uint8_t *)malloc(imgLen);
  if (!buf) {
    Serial.println("[CAM] Out of RAM allocating JPEG buffer.");
    return;
  }

  size_t got = 0;
  unsigned long dataDeadline = millis() + 8000;
  while (got < imgLen && millis() < dataDeadline) {
    int avail = SerialCam.available();
    if (avail > 0) {
      int toRead = min((size_t)avail, imgLen - got);
      got += SerialCam.readBytes(buf + got, toRead);
    } else {
      delay(1);
    }
  }

  if (got != imgLen) {
    Serial.printf("[CAM] Truncated frame (%u/%u bytes)\n", (unsigned)got, (unsigned)imgLen);
    free(buf);
    return;
  }

  Serial.printf("[CAM] Captured %u JPEG bytes (SOI=%02X%02X)\n", (unsigned)got, buf[0], buf[1]);

  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("[Cloudflare] Offline - frame verified locally.");
    free(buf);
    return;
  }

  WiFiClientSecure client;
  client.setInsecure();
  HTTPClient http;
  http.setTimeout(15000);
  if (http.begin(client, CLOUDFLARE_ANALYZE_URL)) {
    http.addHeader("Content-Type", "image/jpeg");
    int code = http.POST(buf, got);
    String resp = http.getString();
    Serial.printf("[Cloudflare] HTTP %d -> %s\n", code, resp.substring(0, 180).c_str());
    http.end();
  }
  free(buf);
}

static bool pollOnDemandCapture() {
  if (WiFi.status() != WL_CONNECTED) return false;
  WiFiClientSecure client;
  client.setInsecure();
  HTTPClient http;
  http.setTimeout(3500);
  bool requested = false;
  if (http.begin(client, CLOUDFLARE_POLL_URL)) {
    int code = http.GET();
    if (code == 200) {
      String body = http.getString();
      body.trim();
      requested = (body == "1");
    }
    http.end();
  }
  return requested;
}

static void handleUsbCommand(String cmd) {
  cmd.trim();
  if (cmd.length() == 0) return;

  String upper = cmd;
  upper.toUpperCase();

  if (upper.startsWith("SET_WIFI ")) {
    String rest = cmd.substring(9);
    int sep = rest.indexOf('|');
    if (sep > 0) {
      wifiSsid = rest.substring(0, sep);
      wifiPass = rest.substring(sep + 1);
      prefs.putString("ssid", wifiSsid);
      prefs.putString("pass", wifiPass);
      wifiWasConnected = false;
      Serial.printf("[WiFi] Saved SSID=%s to NVS. Connecting...\n", wifiSsid.c_str());
      startWifiConnect(true);
    } else {
      Serial.println("[WiFi] Format: SET_WIFI YourSSID|YourPassword");
    }
  } else if (upper == "SNAP") {
    captureAndUploadToCloudflare();
  } else if (upper == "PING_CAM") {
    SerialCam.println("PING");
    delay(250);
    Serial.print("[CAM_REPLY] ");
    while (SerialCam.available() > 0) Serial.write(SerialCam.read());
    Serial.println();
  } else if (upper == "GPS_STATUS") {
    Serial.printf("[GPS_STATUS] nmeaBytes=%lu fix=%d sats=%d inView=%d lat=%.6f lng=%.6f spd=%.1f\n  GGA: %s\n  GSV: %s\n  LAST: %s\n",
                  nmeaByteCount, gpsHasFix ? 1 : 0, gpsSats, gpsSatsInView, gpsLat, gpsLng, gpsSpeedKmh,
                  lastGgaLine.c_str(), lastGsvLine.c_str(), lastNmeaSample.c_str());
  } else if (upper == "WIFI_SCAN") {
    Serial.println("[WiFi] Scanning 2.4GHz networks...");
    WiFi.setAutoReconnect(false);
    WiFi.disconnect(false, false);
    delay(200);
    int n = WiFi.scanNetworks(false, true);
    for (int i = 0; i < n; i++) {
      Serial.printf("  #%d SSID='%s' RSSI=%d ch=%d enc=%d\n",
                    i + 1, WiFi.SSID(i).c_str(), WiFi.RSSI(i), WiFi.channel(i), (int)WiFi.encryptionType(i));
    }
    if (n <= 0) Serial.printf("  (none found, code=%d)\n", n);
    WiFi.scanDelete();
    startWifiConnect(true);
  } else if (upper == "WIFI_STATUS") {
    Serial.printf("[WIFI_STATUS] ssid=%s connected=%d status=%d ip=%s\n",
                  wifiSsid.c_str(), WiFi.status() == WL_CONNECTED ? 1 : 0, (int)WiFi.status(),
                  WiFi.localIP().toString().c_str());
  }
}

void setup() {
  Serial.begin(115200);
  delay(300);

  prefs.begin("sistcap", false);
  String savedSsid = prefs.getString("ssid", "");
  if (savedSsid.length() > 0) {
    wifiSsid = savedSsid;
    wifiPass = prefs.getString("pass", "");
  }

  pinMode(BUZZER_PIN, OUTPUT);
  digitalWrite(BUZZER_PIN, LOW);
  pinMode(US_TRIG_PIN, INPUT);
  pinMode(US_ECHO_PIN, INPUT);

  SerialCam.begin(115200, SERIAL_8N1, CAM_RX_PIN, CAM_TX_PIN);
  Serial2.begin(9600, SERIAL_8N1, GPS_RX_PIN, GPS_TX_PIN);

  Serial.println("\n=== SISTCAP DOIT ESP32 (Review 1: GPS + On-Demand CAM) ===");
  WiFi.onEvent([](WiFiEvent_t event, WiFiEventInfo_t info) {
    if (event == ARDUINO_EVENT_WIFI_STA_GOT_IP) {
      Serial.printf("[WiFi Event] GOT_IP=%s\n", WiFi.localIP().toString().c_str());
    } else if (event == ARDUINO_EVENT_WIFI_STA_DISCONNECTED) {
      Serial.printf("[WiFi Event] DISCONNECTED reason=%d\n", info.wifi_sta_disconnected.reason);
    }
  });
  startWifiConnect(false);

  SerialCam.println("PING");
  delay(250);
  while (SerialCam.available() > 0) {
    Serial.write(SerialCam.read());
  }
}

void loop() {
  pollGps();
  ensureWifi();

  while (Serial.available() > 0) {
    char c = (char)Serial.read();
    if (c == '\n' || c == '\r') {
      if (usbCmd.length() > 0) {
        handleUsbCommand(usbCmd);
        usbCmd = "";
      }
    } else if (usbCmd.length() < 96) {
      usbCmd += c;
    }
  }

  unsigned long now = millis();
  if (now - lastGpsPushMs >= 3000) {
    lastGpsPushMs = now;
    pushGpsToFirebase();
  }

  if (now - lastPollMs >= 2000) {
    lastPollMs = now;
    if (pollOnDemandCapture()) {
      Serial.println("[TRIGGER] On-demand Seat Occupancy requested by App/Admin!");
      captureAndUploadToCloudflare();
    }
  }
}
