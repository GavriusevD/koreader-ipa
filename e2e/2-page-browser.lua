-- Исправление Page browser и Book map для KOReader на iOS (сборка 2026.03.73).
-- Положите файл в папку KOReader/patches и перезапустите приложение.
-- В следующей сборке всё это уже есть: тогда файл можно удалить.

if os.getenv("KO_IOS") ~= "1" then return end

local userpatch = require("userpatch")

-- 1. Запрос к статистике: SQLite не принимает строки в двойных кавычках.
userpatch.registerPatchPluginFunc("statistics", function(ReaderStatistics)
    local SQ3 = require("lua-ljsqlite3/init")
    local db_location = require("datastorage"):getSettingsDir() .. "/statistics.sqlite3"

    function ReaderStatistics:getCurrentBookReadPages()
        if not self:isEnabled() then return end
        self:insertDB()
        local sql_stmt = [[
            SELECT
              page,
              min(sum(duration), ?) AS durations,
              strftime('%s', 'now') - max(start_time) AS delay
            FROM page_stat
            WHERE id_book = ?
            GROUP BY page
            ORDER BY page;
        ]]
        local conn = SQ3.open(db_location)
        local stmt = conn:prepare(sql_stmt)
        local res, nb = stmt:reset():bind(self.settings.max_sec, self.id_curr_book):resultset("i")
        stmt:close()
        conn:close()
        local read_pages = {}
        local max_duration = 0
        for i=1, nb do
            local page, duration, delay = res[1][i], res[2][i], res[3][i]
            page = tonumber(page)
            duration = tonumber(duration)
            delay = tonumber(delay)
            read_pages[page] = {duration, delay}
            if duration > max_duration then
                max_duration = duration
            end
        end
        for page, info in pairs(read_pages) do
            -- Make the value a duration ratio (vs capped or max duration)
            read_pages[page][1] = info[1] / max_duration
        end
        return read_pages
    end
end)

-- 2. Миниатюры: на iOS они рисуются в самом приложении, поэтому после каждой
--    нужно вернуть настройки открытой книги.
local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Geom = require("ui/geometry")
local ReaderThumbnail = require("apps/reader/modules/readerthumbnail")
local RenderImage = require("ui/renderimage")
local TileCacheItem = require("document/tilecacheitem")
local ffiutil = require("ffi/util")
local logger = require("logger")
local Screen = Device.screen

if ReaderThumbnail._getPageImageAndRestore then return end -- уже исправлено

local can_fork = false

function ReaderThumbnail:startTileGeneration(request)
    local pid, parent_read_fd = ffiutil.runInSubProcess(function(pid, child_write_fd)
        -- Get page image as if drawn on the screen
        local bb, full_bb
        if can_fork then
            bb = self:_getPageImage(request.page)
        else
            bb, full_bb = self:_getPageImageAndRestore(request.page)
        end
        -- Scale it to fit in the requested size
        local scale_factor = math.min(request.width / bb:getWidth(), request.height / bb:getHeight())
        local target_w = math.floor(bb:getWidth() * scale_factor)
        local target_h = math.floor(bb:getHeight() * scale_factor)
        -- local time = require("ui/time")
        -- local start_time = time.now()
        local tile = TileCacheItem:new{
            bb = RenderImage:scaleBlitBuffer(bb, target_w, target_h, true),
            pageno = request.page,
        }
        tile.size = tonumber(tile.bb.stride) * tile.bb.h
        -- logger.info("tile size", tile.bb.w, tile.bb.h, "=>", tile.size)
        -- logger.info(string.format("  scaling took %.3f seconds, %d bpp", time.to_s(time.since(start_time)), tile.bb:getBpp()))
        -- bb:free() -- no need to spend time freeing, we're dying soon anyway!

        ffiutil.writeToFD(child_write_fd, self.codec.serialize(tile:totable()), true)
        if not can_fork then
            tile.bb:free()
            full_bb:free()
        end
    end, true) -- with_pipe = true
    if pid then
        -- Store these in the request object itself
        request.pid = pid
        request.parent_read_fd = parent_read_fd
        return true
    end
    logger.warn("PageBrowserWidget thumbnail start failure:", parent_read_fd)
    return false
end

-- Remembers the fields of a table, and returns a function that puts them back.
-- Rectangles are updated in place, so their numbers are remembered as well.
local function rememberFields(t)
    local fields, rects = {}, {}
    for k, v in pairs(t) do
        fields[k] = v
        if type(v) == "table" and rawget(v, "w") and rawget(v, "h") then
            rects[v] = { x = v.x, y = v.y, w = v.w, h = v.h }
        end
    end
    return function()
        for k in pairs(t) do
            if fields[k] == nil then
                t[k] = nil
            end
        end
        for k, v in pairs(fields) do
            t[k] = v
        end
        for rect, r in pairs(rects) do
            rect.x, rect.y, rect.w, rect.h = r.x, r.y, r.w, r.h
        end
    end
end

function ReaderThumbnail:_getPageImageAndRestore(page)
    local view, document, rolling = self.ui.view, self.ui.document, self.ui.rolling
    local restore_functions = {}
    for _, t in ipairs({
        self.ui, self.ui.highlight, rolling or self.ui.paging,
        document, document.configurable,
        view, view.state, view.highlight, view.dogear[1],
    }) do
        table.insert(restore_functions, rememberFields(t))
    end
    if rolling then
        -- Would move to another page. ReaderView will call the real one on its next painting.
        rolling.handlePartialRerendering = function() end
    end

    local ok, bb, full_bb = xpcall(function()
        return self:_getPageImage(page)
    end, debug.traceback)

    for _, restore in ipairs(restore_functions) do
        restore()
    end
    if rolling then
        -- crengine keeps its own state
        document:setGammaIndex(document.configurable.font_gamma)
        if view.view_mode == "page" then
            document:gotoXPointer(rolling.xpointer)
        else
            document:gotoPos(view.state.pos)
        end
        self.ui.pagemap:onPageUpdate(view.state.page)
    end
    if not ok then
        error(bb, 0)
    end
    return bb, full_bb
end

function ReaderThumbnail:_getPageImage(page)
    -- This is run in a subprocess: we can tweak all document settings
    -- to get an adequate image of the page.
    -- No need to worry about the final state of things: this subprocess
    -- will die just after drawing the page, and all will be forgotten,
    -- without impact on the parent process.
    -- (If we can't fork, _getPageImageAndRestore() needs to know about each
    -- of these tweaks, to be able to revert it.)

    -- Be sure to limit our impact on the disk-saved book state
    self.ui.saveSettings = function() end -- Be sure nothing is flushed
    self.ui.statistics = nil -- Don't update statistics for pages we visit

    -- By default, our target page size is the current screen size
    local target_w, target_h = Screen:getWidth(), Screen:getHeight()

    -- This was all mostly chosen by experimenting.
    -- Be sure to call the innermost methods enough to get what we want, and
    -- not upper event handlers that may trigger other unneeded events and stuff.
    -- Especially, be sure to not trigger any paint on the screen buffer, or
    -- any processing of input events.
    -- No need to worry about UIManager:scheduleIn() or :nextTick(), as
    -- we will die before the callback gets a chance to be run.

    -- Common to ReaderRolling and ReaderPaging
    self.ui.view.footer_visible = false -- We want no footer on page image
    if self.ui.view.highlight.lighten_factor < 0.3 then
        self.ui.view.highlight.lighten_factor = 0.3 -- make lighten highlight a bit darker
    end
    self.ui.highlight.select_mode = false -- Remove any select mode icon

    if self.ui.rolling then
        -- CRE documents: pages all have the aspect ratio of our screen (alt top status bar
        -- will be croped out after drawing), we will show them just as rendered.
        self.ui.rolling.rendering_state = nil -- Remove any partial rerendering icon
        if self.ui.view.view_mode == "scroll" and not can_fork then
            -- Getting out of scroll mode and back for each thumbnail would be slow:
            -- draw what the screen shows when scrolled to the top of this page
            self.ui.view.state.pos = self.ui.document:getPosFromXPointer(self.ui.document:getPageXPointer(page))
        elseif self.ui.view.view_mode == "scroll" then
            -- Get out of scroll mode, and be sure we'll be in one-page mode as that
            -- is what is shown in scroll mode (needs to do the following in that
            -- order to avoid rendering hash change)
            self.ui.rolling:onSetVisiblePages(1)
            self.ui.view:onSetViewMode("page")
        end
        if self.ui.document.configurable.font_gamma < 30 then  -- Increase font gamma (if not already increased),
            self.ui.document:setGammaIndex(30) -- as downscaling will make text grayer
        end
        self.ui.document:setImageScaling(false) -- No need for smooth scaling as all will be downscaled
        -- (We keep "nighmode_images" as it was set: we may get and cache a different bb whether nightmode is on or off)
        self.ui.view.state.page = page -- Be on requested page
        self.ui.document:gotoPage(page) -- Current xpointer needs to be updated for some of what follows
        self.ui.bookmark:onPageUpdate(page) -- Update dogear state for this page
        self.ui.pagemap:onPageUpdate(page) -- Update pagemap labels for this page
    end

    if self.ui.paging then
        -- With PDF/DJVU/Pics, we will show the native page (no reflow, no crop, no zoom
        -- to columns...). This makes thumbnail generation faster, and will allow the user
        -- to get an overview of the book native pages to better decide which option will
        -- be best to use for the book.
        -- We also want to get a thumbnail with the aspect ratio of the native page
        -- (so we don't get a native landscape page smallish and centered with blank above
        -- and below in a portrait thumbnail, if the screen is in portrait mode).

        self.ui.view.hinting = false -- Disable hinting
        self.ui.view.page_scroll = false -- Get out of scroll mode
        self.ui.view.flipping_visible = false -- No page flipping icon
        self.ui.document.configurable.text_wrap = false -- Get out of reflow mode
        self.ui.document.configurable.trim_page = 3 -- Page crop: none
        -- self.ui.document.configurable.trim_page = 1 -- Page crop: auto (very slower)
        self.ui.document.configurable.auto_straighten = 0 -- No auto straighten
        -- We can let dewatermark if the user has enabled it, it helps
        -- limiting annoying eInk refreshes of light gray areas
        -- self.ui.document.configurable.page_opt = 0 -- No dewatermark
        -- We won't touch the contrast (to try making text less gray), as it applies on
        -- images that could get too dark.

        -- Get native page dimensions, and update our target bb dimensions so it gets the
        -- same aspect ratio (we don't use native dimensions as is, as they may get huge)
        local dimen = self.ui.document:getPageDimensions(page, 1, 0)
        local scale_factor = math.min(target_w / dimen.w, target_h / dimen.h)
        target_w = math.floor(dimen.w * scale_factor)
        target_h = math.floor(dimen.h * scale_factor)
        dimen = Geom:new{ w=target_w, h=target_h }
        -- logger.info("getPageImage", page, dimen, "=>", target_w, target_h, scale_factor)

        -- This seems to do it all well:
        --   local Event = require("ui/event")
        --   self.ui:handleEvent(Event:new("SetDimensions", dimen))
        --   self.ui.view.dogear[1].dimen.w = dimen.w -- (hack... its code uses the Screen width)
        --   self.ui:handleEvent(Event:new("PageUpdate", page))
        --   self.ui:handleEvent(Event:new("SetZoomMode", "page"))

        -- Trying to do as little as needed, knowing the internals:
        self.ui.view:onSetDimensions(dimen)
        self.ui.view:onBBoxUpdate(nil) -- drop any bbox, draw native page
        self.ui.view.state.page = page
        self.ui.view.state.zoom = scale_factor
        self.ui.view.state.rotation = 0
        self.ui.view:recalculate()
        self.ui.view.dogear[1].dimen.w = dimen.w -- (hack... its code uses the Screen width)
        self.ui.bookmark:onPageUpdate(page) -- Update dogear state for this page
    end

    -- Draw the page on a new BB with the targeted size
    local bb = Blitbuffer.new(target_w, target_h, self.bb_type)
    self.ui.view:paintTo(bb, 0, 0)

    local full_bb = bb
    if self.ui.rolling then
        -- Crop out the top alt status bar if enabled
        local header_height = self.ui.document:getHeaderHeight()
        if header_height > 0 then
            bb = bb:viewport(0, header_height, bb.w, bb.h - header_height)
        end
    end

    return bb, full_bb
end
