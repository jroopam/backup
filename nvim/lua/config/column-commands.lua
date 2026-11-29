-- Whether the range came from the last visual selection (vs. e.g. :%Col)
local function from_visual(line1, line2)
    return vim.fn.visualmode() ~= "" and vim.fn.line("'<") == line1 and vim.fn.line("'>") == line2
end

-- Selected region as a list of { row, start_col, end_col } (0-based, end exclusive).
-- Falls back to whole lines when the range doesn't come from the last visual selection (e.g. :%Col).
local function get_segments(line1, line2)
    local mode      = vim.fn.visualmode()
    local start_pos = vim.fn.getpos("'<")
    local end_pos   = vim.fn.getpos("'>")

    if not from_visual(line1, line2) then
        mode      = "V"
        start_pos = { 0, line1, 1, 0 }
        end_pos   = { 0, line2, vim.v.maxcol, 0 }
    end

    local segments = {}
    for _, pos in ipairs(vim.fn.getregionpos(start_pos, end_pos, { type = mode })) do
        local row = pos[1][2] - 1
        local len = #vim.api.nvim_buf_get_lines(0, row, row + 1, true)[1]
        local start_col = math.min(pos[1][3] - 1, len)
        table.insert(segments, {
            row       = row,
            start_col = start_col,
            end_col   = math.max(math.min(pos[2][3], len), start_col),
        })
    end
    return segments, mode == "\22"
end

local function get_lines(segments, blockwise)
    if blockwise then
        return vim.tbl_map(function(s)
            return vim.api.nvim_buf_get_text(0, s.row, s.start_col, s.row, s.end_col, {})[1]
        end, segments)
    end
    local first, last = segments[1], segments[#segments]
    return vim.api.nvim_buf_get_text(0, first.row, first.start_col, last.row, last.end_col, {})
end

local function set_lines(segments, blockwise, lines)
    if blockwise then
        if #lines ~= #segments then
            vim.notify(("Block selection has %d lines but result has %d"):format(#segments, #lines), vim.log.levels.ERROR)
            return
        end
        for i, s in ipairs(segments) do
            vim.api.nvim_buf_set_text(0, s.row, s.start_col, s.row, s.end_col, { lines[i] })
        end
        return
    end
    local first, last = segments[1], segments[#segments]
    vim.api.nvim_buf_set_text(0, first.row, first.start_col, last.row, last.end_col, lines)
end

local function run_shell(cmd, lines)
    local replacement_text = vim.fn.system(cmd, table.concat(lines, "\n"))
    if vim.v.shell_error ~= 0 then
        vim.notify(replacement_text, vim.log.levels.ERROR)
        return
    end
    return vim.split(replacement_text:gsub("\n$", ""), "\n", { plain = true })
end

-- Runs an Ex command over a scratch buffer holding just the selected text
local function run_ex(cmd, lines)
    local buf = vim.api.nvim_create_buf(false, true)
    for _, opt in ipairs({ "expandtab", "shiftwidth", "tabstop", "softtabstop" }) do
        vim.bo[buf][opt] = vim.bo[opt]
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, true, lines)

    local ok, err
    vim.api.nvim_buf_call(buf, function()
        ok, err = pcall(vim.cmd, "%" .. cmd)
    end)
    local result = vim.api.nvim_buf_get_lines(buf, 0, -1, true)
    vim.api.nvim_buf_delete(buf, { force = true })

    if not ok then
        -- Keep just the Vim error (e.g. "E486: Pattern not found: x")
        vim.notify(tostring(err):match("E%d+:.*") or err, vim.log.levels.ERROR)
        return
    end
    return result
end

-- Searches only inside the range: \%V for a visual selection, line bounds otherwise.
-- The scope stays in the search register, so n/N keep searching inside it.
local function run_search(opts)
    local backward = opts.args:sub(1, 1) == "?"
    local scope = from_visual(opts.line1, opts.line2) and "\\%V"
        or ("\\%%>%dl\\%%<%dl"):format(opts.line1 - 1, opts.line2 + 1)
    local pattern = scope .. opts.args:sub(2)
    vim.notify(pattern)

    vim.fn.setreg("/", pattern)
    vim.fn.histadd("search", pattern)
    vim.v.searchforward = backward and 0 or 1
    vim.v.hlsearch = 1

    local view = vim.fn.winsaveview()
    if backward then
        vim.fn.cursor(opts.line2, vim.v.maxcol)
    else
        vim.fn.cursor(opts.line1, 1)
    end
    local row, col = unpack(vim.fn.searchpos(pattern, backward and "bcnW" or "cnW"))
    vim.fn.winrestview(view)

    if row == 0 then
        vim.notify("E486: Pattern not found: " .. opts.args:sub(2), vim.log.levels.ERROR)
        return
    end
    vim.api.nvim_buf_set_mark(0, "'", vim.fn.line("."), vim.fn.col(".") - 1, {})
    vim.api.nvim_win_set_cursor(0, { row, col - 1 })
end

-- :'<,'>Col! {shell cmd}  filter the selection through a shell command (like :!)
-- :'<,'>Col {ex cmd}      run an Ex command on the selection (e.g. s/a/b/g, sort, norm A;)
-- :'<,'>Col /{pattern}    search inside the selection (? searches backward)
vim.api.nvim_create_user_command("Col", function(opts)
    if not opts.bang and opts.args:match("^[/?]") then
        return run_search(opts)
    end
    local segments, blockwise = get_segments(opts.line1, opts.line2)
    local lines = get_lines(segments, blockwise)
    local result = (opts.bang and run_shell or run_ex)(opts.args, lines)
    if result then
        set_lines(segments, blockwise, result)
    end
end, {
    nargs = "+",
    range = true,
    bang = true,
})
