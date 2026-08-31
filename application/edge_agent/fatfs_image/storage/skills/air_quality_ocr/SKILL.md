---
{
  "name": "air_quality_ocr",
  "description": "Read the bedroom air quality monitor by pointing the board camera at its display: report PM2.5, PM10, CO2, TVOC, formaldehyde, AQI, temperature and humidity, and push them to Home Assistant as bedroom sensors. Use for questions like what is the air quality in the bedroom, how is the CO2, or read the air monitor. Requires board_hardware_info skill.",
  "metadata": {
    "cap_groups": [
      "cap_lua",
      "cap_http_request",
      "cap_llm_inspect"
    ],
    "manage_mode": "readonly"
  }
}
---

# Air Quality OCR

Use this skill when the user asks about the bedroom air quality, wants the air
monitor read, or wants those readings kept up to date in Home Assistant.

The board camera is pointed at the air quality monitor's display. This skill
photographs that display, reads the numbers off it with `inspect_image`, and
writes them into Home Assistant over the REST API.

Run exactly one script per turn with `lua_run_script`, after reading
`board_hardware_info` and confirming a `camera` device is listed.

If `lua_run_script` returns an error, report that error directly to the user.
Do not retry with changed arguments in the same turn unless the user asks.

## Scripts

| Script | Purpose |
|---|---|
| `scripts/configure_air_quality.lua` | One-time setup: store the Home Assistant URL and token, then verify the connection. |
| `scripts/read_air_quality.lua` | Capture, OCR, and publish one reading. This is the script a schedule should run. |

## Readings

Whatever the panel shows, out of: `aqi`, `pm25`, `pm10`, `co2`, `tvoc`, `hcho`,
`temperature_c`, `humidity_pct`. Anything not visible or not legible is
skipped rather than guessed, so a partial read is normal and is not an error.

Each reading is published as its own entity, `<entity_prefix>_<suffix>` — for
example `sensor.bedroom_air_quality_pm25`. A summary entity is also written at
`<entity_prefix>` itself, holding the AQI when the panel shows one and PM2.5
otherwise, with every reading attached as attributes.

## Setup

1. In Home Assistant, create a long-lived access token: profile page, Security
   tab, bottom of the page.
2. Add the Home Assistant host to `search_http_allowlist` in device settings.
   `http_request` refuses any host that is not on that list.
3. Run `configure_air_quality.lua`. It saves the connection and immediately
   checks it, so a bad URL, a rejected token, or a missing allowlist entry is
   reported now rather than on the first scheduled run.
4. Aim the camera at the monitor's display and run `read_air_quality.lua` with
   `{"publish": false}` to confirm the numbers come back correctly.
5. Run it once with defaults to confirm the entities appear in Home Assistant.

### `configure_air_quality.lua` Args Schema

```json
{
  "type": "object",
  "properties": {
    "base_url": {
      "type": "string",
      "description": "Home Assistant root URL, no trailing /api. Example: http://homeassistant.local:8123"
    },
    "token": {
      "type": "string",
      "description": "Home Assistant long-lived access token."
    },
    "entity_prefix": {
      "type": "string",
      "default": "sensor.bedroom_air_quality",
      "description": "Entity id prefix. Must start with 'sensor.'."
    },
    "friendly_name_prefix": {
      "type": "string",
      "default": "Bedroom Air Quality"
    },
    "area": {
      "type": "string",
      "default": "Bedroom"
    },
    "timeout_ms": {
      "type": "integer",
      "default": 15000,
      "minimum": 1000
    },
    "verify": {
      "type": "boolean",
      "default": true,
      "description": "Check the connection to Home Assistant after saving."
    }
  },
  "required": ["base_url", "token"]
}
```

The token is written to `<storage_root>/config/air_quality_ocr.json` and is
never printed back. Ask the user for it directly; do not invent one, and do not
repeat it in your reply.

### `read_air_quality.lua` Args Schema

```json
{
  "type": "object",
  "properties": {
    "publish": {
      "type": "boolean",
      "default": true,
      "description": "Send the readings to Home Assistant. Set false to only read them out."
    },
    "width": {
      "type": "integer",
      "default": 640,
      "minimum": 0,
      "description": "Requested capture width. 0 keeps the driver default."
    },
    "height": {
      "type": "integer",
      "default": 480,
      "minimum": 0
    },
    "skip_frames": {
      "type": "integer",
      "default": 4,
      "minimum": 0,
      "description": "Warm-up frames discarded so auto-exposure settles on the bright panel."
    },
    "timeout_ms": {
      "type": "integer",
      "default": 3000,
      "minimum": 0
    },
    "keep_frame": {
      "type": "boolean",
      "default": true,
      "description": "Keep the captured JPEG so a bad read can be inspected afterwards."
    }
  }
}
```

## Tool Call Inputs

Read and publish:

```json
{"path":"{CUR_SKILL_DIR}/scripts/read_air_quality.lua","args":{},"timeout_ms":60000}
```

Read without touching Home Assistant, for answering a question or checking aim:

```json
{"path":"{CUR_SKILL_DIR}/scripts/read_air_quality.lua","args":{"publish":false},"timeout_ms":60000}
```

Store the Home Assistant connection:

```json
{"path":"{CUR_SKILL_DIR}/scripts/configure_air_quality.lua","args":{"base_url":"http://homeassistant.local:8123","token":"<user supplied token>"},"timeout_ms":60000}
```

## Keeping it updated

This skill reads on demand. To keep Home Assistant current, use the
`scheduled_task` skill to run the reader on an interval — do not write
scheduler or router rules directly here.

Schedule `run_script` mode against the absolute path of
`scripts/read_air_quality.lua` under the storage root. Every run costs one
vision-model call, so prefer 5 minutes or slower unless the user asks for more.

## Reading the output

The script prints a `readings:` line with everything it recovered, then a
`published N entities` line. Report the readings to the user in plain units.

Warnings worth passing on:

- `dropped implausible reading ...` — a value was outside the sensible range for
  that field and was discarded. Usually a misread digit or glare.
- `no readings could be read from the display` — nothing legible. Suggest
  checking framing, focus, glare on the panel, and that the monitor is on.
- `every Home Assistant publish failed` — the readings were fine but Home
  Assistant rejected them. Check `base_url`, the token, and the allowlist.

The last captured frame stays at `<storage_root>/air_quality/frame.jpg`. If a
read looks wrong, `inspect_image` on that path shows what the camera actually
saw.
