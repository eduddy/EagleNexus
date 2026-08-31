-- --------------------------------------------------------------
-- Read an air quality monitor's display with the board camera and
-- publish the values to Home Assistant.
--
-- Pipeline: capture JPEG -> inspect_image (OCR) -> validate -> HTTP POST.
-- --------------------------------------------------------------

-- 1. Requires
local arg_schema = require("arg_schema")
local board_manager = require("board_manager")
local camera = require("camera")
local capability = require("capability")
local image = require("image")
local json = require("json")
local storage = require("storage")

-- 2. Constants
local SOURCE_CAP = "air_quality_ocr"
local CONFIG_DIR = "config"
local CONFIG_FILE = "air_quality_ocr.json"
local FRAME_DIR = "air_quality"
local FRAME_FILE = "frame.jpg"

local DEFAULT_TIMEOUT_MS = 3000
local DEFAULT_SKIP_FRAMES = 4
local DEFAULT_WIDTH = 640
local DEFAULT_HEIGHT = 480
local DEFAULT_HTTP_TIMEOUT_MS = 15000

-- Readings this skill knows how to OCR, in the order they are reported.
-- `min`/`max` are plausibility bounds: an OCR result outside them is treated
-- as a misread and dropped rather than published as a bogus sensor value.
local FIELDS = {
  { key = "aqi", suffix = "aqi", label = "AQI", unit = nil, device_class = "aqi", min = 0, max = 500 },
  { key = "pm25", suffix = "pm25", label = "PM2.5", unit = "ug/m3", device_class = "pm25", min = 0, max = 1000 },
  { key = "pm10", suffix = "pm10", label = "PM10", unit = "ug/m3", device_class = "pm10", min = 0, max = 2000 },
  { key = "co2", suffix = "co2", label = "CO2", unit = "ppm", device_class = "carbon_dioxide", min = 300, max = 10000 },
  { key = "tvoc", suffix = "tvoc", label = "TVOC", unit = "ppb", device_class = nil, min = 0, max = 10000 },
  { key = "hcho", suffix = "hcho", label = "Formaldehyde", unit = "mg/m3", device_class = nil, min = 0, max = 10 },
  { key = "temperature_c", suffix = "temperature", label = "Temperature", unit = "C", device_class = "temperature", min = -40, max = 85 },
  { key = "humidity_pct", suffix = "humidity", label = "Humidity", unit = "%", device_class = "humidity", min = 0, max = 100 },
}

-- The OCR contract. Kept strict so the reply can be parsed instead of read.
local OCR_PROMPT = table.concat({
  "This photo shows the display panel of an indoor air quality monitor.",
  "Read the numbers printed on the display.",
  "Respond with a single JSON object and nothing else.",
  "Allowed keys: aqi, pm25, pm10, co2, tvoc, hcho, temperature_c, humidity_pct.",
  "Use a JSON number for every reading you can read with confidence.",
  "Omit a key entirely, or set it to null, when that reading is absent,",
  "blurred, cropped, or ambiguous. Never guess a digit.",
  "Report temperature in Celsius and humidity in percent.",
  "Do not include units, ranges, comments, or explanation.",
  "Example: {\"pm25\": 12, \"co2\": 780, \"temperature_c\": 21.5}",
}, " ")

-- 3. Args
local raw_args = type(args) == "table" and args or {}

local ARG_SCHEMA = {
  timeout_ms = arg_schema.int({ default = DEFAULT_TIMEOUT_MS, min = 0 }),
  skip_frames = arg_schema.int({ default = DEFAULT_SKIP_FRAMES, min = 0 }),
  width = arg_schema.int({ default = DEFAULT_WIDTH, min = 0 }),
  height = arg_schema.int({ default = DEFAULT_HEIGHT, min = 0 }),
  publish = arg_schema.bool({ default = true }),
  keep_frame = arg_schema.bool({ default = true }),
}

local ctx = arg_schema.parse(raw_args, ARG_SCHEMA)

-- 4. Config
local function config_path()
  local root = storage.get_root_dir()
  return storage.join_path(root, CONFIG_DIR, CONFIG_FILE)
end

local function trim_trailing_slash(url)
  while string.sub(url, -1) == "/" do
    url = string.sub(url, 1, -2)
  end
  return url
end

-- Home Assistant credentials live in a config file so the token never has to
-- travel through script args, router rules, or the model's context.
local function load_config()
  local path = config_path()
  if not storage.exists(path) then
    error(string.format(
      "Home Assistant config not found at %s. Run scripts/configure_air_quality.lua first, or pass publish=false to read without publishing.",
      path
    ))
  end

  local text = storage.read_file(path)
  if type(text) ~= "string" or text == "" then
    error("failed to read " .. path)
  end

  local ok, decoded = pcall(json.decode, text)
  if not ok or type(decoded) ~= "table" then
    error(path .. " is not a valid JSON object")
  end

  if type(decoded.base_url) ~= "string" or decoded.base_url == "" then
    error(path .. " is missing base_url")
  end
  if type(decoded.token) ~= "string" or decoded.token == "" then
    error(path .. " is missing token")
  end

  return {
    base_url = trim_trailing_slash(decoded.base_url),
    token = decoded.token,
    entity_prefix = type(decoded.entity_prefix) == "string" and decoded.entity_prefix ~= ""
        and decoded.entity_prefix or "sensor.bedroom_air_quality",
    friendly_name_prefix = type(decoded.friendly_name_prefix) == "string" and decoded.friendly_name_prefix ~= ""
        and decoded.friendly_name_prefix or "Bedroom Air Quality",
    area = type(decoded.area) == "string" and decoded.area ~= "" and decoded.area or "Bedroom",
    timeout_ms = type(decoded.timeout_ms) == "number" and decoded.timeout_ms or DEFAULT_HTTP_TIMEOUT_MS,
  }
end

-- 5. Helpers
-- The vision model is asked for bare JSON but may still wrap it in prose or a
-- code fence, so pull out the first balanced {...} instead of trusting the
-- whole reply to parse.
local function extract_json_object(text)
  local start_index = string.find(text, "{", 1, true)

  while start_index do
    local depth = 0
    local in_string = false
    local escaped = false

    for i = start_index, #text do
      local c = string.sub(text, i, i)

      if in_string then
        if escaped then
          escaped = false
        elseif c == "\\" then
          escaped = true
        elseif c == "\"" then
          in_string = false
        end
      elseif c == "\"" then
        in_string = true
      elseif c == "{" then
        depth = depth + 1
      elseif c == "}" then
        depth = depth - 1
        if depth == 0 then
          return string.sub(text, start_index, i)
        end
      end
    end

    start_index = string.find(text, "{", start_index + 1, true)
  end

  return nil
end

local function parse_readings(text)
  local chunk = extract_json_object(text)
  if not chunk then
    return nil, "the vision model did not return a JSON object"
  end

  local ok, decoded = pcall(json.decode, chunk)
  if not ok or type(decoded) ~= "table" then
    return nil, "the vision model returned malformed JSON"
  end

  local result = { values = {}, count = 0, rejected = {} }

  for _, field in ipairs(FIELDS) do
    local value = tonumber(decoded[field.key])
    if value ~= nil then
      if value >= field.min and value <= field.max then
        result.values[field.key] = value
        result.count = result.count + 1
      else
        result.rejected[#result.rejected + 1] = string.format(
          "%s=%s (outside %g..%g)", field.key, tostring(decoded[field.key]), field.min, field.max
        )
      end
    end
  end

  return result
end

local function format_value(value)
  if value == math.floor(value) then
    return string.format("%d", value)
  end
  return string.format("%.1f", value)
end

-- 6. Cleanup
local camera_opened = false

local function cleanup()
  if camera_opened then
    local ok, err = pcall(camera.close)
    if not ok then
      print("[air_quality_ocr] WARN: camera.close failed: " .. tostring(err))
    end
    camera_opened = false
  end
end

-- 7. Steps
local function capture_frame()
  local camera_paths, path_err = board_manager.get_camera_paths()
  if not camera_paths then
    error("get_camera_paths failed: " .. tostring(path_err))
  end

  local root = storage.get_root_dir()
  local dir_path = storage.join_path(root, FRAME_DIR)
  if not storage.exists(dir_path) then
    storage.mkdir(dir_path)
  end
  local save_path = storage.join_path(dir_path, FRAME_FILE)

  local open_opts = { format = { "JPEG", "RGBP", "YUYV" }, nearest = true }
  if ctx.width > 0 and ctx.height > 0 then
    open_opts.width = ctx.width
    open_opts.height = ctx.height
  end

  local opened, open_err = pcall(camera.open, camera_paths.dev_path, open_opts)
  if not opened then
    error(tostring(open_err))
  end
  camera_opened = true

  local info_ok, info_or_err = pcall(camera.info)
  if not info_ok then
    error(tostring(info_or_err))
  end

  print(string.format(
    "[air_quality_ocr] camera stream: %dx%d format=%s",
    info_or_err.width, info_or_err.height, tostring(info_or_err.pixel_format)
  ))

  camera.flush()

  -- Auto-exposure needs a few frames to settle; a warm-up frame of a bright
  -- LCD panel is usually blown out and unreadable.
  for _ = 1, ctx.skip_frames do
    local warmup <close> = camera.get_frame(ctx.timeout_ms)
  end

  local frame <close> = camera.get_frame(ctx.timeout_ms)
  image.save_file(save_path, frame)

  local saved_info, stat_err = storage.stat(save_path)
  if not saved_info then
    error("storage.stat failed after save: " .. tostring(stat_err))
  end

  print(string.format("[air_quality_ocr] captured: path=%s bytes=%d", save_path, saved_info.size))
  return save_path
end

local function ocr_frame(path)
  local ok, out, err = capability.call("inspect_image", {
    path = path,
    prompt = OCR_PROMPT,
  }, {
    source_cap = SOURCE_CAP,
    max_output_bytes = 8192,
  })

  if not ok then
    error("inspect_image failed: " .. tostring(err or out))
  end
  if type(out) ~= "string" or out == "" then
    error("inspect_image returned an empty response")
  end
  if string.sub(out, 1, 6) == "Error:" then
    error("inspect_image failed: " .. out)
  end

  return out
end

local function ha_post(cfg, entity_id, state, attributes)
  local url = string.format("%s/api/states/%s", cfg.base_url, entity_id)

  local ok, out, err = capability.call("http_request", {
    url = url,
    method = "POST",
    headers = {
      Authorization = "Bearer " .. cfg.token,
      ["Content-Type"] = "application/json",
    },
    body = json.encode({ state = state, attributes = attributes }),
    timeout_ms = cfg.timeout_ms,
    max_body_bytes = 2048,
  }, {
    source_cap = SOURCE_CAP,
    max_output_bytes = 4096,
  })

  -- Never log the payload or headers: they carry the Home Assistant token.
  if not ok then
    return false, string.format("%s -> %s", url, tostring(err or out))
  end

  local status = tonumber(string.match(tostring(out), "^HTTP%s+(%d+)"))
  if status == 200 or status == 201 then
    return true, status
  end

  return false, string.format("%s -> %s", url, tostring(out))
end

local function publish(cfg, readings)
  local published = 0
  local failures = {}

  -- Per-reading entities, so each value gets its own history in Home Assistant.
  for _, field in ipairs(FIELDS) do
    local value = readings.values[field.key]
    if value ~= nil then
      local attributes = {
        friendly_name = string.format("%s %s", cfg.friendly_name_prefix, field.label),
        state_class = "measurement",
        source = "camera_ocr",
      }
      if field.unit then
        attributes.unit_of_measurement = field.unit
      end
      if field.device_class then
        attributes.device_class = field.device_class
      end

      local entity_id = string.format("%s_%s", cfg.entity_prefix, field.suffix)
      local ok, detail = ha_post(cfg, entity_id, format_value(value), attributes)
      if ok then
        published = published + 1
      else
        failures[#failures + 1] = detail
      end
    end
  end

  -- Summary entity: AQI when the panel shows one, otherwise PM2.5, with every
  -- reading attached so a single entity carries the whole picture.
  local summary_state, summary_kind
  if readings.values.aqi then
    summary_state, summary_kind = format_value(readings.values.aqi), "aqi"
  elseif readings.values.pm25 then
    summary_state, summary_kind = format_value(readings.values.pm25), "pm25"
  end

  if summary_state then
    local attributes = {
      friendly_name = cfg.friendly_name_prefix,
      area = cfg.area,
      state_class = "measurement",
      source = "camera_ocr",
      summary_of = summary_kind,
      readings_found = readings.count,
    }
    if summary_kind == "aqi" then
      attributes.device_class = "aqi"
    else
      attributes.device_class = "pm25"
      attributes.unit_of_measurement = "ug/m3"
    end
    for _, field in ipairs(FIELDS) do
      local value = readings.values[field.key]
      if value ~= nil then
        attributes[field.key] = value
      end
    end

    local ok, detail = ha_post(cfg, cfg.entity_prefix, summary_state, attributes)
    if ok then
      published = published + 1
    else
      failures[#failures + 1] = detail
    end
  end

  return published, failures
end

-- 8. Run
local function run()
  local cfg
  if ctx.publish then
    cfg = load_config()
  end

  local frame_path = capture_frame()
  cleanup()

  local reply = ocr_frame(frame_path)
  local readings, parse_err = parse_readings(reply)
  if not readings then
    print("[air_quality_ocr] raw model reply: " .. reply)
    error(parse_err)
  end

  for _, note in ipairs(readings.rejected) do
    print("[air_quality_ocr] WARN: dropped implausible reading " .. note)
  end

  if readings.count == 0 then
    print("[air_quality_ocr] raw model reply: " .. reply)
    error("no readings could be read from the display; check framing, focus, and glare")
  end

  local parts = {}
  for _, field in ipairs(FIELDS) do
    local value = readings.values[field.key]
    if value ~= nil then
      parts[#parts + 1] = string.format("%s=%s%s", field.key, format_value(value), field.unit or "")
    end
  end
  print("[air_quality_ocr] readings: " .. table.concat(parts, " "))

  if not ctx.keep_frame then
    pcall(storage.remove, frame_path)
  end

  if not ctx.publish then
    print("[air_quality_ocr] publish=false, not sending to Home Assistant")
    return
  end

  local published, failures = publish(cfg, readings)
  print(string.format("[air_quality_ocr] published %d entities to %s", published, cfg.base_url))

  for _, failure in ipairs(failures) do
    print("[air_quality_ocr] ERROR: publish failed: " .. failure)
  end

  if published == 0 then
    error("every Home Assistant publish failed; check base_url, token, and that the host is in search_http_allowlist")
  end
end

-- 9. Epilogue
local ok, err = xpcall(run, debug.traceback)
cleanup()
if not ok then
  print("[air_quality_ocr] ERROR: " .. tostring(err))
  error(err)
end
