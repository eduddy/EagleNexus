-- Minimal stand-ins for the on-device Lua modules, enough to run the real
-- read_air_quality.lua end to end on the host.
local M = {}

-- ---------- tiny JSON ----------
local json = {}
local function skip_ws(s, i)
  while i <= #s and string.find(string.sub(s, i, i), "%s") do i = i + 1 end
  return i
end
local decode_value
local function decode_string(s, i)
  i = i + 1
  local out = {}
  while i <= #s do
    local c = string.sub(s, i, i)
    if c == '"' then return table.concat(out), i + 1 end
    if c == "\\" then
      local n = string.sub(s, i + 1, i + 1)
      local map = { n = "\n", t = "\t", r = "\r", b = "\b", f = "\f", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
      out[#out + 1] = map[n] or n
      i = i + 2
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  error("unterminated string")
end
decode_value = function(s, i)
  i = skip_ws(s, i)
  local c = string.sub(s, i, i)
  if c == "{" then
    local obj = {}
    i = skip_ws(s, i + 1)
    if string.sub(s, i, i) == "}" then return obj, i + 1 end
    while true do
      i = skip_ws(s, i)
      local k; k, i = decode_string(s, i)
      i = skip_ws(s, i)
      if string.sub(s, i, i) ~= ":" then error("expected :") end
      local v; v, i = decode_value(s, i + 1)
      obj[k] = v
      i = skip_ws(s, i)
      local d = string.sub(s, i, i)
      if d == "," then i = i + 1
      elseif d == "}" then return obj, i + 1
      else error("expected , or }") end
    end
  elseif c == "[" then
    local arr = {}
    i = skip_ws(s, i + 1)
    if string.sub(s, i, i) == "]" then return arr, i + 1 end
    while true do
      local v; v, i = decode_value(s, i)
      arr[#arr + 1] = v
      i = skip_ws(s, i)
      local d = string.sub(s, i, i)
      if d == "," then i = i + 1
      elseif d == "]" then return arr, i + 1
      else error("expected , or ]") end
    end
  elseif c == '"' then
    return decode_string(s, i)
  elseif string.sub(s, i, i + 3) == "true" then return true, i + 4
  elseif string.sub(s, i, i + 4) == "false" then return false, i + 5
  elseif string.sub(s, i, i + 3) == "null" then return nil, i + 4
  else
    local num = string.match(s, "^-?%d+%.?%d*[eE]?[-+]?%d*", i)
    if not num or num == "" then error("bad value at " .. i) end
    return tonumber(num), i + #num
  end
end
function json.decode(text)
  local v = decode_value(text, 1)
  return v
end
local function encode_value(v)
  local t = type(v)
  if t == "nil" then return "null" end
  if t == "boolean" then return tostring(v) end
  if t == "number" then
    if v == math.floor(v) then return string.format("%d", v) end
    return tostring(v)
  end
  if t == "string" then return '"' .. string.gsub(v, '[%c"\\]', function(c)
    local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\t"] = "\\t", ["\r"] = "\\r" }
    return map[c] or string.format("\\u%04x", string.byte(c))
  end) .. '"' end
  if t == "table" then
    if #v > 0 then
      local parts = {}
      for _, item in ipairs(v) do parts[#parts + 1] = encode_value(item) end
      return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do parts[#parts + 1] = encode_value(k) .. ":" .. encode_value(v[k]) end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  error("cannot encode " .. t)
end
function json.encode(v) return encode_value(v) end
M.json = json

-- ---------- storage ----------
M.files = {}
M.dirs = { ["/data"] = true }
local storage = {}
function storage.get_root_dir() return "/data" end
function storage.join_path(...)
  local parts = {}
  for _, p in ipairs({ ... }) do
    if p ~= nil and p ~= "" then parts[#parts + 1] = (string.gsub(p, "^/+", "")) end
  end
  return "/" .. table.concat(parts, "/")
end
function storage.exists(p) return M.files[p] ~= nil or M.dirs[p] == true end
function storage.mkdir(p) M.dirs[p] = true end
function storage.write_file(p, c) M.files[p] = c end
function storage.read_file(p) return M.files[p] end
function storage.remove(p) M.files[p] = nil end
function storage.stat(p)
  if M.files[p] then return { size = #M.files[p] } end
  return nil, "not found"
end
M.storage = storage

-- ---------- camera / image / board_manager ----------
M.camera_closed = 0
M.camera_opened = 0
local camera = {}
function camera.open() M.camera_opened = M.camera_opened + 1 end
function camera.info() return { width = 640, height = 480, pixel_format = "JPEG" } end
function camera.flush() end
function camera.get_frame()
  return setmetatable({}, { __close = function() end, __index = {
    info = function() return { width = 640, height = 480, pixel_format = "JPEG", timestamp_us = 1 } end,
    release = function() end,
  } })
end
function camera.close() M.camera_closed = M.camera_closed + 1 end
M.camera = camera

local image = {}
function image.save_file(path) M.files[path] = string.rep("\xff\xd8", 800) end
M.image = image

local board_manager = {}
function board_manager.get_camera_paths() return { dev_path = "/dev/video0" } end
M.board_manager = board_manager

-- ---------- capability ----------
M.ocr_reply = "{}"
M.http_status = 200
M.posts = {}
local capability = {}
function capability.call(name, payload)
  if name == "inspect_image" then
    M.last_inspect = payload
    return true, M.ocr_reply, nil
  end
  if name == "http_request" then
    M.posts[#M.posts + 1] = payload
    if M.http_status == "transport" then return false, nil, "connection refused" end
    return true, string.format("HTTP %d\n{\"entity_id\":\"x\"}", M.http_status), nil
  end
  error("unexpected capability " .. name)
end
M.capability = capability

-- ---------- require shim ----------
local real_require = require
function M.install(arg_schema_path)
  local modules = {
    storage = M.storage, camera = M.camera, image = M.image,
    board_manager = M.board_manager, capability = M.capability, json = M.json,
    arg_schema = dofile(arg_schema_path),
  }
  _G.require = function(n)
    if modules[n] then return modules[n] end
    return real_require(n)
  end
end
return M
