--[[--
Sentence translation that never makes the reader wait.

KOReader's translator (the service chosen under Search → Settings →
Translation settings) is asked in a separate process and its answer picked up
from the UI loop. Answers are remembered, in memory and on disk, so a sentence
read again — or fetched ahead while the network was on — is there at once, offline too.

@module yomu.translate
]]

local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local logger = require("logger")

local Translate = {
    cache = {},          -- text -> translation
    order = {},          -- texts, oldest first
    pending = {},        -- text -> callbacks
    failed = {},         -- text -> time of the last failure
    MEMORY = 400,
    TIMEOUT = 20,
    RETRY_AFTER = 30,
    store = nil,         -- { get = function(text, lang), put = function(text, lang, result) }: kept on disk
}

local function remember(self, text, result)
    if self.cache[text] == nil then
        self.order[#self.order + 1] = text
        if #self.order > self.MEMORY then
            self.cache[table.remove(self.order, 1)] = nil
        end
    end
    self.cache[text] = result
end

function Translate:targetLanguage()
    local ok, lang = pcall(function() return require("ui/translator"):getTargetLanguage() end)
    return ok and lang or "en"
end

--- The translation of a text if it is known already.
function Translate:get(text)
    local r = self.cache[text]
    if r then return r end
    if self.store then
        local ok, stored = pcall(self.store.get, text, self:targetLanguage())
        if ok and stored and stored ~= "" then
            remember(self, text, stored)
            return stored
        end
    end
    return nil
end

function Translate:isPending(text)
    return self.pending[text] ~= nil
end

--- Did the last try for this text fail a moment ago?
function Translate:hasFailed(text)
    local t = self.failed[text]
    return t ~= nil and os.time() - t < self.RETRY_AFTER
end

function Translate:isOnline()
    local ok, online = pcall(function() return require("ui/network/manager"):isOnline() end)
    return ok and online or false
end

--[[--
Translate a text in the background. callback(result or nil, error) is called
from the UI loop; at once if the translation is known already.
]]
function Translate:fetch(text, callback)
    local known = self:get(text)
    if known then
        if callback then callback(known) end
        return
    end
    if self.pending[text] then
        if callback then table.insert(self.pending[text], callback) end
        return
    end
    if not self:isOnline() then
        if callback then callback(nil, "offline") end
        return
    end
    local Translator = require("ui/translator")
    local target = self:targetLanguage()
    local callbacks = {}
    if callback then callbacks[1] = callback end
    self.pending[text] = callbacks

    local pid, fd = ffiutil.runInSubProcess(function(_, child_write_fd)
        local ok, res = pcall(Translator.translate, Translator, text, target, "ja")
        ffiutil.writeToFD(child_write_fd, (ok and type(res) == "string") and res or "", true)
    end, true)

    local function finish(result, err)
        local cbs = self.pending[text] or {}
        self.pending[text] = nil
        if result and result ~= "" then
            remember(self, text, result)
            self.failed[text] = nil
            if self.store then pcall(self.store.put, text, target, result) end
        else
            result, err = nil, err or "failed"
            self.failed[text] = os.time()
        end
        for _, cb in ipairs(cbs) do
            local ok, e = pcall(cb, result, err)
            if not ok then logger.warn("yomu: translation callback failed", e) end
        end
    end

    if not pid then
        finish(nil, "could not start")
        return
    end
    local started = os.time()
    -- collect the child once it has ended, so that it does not linger
    local function reap()
        local function collect()
            if not ffiutil.isSubProcessDone(pid) then UIManager:scheduleIn(1, collect) end
        end
        UIManager:scheduleIn(0.5, collect)
    end
    local poll
    poll = function()
        local done = ffiutil.isSubProcessDone(pid)
        local readable = fd and ffiutil.getNonBlockingReadSize(fd) ~= 0
        if done or readable then
            local out = fd and ffiutil.readAllFromFD(fd) or ""
            fd = nil
            if not done then reap() end
            finish(out)
        elseif os.time() - started > self.TIMEOUT then
            ffiutil.terminateSubProcess(pid)
            if fd then
                -- the pipe is closed when the child is gone
                local function drain()
                    if ffiutil.isSubProcessDone(pid) or ffiutil.getNonBlockingReadSize(fd) ~= 0 then
                        ffiutil.readAllFromFD(fd)
                        fd = nil
                    else
                        UIManager:scheduleIn(1, drain)
                    end
                end
                UIManager:scheduleIn(1, drain)
            end
            finish(nil, "timeout")
        else
            UIManager:scheduleIn(0.2, poll)
        end
    end
    UIManager:scheduleIn(0.2, poll)
end

return Translate
