--[[--
Chapters, as the book's table of contents gives them: where the reader is in
the current one, and what comes next.

@module yomu.chapters
]]

local Chapters = {}

local function cleanTitle(toc, title)
    if not title or title == "" then return nil end
    title = toc.cleanUpTocTitle and toc:cleanUpTocTitle(title) or title
    title = title:gsub("^%s+", ""):gsub("%s+$", "")
    return title ~= "" and title or nil
end

--[[--
The chapter a page is in:
{ index (its place in the table of contents; stable when the text is laid out
again), title, first_page, last_page, pages, pages_left (after this page),
is_last_page, next = { index, title, first_page, pages } or nil }.
Returns nil for a book without a table of contents.
]]
function Chapters.at(ui, pageno)
    local toc = ui and ui.toc
    local doc = ui and ui.document
    if not toc or not doc then return nil end
    local ok, result = pcall(function()
        toc:fillToc()
        if not toc.toc or #toc.toc == 0 then return nil end
        pageno = pageno or doc:getCurrentPage()
        local page_count = doc:getPageCount()
        local first = toc:isChapterStart(pageno) and pageno or toc:getPreviousChapter(pageno) or 1
        local next_first = toc:getNextChapter(pageno)
        local last = (next_first or (page_count + 1)) - 1
        local index = toc:getTocIndexByPage(first) or 0
        local item = toc.toc[index]
        local ch = {
            index = index,
            title = item and cleanTitle(toc, item.title) or nil,
            first_page = first, last_page = last,
            pages = last - first + 1,
            pages_left = last - pageno,
            is_last_page = pageno >= last,
            is_last_chapter = next_first == nil,
        }
        if next_first then
            local after = toc:getNextChapter(next_first)
            local nindex = toc:getTocIndexByPage(next_first) or 0
            local nitem = toc.toc[nindex]
            ch.next = {
                index = nindex,
                title = nitem and cleanTitle(toc, nitem.title) or nil,
                first_page = next_first,
                pages = (after or (page_count + 1)) - next_first,
            }
        end
        return ch
    end)
    if ok then return result end
    return nil
end

--- A stable name for the book: for the reading log.
function Chapters.bookId(ui)
    local settings = ui and ui.doc_settings
    local md5 = settings and settings:readSetting("partial_md5_checksum")
    if md5 and md5 ~= "" then return md5 end
    return ui and ui.document and ui.document.file or nil
end

function Chapters.bookTitle(ui)
    local props = ui and ui.doc_props
    return props and (props.display_title or props.title) or nil
end

return Chapters
