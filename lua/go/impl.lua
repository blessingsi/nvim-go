local M = {}

local vim = vim
local output = require('go.output')
local util = require('go.util')

local function trim(str)
    if str == nil then
        return ''
    end

    return (str:gsub('^%s+', ''):gsub('%s+$', ''))
end

local function base_type_name(type_name)
    if not type_name or type_name == '' then
        return ''
    end

    local base = type_name:gsub('^%*', '')
    base = base:match('([^.]+)$') or base
    return base
end

local function receiver_var_name(type_name)
    local base = base_type_name(type_name)
    if base == '' then
        return 'r'
    end

    return string.lower(string.sub(base, 1, 1))
end

local function find_method_receiver(line)
    local recv = line:match('^func%s*%((.-)%)')
    if recv == nil then
        return nil
    end

    recv = trim(recv)
    local recv_type = recv:match('^[%w_]+%s+([%*%w_%.]+)$')
    if recv_type == nil then
        recv_type = recv:match('^([%*%w_%.]+)$')
    end

    return recv_type
end

local function infer_receiver_from_lines(type_name, lines)
    local saw_value = false

    for _, line in ipairs(lines) do
        local recv_type = find_method_receiver(line)
        if recv_type ~= nil and base_type_name(recv_type) == type_name then
            if vim.startswith(recv_type, '*') then
                return '*' .. type_name
            end
            saw_value = true
        end
    end

    if saw_value then
        return type_name
    end

    return '*' .. type_name
end

local function resolve_receiver(explicit_receiver, type_name, lines)
    if explicit_receiver ~= nil and explicit_receiver ~= '' then
        return explicit_receiver
    end

    return infer_receiver_from_lines(type_name, lines)
end

local function build_receiver_spec(receiver)
    return string.format('%s %s', receiver_var_name(receiver), receiver)
end

local function parse_args(args)
    if args == nil or #args == 0 then
        error('GoImpl requires an interface name')
    end
    if #args > 2 then
        error('GoImpl accepts at most interface and receiver')
    end

    return {
        interface = args[1],
        receiver = args[2],
    }
end

local function buffer_lines()
    return vim.api.nvim_buf_get_lines(0, 0, -1, false)
end

local function find_type_declaration(lines, type_name)
    local pattern = '^type%s+' .. vim.pesc(type_name) .. '%s+'

    for index, line in ipairs(lines) do
        if line:match(pattern) then
            return index
        end
    end

    return nil
end

local function find_enclosing_type(lines, cursor_line)
    for index = cursor_line, 1, -1 do
        local recv_type = find_method_receiver(lines[index])
        if recv_type ~= nil then
            return base_type_name(recv_type)
        end

        local type_name = lines[index]:match('^type%s+([%w_]+)%s+')
        if type_name ~= nil then
            return type_name
        end
    end

    for index = cursor_line + 1, #lines do
        local recv_type = find_method_receiver(lines[index])
        if recv_type ~= nil then
            return base_type_name(recv_type)
        end

        local type_name = lines[index]:match('^type%s+([%w_]+)%s+')
        if type_name ~= nil then
            return type_name
        end
    end

    return nil
end

local function type_block_end(lines, start_line)
    local line = lines[start_line]
    if line == nil then
        return nil
    end

    local opens = select(2, line:gsub('{', ''))
    local closes = select(2, line:gsub('}', ''))
    local balance = opens - closes
    if balance <= 0 then
        return start_line
    end

    for index = start_line + 1, #lines do
        opens = select(2, lines[index]:gsub('{', ''))
        closes = select(2, lines[index]:gsub('}', ''))
        balance = balance + opens - closes
        if balance <= 0 then
            return index
        end
    end

    return start_line
end

local function insertion_line(type_name, lines, cursor_line)
    if type_name ~= nil and type_name ~= '' then
        local type_line = find_type_declaration(lines, type_name)
        if type_line ~= nil then
            return type_block_end(lines, type_line)
        end
    end

    return cursor_line
end

local function split_output(stdout)
    if stdout == nil or stdout == '' then
        return {}
    end

    local lines = vim.split(stdout, '\n', { plain = true })
    if #lines > 0 and lines[#lines] == '' then
        table.remove(lines, #lines)
    end
    return lines
end

local function valid_go_buffer()
    local filetype = vim.bo.filetype
    return filetype == 'go'
end

local function run_impl(receiver, interface)
    local cwd = vim.fn.expand('%:p:h')
    if vim.system then
        local result = vim.system({
            'impl',
            build_receiver_spec(receiver),
            interface,
        }, {
            cwd = cwd,
            text = true,
        }):wait()

        return result.code, result.stdout or '', result.stderr or ''
    end

    local current_cwd = vim.fn.getcwd()
    local cmd = string.format(
        'impl %s %s 2>&1',
        vim.fn.shellescape(build_receiver_spec(receiver)),
        vim.fn.shellescape(interface)
    )

    vim.api.nvim_set_current_dir(cwd)
    local ok, data = pcall(vim.fn.systemlist, cmd)
    local code = vim.v.shell_error
    vim.api.nvim_set_current_dir(current_cwd)

    if not ok then
        return 1, '', tostring(data)
    end

    local output_lines = table.concat(data, '\n')
    if code == 0 then
        return 0, output_lines, ''
    end

    return code, '', output_lines
end

function M.impl(args)
    if not util.binary_exists('impl') then
        return
    end
    if not valid_go_buffer() then
        output.show_error('GoImpl', 'current buffer is not a Go file')
        return
    end

    local ok, parsed = pcall(parse_args, args)
    if not ok then
        output.show_error('GoImpl', parsed)
        return
    end

    local lines = buffer_lines()
    local cursor_line = vim.fn.line('.')
    local type_name

    if parsed.receiver ~= nil and parsed.receiver ~= '' then
        type_name = base_type_name(parsed.receiver)
    else
        type_name = find_enclosing_type(lines, cursor_line)
        if type_name == nil or type_name == '' then
            output.show_error('GoImpl', 'no Go type found near cursor')
            return
        end
    end

    local receiver = resolve_receiver(parsed.receiver, type_name, lines)
    local code, stdout, stderr = run_impl(receiver, parsed.interface)

    if code ~= 0 then
        local err = trim(stderr)
        if err == '' then
            err = string.format('impl exited with code %d', code)
        end
        output.show_error('GoImpl', err)
        return
    end

    local generated = split_output(stdout)
    if #generated == 0 then
        output.show_error('GoImpl', 'impl returned empty output')
        return
    end

    vim.fn.append(insertion_line(type_name, lines, cursor_line), generated)
    output.show_success('GoImpl', 'Success')
end

M._parse_args = parse_args
M._infer_receiver_from_lines = infer_receiver_from_lines
M._resolve_receiver = resolve_receiver
M._build_receiver_spec = build_receiver_spec
M._find_enclosing_type = find_enclosing_type
M._insertion_line = insertion_line

return M
