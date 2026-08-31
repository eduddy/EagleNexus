-- --------------------------------------------------------------
-- Store the Home Assistant connection used by read_air_quality.lua
-- and verify that the device can actually reach it.
--
-- The token is written to the config file and never printed back.
-- --------------------------------------------------------------

-- 1. Requires
local arg_schema = require("arg_schema")
local capability = require("capability")
local json = require("json")
local storage = require("storage")

-- 2. Constants
local SOURCE_CAP = "air_quality_ocr"
local CONFIG_DIR = "config"
local CONFIG_FILE = "air_quality_ocr.json"

local DEFAULT_ENTITY_PREFIX = "sensor.bedroom_air_quality"
local DEFAULT_FRIENDLY_NAME_PREFIX = "Bedroom Air Quality"
local DEFAULT_AREA = "Bedroom"
local DEFAULT_HTTP_TIMEOUT_MS = 15000

-- 3. Args
local raw_args = type(args) == "table" and args or {}

local ARG_SCHEMA = {
  timeout_ms = arg_schema.int({ default = DEFAULT_HTTP_TIMEOUT_MS, min = 1000 }),
  verify = arg_schema.bool({ default = true }),
}

local ctx = arg_schema.parse(raw_args, ARG_SCHEMA)

local function raw_string(key, default)
  local value = raw_args[key]
  if type(value) == "string" and value ~= "" then
    return value
  end
  return default
end

local function require_string(key)
  local value = raw_string(key, nil)
  if value == nil then
    error("args." .. key .. " is required")
  end
  return value
end

-- 4. Validation
local function trim_trailing_slash(url)
  while string.sub(url, -1) == "/" do
    url = string.sub(url, 1, -2)
  end
  return url
end

local function validate_base_url(url)
  if string.sub(url, 1, 7) ~= "http://" and string.sub(url, 1, 8) ~= "https://" then
    error("args.base_url must start with http:// or https://")
  end
  if string.find(url, "/api", 1, true) then
    error("args.base_url must be the Home Assistant root, without /api")
  end
  return trim_trailing_slash(url)
end

local function validate_entity_prefix(prefix)
  -- Home Assistant entity ids are "<domain>.<object_id>", lowercase.
  if not string.match(prefix, "^[a-z_]+%.[a-z0-9_]+$") then
    error("args.entity_prefix must look like sensor.bedroom_air_quality")
  end
  if string.sub(prefix, 1, 7) ~= "sensor." then
    error("args.entity_prefix must start with 'sensor.'")
  end
  return prefix
end

-- 5. Steps
local function config_path()
  return storage.join_path(storage.get_root_dir(), CONFIG_DIR, CONFIG_FILE)
end

local function write_config(cfg)
  local dir_path = storage.join_path(storage.get_root_dir(), CONFIG_DIR)
  if not storage.exists(dir_path) then
    storage.mkdir(dir_path)
  end

  local path = config_path()
  storage.write_file(path, json.encode(cfg))

  local info, stat_err = storage.stat(path)
  if not info then
    error("storage.stat failed after write: " .. tostring(stat_err))
  end

  return path
end

-- A GET of /api/ is the cheapest way to prove the URL, the token, and the
-- HTTP allowlist are all correct before a schedule starts depending on them.
local function verify_connection(cfg)
  local url = cfg.base_url .. "/api/"

  local ok, out, err = capability.call("http_request", {
    url = url,
    method = "GET",
    headers = {
      Authorization = "Bearer " .. cfg.token,
      ["Content-Type"] = "application/json",
    },
    timeout_ms = cfg.timeout_ms,
    max_body_bytes = 1024,
  }, {
    source_cap = SOURCE_CAP,
    max_output_bytes = 4096,
  })

  if not ok then
    return false, tostring(err or out)
  end

  local body = tostring(out)
  local status = tonumber(string.match(body, "^HTTP%s+(%d+)"))

  if status == 200 then
    return true, "Home Assistant API reachable"
  end
  if status == 401 then
    return false, "HTTP 401: the token was rejected; create a new long-lived access token"
  end
  if status == nil then
    return false, body
  end

  return false, string.format("HTTP %d from %s", status, url)
end

-- 6. Run
local function run()
  local cfg = {
    base_url = validate_base_url(require_string("base_url")),
    token = require_string("token"),
    entity_prefix = validate_entity_prefix(raw_string("entity_prefix", DEFAULT_ENTITY_PREFIX)),
    friendly_name_prefix = raw_string("friendly_name_prefix", DEFAULT_FRIENDLY_NAME_PREFIX),
    area = raw_string("area", DEFAULT_AREA),
    timeout_ms = ctx.timeout_ms,
  }

  local path = write_config(cfg)

  -- The token is deliberately absent from every line below.
  print(string.format("[air_quality_ocr] wrote config: %s", path))
  print(string.format("[air_quality_ocr] base_url=%s", cfg.base_url))
  print(string.format("[air_quality_ocr] entity_prefix=%s area=%s", cfg.entity_prefix, cfg.area))
  print(string.format("[air_quality_ocr] summary entity: %s", cfg.entity_prefix))

  if not ctx.verify then
    print("[air_quality_ocr] verify=false, skipped the connection check")
    return
  end

  local ok, detail = verify_connection(cfg)
  if ok then
    print("[air_quality_ocr] verify: " .. detail)
    return
  end

  print("[air_quality_ocr] verify FAILED: " .. detail)
  error(string.format(
    "config saved to %s but Home Assistant could not be reached. Confirm base_url, confirm the long-lived access token, and add the host to search_http_allowlist in device settings.",
    path
  ))
end

-- 7. Epilogue
local ok, err = xpcall(run, debug.traceback)
if not ok then
  print("[air_quality_ocr] ERROR: " .. tostring(err))
  error(err)
end
