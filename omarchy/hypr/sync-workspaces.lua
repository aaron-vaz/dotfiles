-- Synced workspaces: switching to a workspace switches every monitor.
-- SUPER + 1..0 puts each monitor on its own slot N (Omarchy's per-monitor
-- blocks, so HDMI-A-1 gets 1-10 and DP-1 gets 11-20) and keeps keyboard focus
-- where it was. SUPER + SHIFT + N moves the window and follows it, then syncs
-- the others. SUPER + TAB, SUPER + SHIFT + TAB and the mouse wheel step the
-- focused monitor and the rest follow to the same slot. SUPER + SHIFT + ALT + N
-- (silent move) is left as Omarchy ships it.
local sync = {}
o.sync_workspaces = sync

-- The unwrapped focus, so syncing the other monitors does not call the wrapper below.
local base_focus = o.workspaces.focus

-- Same pattern as monitor-workspaces.lua: the keybindings menu replays a
-- function bind through `hyprctl dispatch '<expression>'`.
local function action(fn, expression)
  o.bind_expressions[fn] = expression
  return fn
end

-- Put the other monitors on `slot`, then the origin monitor, so keyboard focus
-- ends where it started.
local function sync_to_slot(slot, origin)
  local others = {}
  for _, monitor in ipairs(hl.get_monitors()) do
    if not monitor.is_mirror and monitor.name ~= origin.name then
      others[#others + 1] = monitor.name
    end
  end

  for _, name in ipairs(others) do
    base_focus(slot, name)()
  end
  base_focus(slot, origin.name)()
end

function sync.focus(slot)
  return action(function()
    local origin = hl.get_active_monitor()
    if not origin then
      return
    end

    sync_to_slot(slot, origin)
  end, "o.sync_workspaces.focus(" .. slot .. ")")
end

function sync.move_window(slot)
  return action(function()
    o.workspaces.move_window(slot)()

    local origin = hl.get_active_monitor()
    if not origin then
      return
    end

    sync_to_slot(slot, origin)
  end, "o.sync_workspaces.move_window(" .. slot .. ")")
end

-- A click on a workspace number in the bar calls o.workspaces.focus(slot, monitor),
-- so wrap it to sync every monitor. monitor-workspaces.lua resets o.workspaces on
-- every reload and this file loads after it, so the wrap is applied again each time.
function o.workspaces.focus(slot, monitor_name)
  return action(function()
    local origin = monitor_name and hl.get_monitor(monitor_name) or hl.get_active_monitor()
    if not origin then
      return
    end

    sync_to_slot(slot, origin)
  end, "o.workspaces.focus(" .. slot .. (monitor_name and (", " .. string.format("%q", monitor_name)) or "") .. ")")
end

-- `relative` is Hyprland's workspace selector, "m+1" or "m-1".
function sync.step(relative)
  return action(function()
    hl.dispatch(hl.dsp.focus({ workspace = relative }))

    local origin = hl.get_active_monitor()
    local active = origin and origin.active_workspace
    if not active or active.special or active.id < 1 then
      return
    end

    sync_to_slot((active.id - 1) % o.workspaces.slots + 1, origin)
  end, "o.sync_workspaces.step(\"" .. relative .. "\")")
end

for workspace = 1, 10 do
  local key = "code:" .. tostring(workspace + 9)
  o.rebind("SUPER + " .. key, "Switch all monitors to workspace " .. workspace, sync.focus(workspace))
  o.rebind("SUPER + SHIFT + " .. key, "Move window and switch all monitors to workspace " .. workspace, sync.move_window(workspace))
end

o.rebind("SUPER + TAB", "Next workspace on all monitors", sync.step("m+1"))
o.rebind("SUPER + SHIFT + TAB", "Previous workspace on all monitors", sync.step("m-1"))
o.rebind("SUPER + mouse_down", "Scroll all monitors to next workspace", sync.step("m+1"))
o.rebind("SUPER + mouse_up", "Scroll all monitors to previous workspace", sync.step("m-1"))
