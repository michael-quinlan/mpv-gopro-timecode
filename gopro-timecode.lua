-- gopro-timecode.lua
-- Displays the GoPro embedded time-of-day timecode on the mpv OSD.
-- Reads the starting timecode from the video metadata (tmcd track),
-- then adds the current playback position to show running wall-clock time.
--
-- Toggle display with Alt+t key.
-- Install: copy to ~/.config/mpv/scripts/

local mp = require 'mp'
local msg = require 'mp.msg'
local utils = require 'mp.utils'

-- State
local start_total_frames = nil  -- starting timecode as total frames since midnight
local start_fps = nil           -- fps from the timecode (30 for drop-frame 29.97)
local timecode_visible = false
local timecode_overlay = nil
local drop_frame = false

-- Parse timecode string like "12:00:33:01" or "12:00:33;01" (drop-frame)
-- Returns total frames since midnight, nominal fps, is_drop_frame, or nil on failure
local function parse_timecode(tc_str, fps)
    if tc_str == nil or tc_str == "" then return nil end

    -- Detect drop-frame (semicolon before frame count)
    local is_drop = tc_str:find(";") ~= nil

    -- Normalize separators
    local clean = tc_str:gsub("[;]", ":")
    local h, m, s, f = clean:match("(%d+):(%d+):(%d+):(%d+)")
    if not h then return nil, nil, false end

    h, m, s, f = tonumber(h), tonumber(m), tonumber(s), tonumber(f)

    -- Nominal fps for frame counting (30 for 29.97 drop-frame)
    local nominal_fps = math.floor(fps + 0.5)
    local total_frames = f + nominal_fps * (s + 60 * (m + 60 * h))
    return total_frames, nominal_fps, is_drop
end

-- Convert total frame count to HH:MM:SS;FF (drop-frame) or HH:MM:SS:FF (non-drop)
local function format_timecode(total_frames, nominal_fps, is_drop)
    total_frames = total_frames % (nominal_fps * 86400)  -- wrap at midnight
    local f = total_frames % nominal_fps
    local total_secs = math.floor(total_frames / nominal_fps)
    local s = total_secs % 60
    local m = math.floor(total_secs / 60) % 60
    local h = math.floor(total_secs / 3600)
    local sep = is_drop and ";" or ":"
    return string.format("%02d:%02d:%02d%s%02d", h, m, s, sep, f)
end

-- Simple HH:MM:SS for log messages
local function format_time_short(total_frames, nominal_fps)
    local total_secs = math.floor(total_frames / nominal_fps)
    local s = total_secs % 60
    local m = math.floor(total_secs / 60) % 60
    local h = math.floor(total_secs / 3600)
    return string.format("%02d:%02d:%02d", h, m, s)
end

-- Try to get timecode from mpv metadata
local function get_timecode_from_metadata()
    local tc = mp.get_property("metadata/by-key/timecode")
    if tc and tc ~= "" then
        msg.info("Got timecode from metadata: " .. tc)
        return tc
    end
    return nil
end

-- Fallback: use ffprobe to extract timecode
local function get_timecode_from_ffprobe(path)
    local res = utils.subprocess({
        args = {
            "ffprobe", "-v", "quiet",
            "-select_streams", "d:0",
            "-show_entries", "stream_tags=timecode",
            "-of", "csv=p=0",
            path
        },
        cancellable = false,
    })
    if res and res.stdout and #res.stdout > 0 then
        local tc = res.stdout:gsub("%s+$", "")
        if tc ~= "" then
            msg.info("Got timecode from ffprobe: " .. tc)
            return tc
        end
    end
    return nil
end

-- Update OSD overlay with current timecode
local function update_timecode(_, playback_time)
    if not timecode_visible or start_total_frames == nil then
        if timecode_overlay ~= nil then
            timecode_overlay:remove()
            timecode_overlay = nil
        end
        return
    end

    if timecode_overlay == nil then
        timecode_overlay = mp.create_osd_overlay("ass-events")
    end

    if playback_time == nil then
        playback_time = mp.get_property_number("playback-time") or 0
    end

    -- Convert playback time to frames and add to start
    local elapsed_frames = math.floor(playback_time * start_fps + 0.5)
    local current_frames = start_total_frames + elapsed_frames
    local time_str = format_timecode(current_frames, start_fps, drop_frame)

    -- ASS styling: top-right (\an9), bold, white with black outline, reasonable size
    timecode_overlay.data = "{\\an9}{\\fs28}{\\bord2}{\\b1}{\\c&HFFFFFF&}{\\3c&H000000&}" .. time_str
    timecode_overlay:update()
end

-- Toggle visibility
local function toggle_timecode()
    timecode_visible = not timecode_visible
    msg.info("Timecode display: " .. tostring(timecode_visible))
    update_timecode()
end

-- On file load, extract the starting timecode
mp.register_event("file-loaded", function()
    local path = mp.get_property("path")

    -- Try metadata first, then ffprobe
    local tc_str = get_timecode_from_metadata()
    if not tc_str then
        tc_str = get_timecode_from_ffprobe(path)
    end

    -- Get container fps for frame-accurate timecode
    local fps = mp.get_property_number("container-fps") or 29.97

    if tc_str then
        local total_frames, nominal_fps, is_drop = parse_timecode(tc_str, fps)
        if total_frames then
            start_total_frames = total_frames
            start_fps = nominal_fps
            drop_frame = is_drop
            timecode_visible = true
            msg.info("Starting timecode: " .. format_timecode(total_frames, nominal_fps, is_drop)
                     .. " @ " .. fps .. "fps"
                     .. (is_drop and " (drop-frame)" or ""))
        else
            msg.warn("Could not parse timecode: " .. tc_str)
            start_total_frames = nil
            timecode_visible = false
        end
    else
        msg.info("No timecode found in file")
        start_total_frames = nil
        timecode_visible = false
    end

    update_timecode()
end)

-- Clean up on file end
mp.register_event("end-file", function()
    if timecode_overlay then
        timecode_overlay:remove()
        timecode_overlay = nil
    end
    start_total_frames = nil
    timecode_visible = false
end)

-- Observe playback position to keep OSD updated
mp.observe_property("playback-time", "number", update_timecode)

-- Key binding (Alt+t to avoid conflict with mpv defaults: t=sub-pos, T=ontop)
mp.add_key_binding("Alt+t", "toggle-gopro-timecode", toggle_timecode)
