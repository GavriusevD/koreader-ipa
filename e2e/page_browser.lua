-- Открывает книгу, смотрит Page browser и Book map и проверяет, что сама книга
-- осталась как была: страница, масштаб, строка состояния, сохранение места.
-- run.sh подставляет @FILE@, @NAME@ и @MODE@.
local DataStorage = require("datastorage")
local Device = require("device")
local DocSettings = require("docsettings")
local Event = require("ui/event")
local UIManager = require("ui/uimanager")

local name, mode = "@NAME@", "@MODE@"
local file = DataStorage:getDataDir() .. "/@FILE@"

local function say(...)
    print("CI " .. name .. ": " .. string.format(...))
end
local function reader() return require("apps/reader/readerui").instance end
local function shot(step)
    Device.screen:shot(string.format("%s/ci-%s-%s.png", DataStorage:getDataDir(), name, step))
end
local function rect(g)
    return g and string.format("%d,%d %dx%d", g.x or 0, g.y or 0, g.w or 0, g.h or 0) or "-"
end

local function state()
    local r = reader()
    local v, c = r.view, r.document.configurable
    local t = {
        page = r:getCurrentPage(), view_page = v.state.page, view_pos = v.state.pos, zoom = v.state.zoom,
        rotation = v.state.rotation, offset = rect(v.state.offset), scroll = v.page_scroll, view_mode = v.view_mode,
        footer = v.footer_visible, hinting = v.hinting, flipping = v.flipping_visible, bbox = v.use_bbox,
        visible_area = rect(v.visible_area), page_area = rect(v.page_area), dimen = rect(v.dimen),
        dogear = v.dogear_visible, dogear_dimen = rect(v.dogear[1].dimen), lighten = v.highlight.lighten_factor,
        trim = c.trim_page, wrap = c.text_wrap, straighten = c.auto_straighten, visible_pages = c.visible_pages,
        statistics = r.statistics ~= nil, settings_are_saved = rawget(r, "saveSettings") == nil,
    }
    if r.paging then
        t.paging = rect(r.paging.visible_area) .. " / " .. rect(r.paging.page_area)
        if v.page_scroll then
            t.page_states = ""
            for _, s in ipairs(v.page_states) do
                t.page_states = t.page_states .. string.format("[%s %.3f %s]", s.page, s.zoom, rect(s.visible_area))
            end
        end
    else
        t.cre_page, t.cre_pos = r.document:getCurrentPage(), r.document:getCurrentPos()
        t.cre_xpointer, t.xpointer = r.document:getXPointer(), r.rolling.xpointer
        t.smooth, t.rendering = r.document._smooth_scaling, r.rolling.rendering_state
        t.partial = rawget(r.rolling, "handlePartialRerendering") == nil
        t.cre_mode = r.document._view_mode
    end
    return t
end

local co
local function wait(seconds)
    UIManager:scheduleIn(seconds, function()
        local ok, err = coroutine.resume(co)
        if not ok then
            say("FAILED %s", debug.traceback(co, err))
        end
    end)
    coroutine.yield()
end

co = coroutine.create(function()
    wait(3)
    require("apps/reader/readerui"):showReader(file)
    wait(6)
    local r = reader()
    if mode == "page" and r.paging then
        r:handleEvent(Event:new("SetScrollMode", false))
    elseif mode == "scroll" and r.rolling then
        r:handleEvent(Event:new("SetViewMode", "scroll"))
    end
    wait(1)
    -- статистика считает страницу прочитанной через пять секунд
    r:handleEvent(Event:new("GotoPage", 3))
    wait(6)
    r:handleEvent(Event:new("GotoPage", 2))
    wait(6)
    local before = state()
    shot("1-before")

    local browser = require("ui/widget/pagebrowserwidget"):new{ ui = r }
    UIManager:show(browser)
    local n = 0
    repeat
        wait(1)
        n = n + 1
    until n > 90 or (n > 2 and not r.thumbnail.req_in_progress and not next(r.thumbnail.thumbnails_requests))
    local pages_read = 0
    for _ in pairs(browser.read_pages or {}) do pages_read = pages_read + 1 end
    say("thumbnails: %d in %d s, pages read: %d", r.thumbnail.tile_cache.cache.used_slots(), n, pages_read)
    shot("2-browser")
    browser:onClose()
    wait(2)
    shot("3-after")
    local after, changed = state(), false
    for k, v in pairs(before) do
        if after[k] ~= v then
            changed = true
            say("CHANGED %s: %s -> %s", k, tostring(v), tostring(after[k]))
        end
    end
    for k, v in pairs(after) do
        if before[k] == nil then
            changed = true
            say("CHANGED %s: nil -> %s", k, tostring(v))
        end
    end
    if not changed then say("the book is as it was") end

    local map = require("ui/widget/bookmapwidget"):new{ ui = r }
    UIManager:show(map)
    wait(2)
    shot("4-map")
    map:onClose()
    wait(1)
    if r.statistics then
        for _, f in ipairs({ "onShowBookStats", "onShowReaderProgress", "onShowCalendarView", "onShowCalendarDayView", "onShowTimeRange" }) do
            local ok, err = pcall(r.statistics[f], r.statistics)
            if not ok then say("FAILED %s: %s", f, err) end
            wait(1)
            local top = UIManager:getTopmostVisibleWidget()
            if top and top ~= r and top.name ~= "ReaderUI" then UIManager:close(top) end
        end
    end

    r:handleEvent(Event:new("GotoViewRel", 1))
    wait(3)
    shot("5-next")
    local page = r:getCurrentPage()
    r:handleEvent(Event:new("GotoPage", page + 1))
    wait(2)
    page = r:getCurrentPage()
    local xpointer = r.rolling and r.rolling.xpointer
    r:onClose()
    r:showFileManager(file)
    local saved = DocSettings:open(file)
    local place = saved:readSetting(xpointer and "last_xpointer" or "last_page")
    say("closed on %s, saved place %s: %s", xpointer or page, tostring(place),
        place == (xpointer or page) and "OK" or "WRONG")
    say("done")
end)
UIManager:nextTick(function()
    local ok, err = coroutine.resume(co)
    if not ok then say("FAILED %s", debug.traceback(co, err)) end
end)
