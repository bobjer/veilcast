-- This script belongs only to the private VeilCast scene collection.
-- The Mac extension must finish activating before start_virtualcam is called.
local obs = obslua
local path = os.getenv("VEILCAST_COMMAND")
local requested = false

local function poll()
    local file = io.open(path, "r")
    if not file then return end
    local command = file:read("*l")
    file:close()
    if command == "start" and not requested then
        requested = true
        obs.obs_frontend_start_virtualcam()
    elseif command == "stop" then
        obs.timer_remove(poll)
        if obs.obs_frontend_virtualcam_active() then
            obs.obs_frontend_stop_virtualcam()
        end
    end
end

function script_load(settings)
    if path then obs.timer_add(poll, 200) end
end

function script_unload()
    obs.timer_remove(poll)
end
