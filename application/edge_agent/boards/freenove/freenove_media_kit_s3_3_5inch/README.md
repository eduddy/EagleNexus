# Freenove Media Kit for ESP32-S3 — FNK0102B (3.5")

Adaptation for the 3.5" variant of the [Freenove Media Kit for
ESP32-S3](https://github.com/Freenove/Freenove_Media_Kit_for_ESP32-S3). The
1.14" variant of the same kit is a separate board directory:
[`freenove_media_kit_s3_1_14inch`](../freenove_media_kit_s3_1_14inch/).

The kit is two boards: a Freenove ESP32-S3-WROOM carrier (module, USB, microSD
slot, camera ribbon socket) that plugs into the FNK0102B media board (display,
speakers, microphones, WS2812s, navigation switch, battery charger) through two
1x20 headers.

## Hardware Overview

| Feature     | Specification                                                     |
|-------------|-------------------------------------------------------------------|
| Chip        | ESP32-S3-WROOM-1 N16R8 (16 MB flash + 8 MB octal PSRAM)           |
| Flash       | 16 MB QIO @ 80 MHz                                                |
| Display     | 3.5" 320x480 ST7796 over SPI                                      |
| Camera      | DVP 8-bit ribbon module (OV2640 / OV3660 / GC0308 / GC2145)       |
| Microphones | Two I2S MEMS mics on one standard-I2S RX bus                      |
| Speaker     | PCM5102A stereo DAC → Class-AB amplifier + headphone jack         |
| microSD     | On-board slot, SDMMC 1-bit                                        |
| RGB LEDs    | 4 chained WS2812 on GPIO48                                        |
| Buttons     | Five-way navigation switch on an ADC ladder (GPIO19) — see Notes  |
| Console     | UART0 via the carrier board's CH343 USB-serial bridge             |

## GPIO Mapping

| Function                | GPIO                            | Notes                                   |
|-------------------------|---------------------------------|-----------------------------------------|
| Camera SCCB SDA / SCL   | 4 / 5                           | I2C0, camera only                       |
| Camera VSYNC / HREF     | 6 / 7                           |                                         |
| Camera XCLK / PCLK      | 15 / 13                         | XCLK 20 MHz                             |
| Camera D0..D7 (Y2..Y9)  | 11, 9, 8, 10, 12, 18, 17, 16    |                                         |
| Mic I2S SCK / WS / SD   | 3 / 14 / 46                     | I2S0 RX, no MCLK                        |
| DAC I2S BCLK / LRCK / DIN | 42 / 41 / 1                   | I2S1 TX, no MCLK                        |
| microSD CLK / CMD / D0  | 39 / 38 / 40                    | SDMMC slot 1, 1-bit                     |
| LCD SDA / SCK / DC      | 21 / 47 / 45                    | SPI2; CS is tied low on the media board |
| LCD RESET               | 20                              | See "GPIO20" below                      |
| LCD backlight           | 2                               | LEDC, active high                       |
| WS2812 data             | 48                              | RMT                                     |
| Navigation switch       | 19                              | ADC2_CH8 ladder — see Notes             |
| Console UART0 TX / RX   | 43 / 44                         | CH343 bridge                            |

Sources: the pin `#define`s in `Sketches/*/*.ino`, the
`CAMERA_MODEL_ESP32S3_EYE` block of `Sketches/*/camera_pins.h`,
`Libraries/TFT_eSPI_Setups.zip → FNK0102B_3.5_320x480_ST7796.h`, and
`Schematic_diagram/SCH_for_ESP32-S3.pdf` +
`Schematic_diagram/SCH_for_Media_Board_3.5inch.pdf`.

## Important Notes

### USB Serial/JTAG is not available — use the UART port

The ESP32-S3's USB Serial/JTAG peripheral is hardwired to GPIO19/20, and the
media board claims both (navigation switch ladder and LCD reset). The console is
therefore UART0 on GPIO43/44, which the carrier board routes to a CH343
USB-serial bridge. Use the carrier board's **UART** USB-C port, not the one
wired to the native USB pins, and install the CH343 driver from the kit
repository's `CH343/` directory if your host does not have it.

Because the same pins are gone, GPIO JTAG debugging is not possible on this kit.

### The navigation switch cannot be used while Wi-Fi is running

The five-way switch is a resistor ladder read as an analogue voltage on GPIO19,
which is **ADC2_CH8**. On the ESP32-S3 the Wi-Fi radio takes ownership of ADC2,
so `adc_oneshot_read()` returns `ESP_ERR_TIMEOUT` for as long as Wi-Fi is up —
which, for edge_agent, is always. The `adc_oneshot` peripheral and the
`nav_switch` device are therefore present but commented out in
`board_peripherals.yaml` / `board_devices.yaml`.

They are kept in the files because they document the ladder accurately. Measured
voltage centres (from Freenove's `driver_button.cpp`), idle sits near 2800 mV:

| Voltage | Direction |
|---------|-----------|
| 0 mV    | ENTER (centre press) |
| 700 mV  | LEFT      |
| 1350 mV | DOWN      |
| 2000 mV | RIGHT     |
| 2600 mV | UP        |

Uncomment both blocks only if you build a firmware variant that keeps the radio
off.

### GPIO20

Freenove's TFT_eSPI setup for this board sets `TFT_RST 20`, and that is what
`board_devices.yaml` uses. The 3.5" schematic also shows a battery-sense divider
reaching GPIO20, and `Sketch_02_1_Battery_Volts` reads the battery on the same
pin — the schematic's net labels do not extract cleanly enough to say which of
the two is actually stuffed on a given board revision. Battery sensing is not
modelled here: it would need ADC2 (same Wi-Fi conflict as above), and the panel
works either way because the ST7796 driver falls back to a software reset when
the pin is not connected. If your panel does not come up, try
`reset_gpio_num: -1`.

### Camera sensors

Freenove has shipped this kit with OV2640, OV3660, GC0308 and GC2145 modules
(its own sketches branch on all four PIDs). `sdkconfig.defaults.board` enables
auto-detect for OV2640 and OV3660, the two that expose a JPEG DVP format in
`esp_cam_sensor`; JPEG keeps the frame buffers small enough for the agent's
media inference path.

GC0308 and GC2145 only offer RGB565/YUV422 over DVP. To use one, add its
Kconfig options (for example `CONFIG_CAMERA_GC0308=y`,
`CONFIG_CAMERA_GC0308_AUTO_DETECT_DVP_INTERFACE_SENSOR=y` and one
`CONFIG_CAMERA_GC0308_DVP_*` format) and expect a raw, much larger frame.

### Audio

Both audio paths are bare I2S with no control bus:

- **Output** — a PCM5102A running off its internal PLL (no MCLK), feeding a
  Class-AB amplifier and the headphone jack. There is no PA-enable GPIO; the
  amplifier's mute pin is strapped through a 0 Ω link.
- **Input** — two MEMS microphones on a single I2S RX bus, strapped to opposite
  L/R slots. The default configuration captures mono. For stereo, set
  `slot_mode: I2S_SLOT_MODE_STEREO` on `i2s_audio_in` and raise `audio_adc`'s
  `adc_max_channel`/`adc_channel_mask` to `2`/`"11"`.

The two paths do not share a clock line, so they occupy separate I2S
controllers (I2S0 for the mics, I2S1 for the DAC).

### microSD

Only CLK/CMD/D0 are routed to the slot, so the card runs in SDMMC 1-bit mode.
`esp_vfs_fat` mounts FAT12/16/32 only — SDXC cards formatted exFAT will not
mount. `format_if_mount_failed` is left `false` so a card is never wiped
silently; re-format with the official
[SD Card Formatter](https://www.sdcard.org/downloads/formatter/) instead. When a
card is present it becomes the `CLAW_PATH_DATA` root; otherwise the firmware
falls back to the on-flash FAT partition.

## Build & Flash

```bash
cd application/edge_agent

# Generate board-manager glue. Rerun this after editing any YAML in this
# directory, otherwise the stale generated code under
# components/gen_bmgr_codes/ is compiled instead.
idf.py bmgr -c ./boards -b freenove_media_kit_s3_3_5inch

idf.py build
idf.py -p /dev/ttyACM0 flash monitor    # Windows: -p COM3
```

If flashing hangs at "Connecting...", hold **BOOT**, tap **RESET**, release
**BOOT**, then retry.

## Partition Table

`partitions_16MB.csv`, selected automatically from
`CONFIG_ESPTOOLPY_FLASHSIZE_16MB=y` by
`tools/cmake/flash_partition_defaults.cmake`.

## Files

| File                       | Description                                          |
|----------------------------|------------------------------------------------------|
| `board_info.yaml`          | Board identity (chip, manufacturer, description)     |
| `board_peripherals.yaml`   | I2C0, I2S0/I2S1, SPI2, LEDC pin and bus configuration|
| `board_devices.yaml`       | Audio, display, LED strip, microSD, camera devices   |
| `sdkconfig.defaults.board` | Flash/PSRAM/console defaults, camera and codec Kconfig|
| `setup_device.c`           | ST7796 panel factory for `dev_display_lcd`           |
