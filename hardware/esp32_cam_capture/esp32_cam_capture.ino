/**
 * SISTCAP Bus Safety System — Stage 2 Camera Firmware
 * Target Board : AI-Thinker ESP32-CAM (esp32:esp32:esp32cam)
 * Camera Sensor: RHYX-M21-45 (GC2145 2MP DVP, RGB565 + Software JPEG via frame2jpg)
 *
 * Boot-Strap Flash Wiring via DOIT ESP32 DEVKIT V1 (30-Pin USB-C CP2102 Bridge):
 *   ESP32 EN  -> ESP32 GND       (holds DevKit MCU in reset -> pure USB-UART bridge)
 *   ESP32 VIN -> ESP32-CAM 5V    (powers ESP32-CAM onboard regulator from USB 5V rail)
 *   ESP32 GND -> ESP32-CAM GND   (common ground)
 *   ESP32 TX0 -> ESP32-CAM U0T   (straight-through to CP2102 RX!)
 *   ESP32 RX0 -> ESP32-CAM U0R   (straight-through to CP2102 TX!)
 *   ESP32-CAM IO0 -> ESP32-CAM GND (BOOT strap: plug before upload, remove after upload)
 *
 * After upload finishes:
 *   1) Disconnect ESP32-CAM IO0 from GND and ESP32 EN from GND.
 *   2) Momentarily press the small RESET button on the underside of ESP32-CAM (or power cycle).
 *   3) Test at 115200 baud with: PING, CAPTURE_INFO, CAPTURE, FLASH_TEST
 */

#include "esp_camera.h"

// Classic AI-Thinker ESP32-CAM Pinout
#define PWDN_GPIO_NUM     32
#define RESET_GPIO_NUM    -1
#define XCLK_GPIO_NUM      0
#define SIOD_GPIO_NUM     26
#define SIOC_GPIO_NUM     27

#define Y9_GPIO_NUM       35
#define Y8_GPIO_NUM       34
#define Y7_GPIO_NUM       39
#define Y6_GPIO_NUM       36
#define Y5_GPIO_NUM       21
#define Y4_GPIO_NUM       19
#define Y3_GPIO_NUM       18
#define Y2_GPIO_NUM        5

#define VSYNC_GPIO_NUM    25
#define HREF_GPIO_NUM     23
#define PCLK_GPIO_NUM     22

#define FLASH_LED_PIN      4

static bool cameraReady = false;
static String rxLine = "";

static bool initCamera() {
  camera_config_t config;
  config.ledc_channel = LEDC_CHANNEL_0;
  config.ledc_timer   = LEDC_TIMER_0;
  config.pin_d0       = Y2_GPIO_NUM;
  config.pin_d1       = Y3_GPIO_NUM;
  config.pin_d2       = Y4_GPIO_NUM;
  config.pin_d3       = Y5_GPIO_NUM;
  config.pin_d4       = Y6_GPIO_NUM;
  config.pin_d5       = Y7_GPIO_NUM;
  config.pin_d6       = Y8_GPIO_NUM;
  config.pin_d7       = Y9_GPIO_NUM;
  config.pin_xclk     = XCLK_GPIO_NUM;
  config.pin_pclk     = PCLK_GPIO_NUM;
  config.pin_vsync    = VSYNC_GPIO_NUM;
  config.pin_href     = HREF_GPIO_NUM;
  config.pin_sccb_sda = SIOD_GPIO_NUM;
  config.pin_sccb_scl = SIOC_GPIO_NUM;
  config.pin_pwdn     = PWDN_GPIO_NUM;
  config.pin_reset    = RESET_GPIO_NUM;

  // CRITICAL FOR RHYX-M21-45 (GC2145): no hardware JPEG support -> RGB565 + frame2jpg().
  config.xclk_freq_hz = 20000000;
  config.pixel_format = PIXFORMAT_RGB565;
  config.grab_mode    = CAMERA_GRAB_LATEST;

  if (psramFound()) {
    config.frame_size  = FRAMESIZE_VGA;      // 640x480 buffered cleanly in 4MB PSRAM
    config.fb_count    = 2;
    config.fb_location = CAMERA_FB_IN_PSRAM;
  } else {
    config.frame_size  = FRAMESIZE_QVGA;     // 320x240 safe DRAM fallback
    config.fb_count    = 1;
    config.fb_location = CAMERA_FB_IN_DRAM;
  }

  esp_err_t err = esp_camera_init(&config);
  if (err != ESP_OK) {
    Serial.printf("CAM_INIT_FAIL:0x%x\n", err);
    return false;
  }

  sensor_t *s = esp_camera_sensor_get();
  if (s != nullptr) {
    s->set_vflip(s, 0);
    s->set_hmirror(s, 0);
  }
  return true;
}

static void handleCapture(bool sendBinary) {
  if (!cameraReady) {
    Serial.println("CAM_ERR:NOT_INITIALIZED");
    return;
  }

  camera_fb_t *stale = esp_camera_fb_get();
  if (stale) esp_camera_fb_return(stale);

  camera_fb_t *fb = esp_camera_fb_get();
  if (!fb) {
    Serial.println("CAM_ERR:CAPTURE_FAILED");
    return;
  }

  uint8_t *jpgBuf = nullptr;
  size_t jpgLen = 0;
  bool ok = frame2jpg(fb, 80, &jpgBuf, &jpgLen);
  int w = fb->width;
  int h = fb->height;
  esp_camera_fb_return(fb);

  if (!ok || !jpgBuf || jpgLen == 0) {
    if (jpgBuf) free(jpgBuf);
    Serial.println("CAM_ERR:JPEG_ENCODE_FAILED");
    return;
  }

  if (!sendBinary) {
    Serial.printf("{\"ok\":true,\"width\":%d,\"height\":%d,\"jpg_bytes\":%u,\"psram\":%s}\n",
                  w, h, (unsigned)jpgLen, psramFound() ? "true" : "false");
    free(jpgBuf);
    return;
  }

  Serial.printf("<<<IMG_START:%u>>>\n", (unsigned)jpgLen);
  Serial.write(jpgBuf, jpgLen);
  Serial.println("\n<<<IMG_END>>>");
  Serial.flush();

  free(jpgBuf);
}

static void processCommand(String cmd) {
  cmd.trim();
  cmd.toUpperCase();
  if (cmd.length() == 0) return;

  if (cmd == "PING") {
    Serial.println(cameraReady ? "PONG_AI_CAM:OK" : "PONG_AI_CAM:CAM_ERR");
  } else if (cmd == "FLASH_TEST") {
    digitalWrite(FLASH_LED_PIN, HIGH);
    delay(200);
    digitalWrite(FLASH_LED_PIN, LOW);
    Serial.println("FLASH_TEST:OK");
  } else if (cmd == "CAPTURE") {
    handleCapture(true);
  } else if (cmd == "CAPTURE_INFO") {
    handleCapture(false);
  } else {
    Serial.printf("UNKNOWN_CMD:%s\n", cmd.c_str());
  }
}

void setup() {
  pinMode(FLASH_LED_PIN, OUTPUT);
  digitalWrite(FLASH_LED_PIN, LOW);

  Serial.begin(115200);
  Serial.setTimeout(50);
  delay(400);

  cameraReady = initCamera();
  Serial.println(cameraReady ? "AI_CAM_BOOT:OK" : "AI_CAM_BOOT:CAM_FAIL");
}

void loop() {
  while (Serial.available() > 0) {
    char c = (char)Serial.read();
    if (c == '\n' || c == '\r') {
      if (rxLine.length() > 0) {
        processCommand(rxLine);
        rxLine = "";
      }
    } else if (rxLine.length() < 64) {
      rxLine += c;
    }
  }
}
