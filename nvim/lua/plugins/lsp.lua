-- Shorter, nicer names for some diagnostic sources.
local SPECIAL_SOURCES = {
    ["Lua Diagnostics."] = "lua",
    ["Lua Syntax Check."] = "lua",
}

local function setup_diagnostics()
    -- Diagnostic configuration.
    vim.diagnostic.config({
        virtual_text = {
            prefix = "",
            spacing = 2,
            format = function(diagnostic)
                local message = MiniIcons.get("lsp", vim.diagnostic.severity[diagnostic.severity])
                if diagnostic.source then
                    message = string.format("%s %s", message, SPECIAL_SOURCES[diagnostic.source] or diagnostic.source)
                end
                if diagnostic.code then
                    message = string.format("%s[%s]", message, diagnostic.code)
                end

                return message .. " "
            end,
        },
        float = {
            source = "if_many",
            -- Show severity icons as prefixes.
            prefix = function(diag)
                local level = vim.diagnostic.severity[diag.severity]
                local prefix = string.format(" %s ", MiniIcons.get("lsp", level))
                return prefix, "Diagnostic" .. level:gsub("^%l", string.upper)
            end,
        },
        -- Disable signs in the gutter.
        signs = false,
    })
end

local function setup_lsp_keymaps()
    -- `source` is an fzf-lua provider.
    local keymaps = {
        { keys = "gri", source = "lsp_implementations", desc = "Goto [I]mplementation" },
        { keys = "grr", source = "lsp_references", desc = "Goto [R]eferences" },
        { keys = "grt", source = "lsp_typedefs", desc = "Goto [T]ype Definition" },
        { keys = "grd", source = "lsp_definitions", desc = "Goto [D]efinition" },
        { keys = "grD", callback = vim.lsp.buf.declaration, desc = "Goto [D]eclaration" },
        { keys = "gO", source = "lsp_document_symbols", desc = "Document Symbols" },
        { keys = "gW", source = "lsp_live_workspace_symbols", desc = "Workspace Symbols" },
    }

    for _, mapping in ipairs(keymaps) do
        local callback = mapping.callback or function()
            require("fzf-lua")[mapping.source]()
        end

        vim.keymap.set("n", mapping.keys, callback, {
            desc = "LSP: " .. mapping.desc,
        })
    end
end

-- The grace period before closing
local IDLE_SHUTDOWN_MS = 60 * 1000

local function setup_idle_shutdown()
    vim.api.nvim_create_autocmd("LspDetach", {
        group = vim.api.nvim_create_augroup("LspIdleShutdown", { clear = true }),
        callback = function(ev)
            local client_id = ev.data.client_id

            -- The buffer is still listed in `attached_buffers` while LspDetach
            -- runs, so the check has to happen later regardless of the delay.
            vim.defer_fn(function()
                local client = vim.lsp.get_client_by_id(client_id)

                if not client or client:is_stopped() then
                    return
                end

                if next(client.attached_buffers) == nil then
                    -- `tsc` exits non-zero when asked to shut down, which Neovim
                    -- reports as a crashed client. Record the moment so noice can
                    -- drop that one warning without also hiding a real crash.
                    vim.g.lsp_idle_stopped_at = vim.uv.now()
                    client:stop()
                end
            end, IDLE_SHUTDOWN_MS)
        end,
    })
end

-- TypeScript 7 ships its native binary as @typescript/typescript-<os>-<arch>.
local function native_tsc_package()
    local uname = vim.uv.os_uname()
    local os = ({ Darwin = "darwin", Linux = "linux", Windows_NT = "win32" })[uname.sysname]
    local arch = ({ x86_64 = "x64", aarch64 = "arm64" })[uname.machine] or uname.machine
    return os and ("typescript-" .. os .. "-" .. arch) or nil
end

-- Prefer the project's own TypeScript over the global one, as projects may rely
-- on syntax the global version cannot parse yet. The native TypeScript 7 binary
-- is started directly rather than through `bin/tsc`, because projects may patch
-- that wrapper to inject compiler flags (js-clients adds `--runExternalCode`)
-- that the binary rejects in `--lsp` mode.
local function find_project_tsc(root_dir)
    -- Paths inside node_modules, in order of preference.
    local candidates = { "typescript/bin/tsc" }
    local native = native_tsc_package()
    if native then
        table.insert(candidates, 1, "@typescript/" .. native .. "/lib/tsc")
    end

    for dir in vim.fs.parents(vim.fs.joinpath(root_dir, "_")) do
        for _, candidate in ipairs(candidates) do
            local tsc = vim.fs.joinpath(dir, "node_modules", candidate)
            if vim.uv.fs_stat(tsc) then
                return tsc
            end
        end
    end

    return "tsc"
end

local function setup_servers()
    -- Captured before our own config is merged in, so the override below can
    -- chain to it (it forwards settings as initializationOptions and registers
    -- the `rust-analyzer.runSingle` code-lens command).
    local lspconfig_rust_before_init = vim.lsp.config.rust_analyzer.before_init

    local servers = {
        tsc = {
            cmd = function(dispatchers, config)
                local tsc = config.root_dir and find_project_tsc(config.root_dir) or "tsc"
                return vim.lsp.rpc.start({ tsc, "--lsp", "--stdio" }, dispatchers, { cwd = config.root_dir })
            end,
            filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact", "css", "scss" },
            root_dir = function(bufnr, on_dir)
                -- Content mappers type CSS modules, so stylesheets are attached too,
                -- but only .css/.pcss (.pcss has the scss filetype) inside TS projects.
                local ft = vim.bo[bufnr].filetype
                if ft == "css" or ft == "scss" then
                    local ext = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ":e")
                    if ext ~= "css" and ext ~= "pcss" then
                        return
                    end
                    if not vim.fs.root(bufnr, "tsconfig.json") then
                        return
                    end
                end

                local root = vim.fs.root(bufnr, ".git")
                    or vim.fs.root(bufnr, { "tsconfig.json", "jsconfig.json", "package.json" })
                if root then
                    on_dir(root)
                end
            end,
            -- Content mappers (tsconfig `contentMappers`) execute code from the
            -- project's node_modules and only start with this opt-in; it is the
            -- equivalent of VS Code's `js/ts.contentMappers.enabled`.
            init_options = { runExternalCode = true },
        },
        -- Only the overrides. cmd, root_dir (one server per lockfile/.git root),
        -- the workspace folder setup, handlers and the remaining settings come
        -- from nvim-lspconfig's lsp/eslint.lua.
        eslint = {
            filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact" },
            settings = {
                experimental = { useFlatConfig = true },
                format = true,
                run = "onSave",
                workingDirectory = { mode = "location" },
            },
        },
        gopls = {
            settings = {
                gopls = {
                    hints = {
                        assignVariableTypes = true,
                        compositeLiteralFields = true,
                        compositeLiteralTypes = true,
                        constantValues = true,
                        functionTypeParameters = true,
                        parameterNames = true,
                        rangeVariableTypes = true,
                    },
                },
            },
        },
        rust_analyzer = {
            before_init = function(init_params, config)
                -- rust-analyzer only ever looks for a Cargo.toml or a
                -- rust-project.json under the workspace root, and gives up with
                -- "failed to find any projects" on a .rs file that belongs to
                -- neither. Naming the file as a linked project is what makes it
                -- analyse a standalone script; linkedProjects takes a plain .rs
                -- path for exactly this case, and has to arrive as a setting
                -- rather than an init option to be picked up. Cargo cannot check
                -- a file outside a project, so that pass goes with it.
                if not config.root_dir then
                    local settings = config.settings["rust-analyzer"]
                    settings.linkedProjects = { vim.api.nvim_buf_get_name(0) }
                    settings.checkOnSave = false
                end

                if lspconfig_rust_before_init then
                    lspconfig_rust_before_init(init_params, config)
                end
            end,
            settings = {
                ["rust-analyzer"] = {
                    cargo = { allFeatures = true },
                    check = { command = "clippy" },
                    inlayHints = {
                        bindingModeHints = { enable = true },
                        closureReturnTypeHints = { enable = "always" },
                        lifetimeElisionHints = { enable = "always", useParameterNames = true },
                        parameterHints = { enable = true },
                        typeHints = { enable = true },
                    },
                    procMacro = { enable = true },
                },
            },
        },
        lua_ls = {
            -- Sets the "workspace" to the directory where any of these files is found.
            -- Files that share a root directory will reuse the LSP server connection.
            -- Nested lists indicate equal priority, see |vim.lsp.Config|.
            root_markers = { { ".luarc.json", ".luarc.jsonc" }, ".git" },
            -- Specific settings to send to the server. The schema is server-defined.
            -- Example: https://raw.githubusercontent.com/LuaLS/vscode-lua/master/setting/schema.json
            settings = {
                Lua = {
                    -- Using stylua for formatting.
                    format = { enable = false },
                    runtime = {
                        version = "LuaJIT",
                    },
                    -- No `library` here: lazydev adds VIMRUNTIME and luv only for
                    -- Neovim config/plugin workspaces, so other Lua projects don't
                    -- index the whole runtime.
                    workspace = {
                        checkThirdParty = false,
                    },
                },
            },
        },
        cssls = {
            -- .pcss has the scss filetype, but cssls's SCSS parser rejects
            -- PostCSS-only syntax such as `@media $mqPhone` (SCSS needs
            -- `#{$mqPhone}`), so drop its diagnostics for .pcss files while
            -- keeping completion/hover. Pull and push variants are both covered.
            handlers = {
                ["textDocument/diagnostic"] = function(err, result, ctx)
                    local uri = ctx.params and ctx.params.textDocument.uri or ""
                    if result and uri:match("%.pcss$") then
                        result.items = {}
                    end
                    return vim.lsp.diagnostic.on_diagnostic(err, result, ctx)
                end,
                ["textDocument/publishDiagnostics"] = function(err, result, ctx)
                    if result and result.uri:match("%.pcss$") then
                        result.diagnostics = {}
                    end
                    return vim.lsp.diagnostic.on_publish_diagnostics(err, result, ctx)
                end,
            },
        },
        jsonls = {
            settings = {
                json = {
                    validate = { enable = true },
                },
            },
            -- Defer the schema catalog lookup until jsonls is actually about to
            -- start (i.e. a json/jsonc buffer was opened), instead of building it
            -- unconditionally every time this file's config runs.
            before_init = function(params, config)
                config.settings.json.schemas = require("schemastore").json.schemas()

                -- js-clients formats its JSON with its own scripts (yarn validate-tsconfigs), in a layout
                -- jsonls would undo: no formatter there, the main checkout and its worktrees alike
                local root = config.root_dir
                if root and (root:find("/js%-clients$") or root:find("/js%-clients%.worktrees/")) then
                    params.initializationOptions =
                        vim.tbl_extend("force", params.initializationOptions or {}, { provideFormatter = false })
                end
            end,
        },
        tailwindcss = {
            root_dir = function(bufnr, on_dir)
                local root_files = {
                    "tailwind.config.js",
                    "tailwind.config.cjs",
                    "tailwind.config.mjs",
                    "tailwind.config.ts",
                }

                local fname = vim.api.nvim_buf_get_name(bufnr)
                root_files = require("lspconfig.util").insert_package_json(root_files, "tailwindcss", fname)

                local found = vim.fs.find(root_files, { path = fname, upward = true })[1]
                if found then
                    on_dir(vim.fs.dirname(found))
                end
            end,
        },
        templ = {},
        tombi = {},
        zls = {},
    }

    for name, config in pairs(servers) do
        vim.lsp.config(name, config)
        vim.lsp.enable(name)
    end
end

return {
    "neovim/nvim-lspconfig",
    event = { "BufReadPre", "BufNewFile" },
    dependencies = {
        { "b0o/schemastore.nvim", lazy = true },
    },
    config = function()
        setup_diagnostics()
        setup_lsp_keymaps()
        setup_idle_shutdown()
        setup_servers()
    end,
}
