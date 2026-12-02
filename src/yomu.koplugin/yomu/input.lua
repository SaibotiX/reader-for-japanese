--[[--
The two buttons.

A reading device gives Yomu two buttons (page forward and back, or the volume
keys), and on some devices not even long presses. So each button has two
gestures: a press, and a double press.

A button without a double-press action acts the moment it is pressed. A button
that has one cannot know, when it is pressed, whether a second press is about
to follow. It waits for the double-press time and then does what a press does;
or, when the second press comes in time, only what the double press does.

Nothing is ever done first and taken back. On e-ink a sentence mark that jumps
ahead and back again, or a card that flashes up and goes away, is worse than a
short wait. The fastest way to read on is therefore a button without a double
press (forward in the "Quick" layout).

@module yomu.input
]]

local UIManager = require("ui/uimanager")
local time = require("ui/time")

local Input = {}
Input.__index = Input

--[[--
@param o {
  window = seconds a second press may follow in,
  run = function(action) end                 -- do it
  drop = function(action) return bool end    -- when the other button is pressed while this press still
                                             -- waits: forget it (true) or do it first (false, the default)?
  settle = function() end                    -- called after a press has been dealt with
}
]]
function Input.new(o)
    return setmetatable({ window = o.window or 0.35, run = o.run, drop = o.drop, settle = o.settle }, Input)
end

local function finish(self)
    local p = self.pending
    if not p then return end
    self.pending = nil
    UIManager:unschedule(p.timer)
    self.run(p.short)
    if self.settle then self.settle() end
end

--- Do what is waiting now.
function Input:flush()
    finish(self)
end

--- Forget a waiting press without doing it.
function Input:cancel()
    local p = self.pending
    if p then
        UIManager:unschedule(p.timer)
        self.pending = nil
    end
end

--[[--
A button was pressed.
@param button any value naming the button
@param short the action of a press
@param double the action of a double press ("none" or nil: none)
]]
function Input:press(button, short, double)
    local now = time.now()
    local p = self.pending
    if p and p.button == button and time.to_s(now - p.time) <= self.window then
        -- the second press of a double press: only what the double press means
        self.pending = nil
        UIManager:unschedule(p.timer)
        self.run(p.double)
        if self.settle then self.settle() end
        return
    end
    if p and p.button ~= button and self.drop and self.drop(p.short) then
        -- it had not happened yet, and the reader is already asking for something else
        self:cancel()
    else
        finish(self)
    end
    if not double or double == "none" then
        self.run(short)
        if self.settle then self.settle() end
        return
    end
    -- it may be the first half of a double press: wait and see
    local pend = { button = button, time = now, short = short, double = double }
    pend.timer = function()
        if self.pending == pend then finish(self) end
    end
    self.pending = pend
    UIManager:scheduleIn(self.window, pend.timer)
end

return Input
