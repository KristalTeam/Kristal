---@class Kristal
---@field Console Console
---@field DebugSystem DebugSystem
local Kristal = {}

if HOTSWAPPING then
    TableUtils.copyInto(Kristal, _G.Kristal)
else
    Kristal.Config = {}
    Kristal.Mods = require("src.engine.mods")
    Kristal.Overlay = require("src.engine.overlay")
    Kristal.Shaders = require("src.engine.shaders")
    Kristal.States = {
        ["Loading"] = require("src.engine.loadstate"),
        ["MainMenu"] = require("src.engine.menu.mainmenu"),
        ["Game"] = require("src.engine.game.game"),
        ["Editor"] = require("src.engine.editor.editor"),
        ["EditorTransition"] = require("src.engine.editor.editortransitionstate"),
        ["Testing"] = require("src.teststate"),
        ["Empty"] = {}
    }

    Kristal.EnteredStates = {}
    Kristal.CurrentState = nil
    Kristal.StateStack = {}

    Kristal.Loader = {
        in_channel = nil,
        out_channel = nil,
        thread = nil,

        next_key = 0,
        waiting = 0,
        end_funcs = {},

        message = ""
    }

    Kristal.HTTPS = {
        in_channel = nil,
        out_channel = nil,
        thread = nil,

        next_key = 0,
        waiting = 0,
        end_funcs = {}
    }

    Kristal.LoadedModScripts = {}
end

function Kristal.fetch(url, options)
    options = options or {}

    if not HTTPS_AVAILABLE then
        return false
    end

    Kristal.HTTPS.waiting = Kristal.HTTPS.waiting + 1

    if options.callback then
        Kristal.HTTPS.end_funcs[Kristal.HTTPS.next_key] = options.callback
    end

    options.headers = options.headers or {}
    options.headers["User-Agent"] = options.headers["User-Agent"] or ("Kristal/" .. tostring(Kristal.Version))

    Kristal.HTTPS.in_channel:push({
        url = url,
        key = Kristal.HTTPS.next_key,
        method = options.method or "get",
        headers = options.headers,
        data = options.data or nil
    })
    Kristal.HTTPS.next_key = Kristal.HTTPS.next_key + 1
    return true
end

function Kristal.verifySoundSystem()
    local source = love.audio.newSource("assets/music/none.ogg", "static")
    local success = source:play()
    if not success then
        Logging.warnNotify("Audio has been detected as unavailable, disabling sound for the rest of the session")
        SOUND_DISABLED = true
    end
end

function love.load(args)
    --[[
        Launch args:
            --wait: Pauses the load screen until a key is pressed
    ]]

    -- read args
    Kristal.Args = {}
    local last_arg
    for _, arg in ipairs(args or {}) do
        if arg:sub(1, 2) == "--" then
            last_arg = {}
            Kristal.Args[arg:sub(3)] = last_arg
        elseif last_arg then
            table.insert(last_arg, arg)
        end
    end

    if Kristal.Args["disable-stdout-buffer"] then
        io.stdout:setvbuf("no")
    end

    Logging.init(Kristal.Args["ansi-colors"])
    Logging.registerDefaultListeners()
    Logging.createSystemLogger()

    Debug.init()

    Hotswapper.init()

    -- load the version
    Kristal.Version = SemVer(love.filesystem.read("VERSION"))

    Logging.info("Kristal v" .. tostring(Kristal.Version))

    -- load the settings.json
    Kristal.Config = Kristal.loadConfig()

    -- load the keybinds
    Input.loadBinds()

    TextInput.init()

    -- Save the defaults so if we do setWindowTitle for a project we're able to revert it
    -- Unfortunate variable names
    Kristal.icon = love.window.getIcon()
    Kristal.game_default_name = love.window.getTitle()

    -- pixel scaling (the good one)
    -- the second nearest isn't needed, but the love2d extension marks the second argument as required for some reason
    love.graphics.setDefaultFilter("nearest", "nearest")

    -- set the window size
    local window_scale = Kristal.getWindowScale()

    if window_scale ~= 1 or Kristal.Config["fullscreen"] or Kristal.bordersEnabled() then
        Kristal.resetWindow()
    end

    -- toggle vsync
    love.window.setVSync(Kristal.Config["vSync"] and 1 or 0)

    -- register gamepad mapping DB
    love.joystick.loadGamepadMappings("gamecontrollerdb.txt")

    -- update framerate
    FRAMERATE = Kristal.Config["fps"]

    -- set master volume
    Kristal.setVolume(Kristal.Config["masterVolume"] or 0.6)

    -- hide mouse
    Kristal.hideCursor()

    Kristal.verifySoundSystem()

    -- make mouse sprite
    MOUSE_SPRITE = love.graphics.newImage((love.math.random(1000) <= 1) and "assets/sprites/kristal/starwalker.png" or
        "assets/sprites/kristal/mouse.png")

    -- setup structure
    love.filesystem.createDirectory("mods")
    love.filesystem.createDirectory("editor/plugins")
    love.filesystem.createDirectory("saves")

    -- default registry
    Registry.initialize()
    Registry.saveData()

    -- register collisions
    CollisionRegistry.refresh()

    -- Chapter defaults
    Kristal.ChapterConfigs = {}
    Kristal.ChapterConfigs[1] = JSON.decode(love.filesystem.read("configs/chapter1.json"))
    Kristal.ChapterConfigs[2] = JSON.decode(love.filesystem.read("configs/chapter2.json"))
    Kristal.ChapterConfigs[3] = JSON.decode(love.filesystem.read("configs/chapter3.json"))
    Kristal.ChapterConfigs[4] = JSON.decode(love.filesystem.read("configs/chapter4.json"))
    Kristal.ChapterConfigs[5] = JSON.decode(love.filesystem.read("configs/chapter5.json"))

    -- initialize overlay
    Kristal.Overlay:init()

    -- global stage
    Kristal.Stage = Stage()

    -- screen canvas
    SCREEN_CANVAS = love.graphics.newCanvas(SCREEN_WIDTH, SCREEN_HEIGHT)
    SCREEN_CANVAS:setFilter("nearest", "nearest")

    SCREENSHOT_DISPLAY = 1
    TAKING_SCREENSHOT = false

    -- start load thread
    Kristal.Loader.in_channel = love.thread.getChannel("load_in")
    Kristal.Loader.out_channel = love.thread.getChannel("load_out")

    Kristal.Loader.thread = love.thread.newThread("src/engine/loadthread.lua")
    Kristal.Loader.thread:start()

    -- start https thread
    Kristal.HTTPS.in_channel = love.thread.getChannel("https_in")
    Kristal.HTTPS.out_channel = love.thread.getChannel("https_out")

    if HTTPS_AVAILABLE then
        Kristal.HTTPS.thread = love.thread.newThread("src/engine/httpsthread.lua")
        Kristal.HTTPS.thread:start()
    end

    -- TARGET_MOD being already set -> project developer has
    -- a preference for auto mod start. We particularly wouldn't
    -- want the user to overwrite this since it can break some projects
    if not TARGET_MOD and Kristal.Args["auto-mod-start"] then
        AUTO_MOD_START = true
    end

    -- TARGET_MOD being already set -> is defined by the project developer
    -- and we wouldn't want the user to overwrite it
    if not TARGET_MOD and Kristal.Args["mod"] then
        TARGET_MOD = Kristal.Args["mod"][1]
    end

    -- load menu
    Kristal.setState("Loading")

    -- Initialize Discord RPC
    if DISCORD_RPC_AVAILABLE and Kristal.Config["discordRPC"] then
        DiscordRPC.initialize(DISCORD_RPC_ID, true)
        DiscordRPC.updatePresence(Kristal.getPresence())
    end
end

function love.quit()
    local state = Kristal.getState()
    local editor = state and state.editor_mode and state or nil
    if not editor and state == Kristal.States["EditorTransition"] then
        local source = state.source_state
        if source and source.editor_mode then
            editor = source
        end
    end
    if editor and editor.confirmUnsavedChanges
        and not editor:confirmUnsavedChanges({
            message = "Save your changes before closing Kristal?"
        }) then return true end
    if editor and editor.saveSession then
        pcall(function() editor:saveSession() end)
    end
    if DISCORD_RPC_AVAILABLE and Kristal.Config["discordRPC"] then
        DiscordRPC.shutdown()
    end

    Kristal.saveConfig()
    if Kristal.Loader.thread and Kristal.Loader.thread:isRunning() then
        Kristal.Loader.in_channel:push("stop")
    end
    if Kristal.HTTPS.thread and Kristal.HTTPS.thread:isRunning() then
        Kristal.HTTPS.in_channel:push("stop")
    end
end

function love.focus()
    local state = Kristal.getState()
    if state ~= nil and state.focus then
        state:focus()
    end
end

function love.draw()
    -- We need to draw the game to a canvas, so we can scale
    -- Also, to draw the borders later
    Draw.reset()

    Draw.pushCanvas(SCREEN_CANVAS)
    love.graphics.clear(0, 0, 0, 1)

    -- Draw the current state (or the editor's underlying game state)
    local state = Kristal.getState()
    if state ~= nil and state.editor_mode and state.drawGame then
        state:drawGame()
    elseif state ~= nil and state.draw then
        state:draw()
    end

    -- Draw the stage & overlay
    Kristal.Stage:draw()
    Kristal.Overlay:draw()

    Draw.popCanvas()

    -- Editor UI uses raw window coordinates and owns composition of the fixed
    -- game canvas. The normal border/scale path remains untouched otherwise.
    if state ~= nil and state.editor_mode and state.drawEditor then
        love.graphics.origin()
        Draw.reset()
        state:drawEditor(SCREEN_CANVAS)
        Draw._clearUnusedCanvases()

        if PERFORMANCE_TEST then
            Utils.popPerformance()
            Utils.printPerformance()
            PERFORMANCE_TEST_STAGE = nil
            PERFORMANCE_TEST = nil
        end
        TAKING_SCREENSHOT = false
        return
    end

    -- Draw borders if possible
    Kristal.drawBorders()

    -- Draw the game canvas
    love.graphics.translate(love.graphics.getWidth() / 2, love.graphics.getHeight() / 2)
    love.graphics.scale(Kristal.getGameScale())
    Draw.setColor(1, 1, 1, 1)
    Draw.draw(SCREEN_CANVAS, -SCREEN_WIDTH / 2, -SCREEN_HEIGHT / 2)

    Draw.reset()
    love.graphics.scale(Kristal.getGameScale())

    if (not Kristal.Config["systemCursor"]) and (Kristal.Config["alwaysShowCursor"] or MOUSE_VISIBLE) and love.window then
        if Input.usingGamepad() then
            Draw.setColor(0, 0, 0, 0.5)
            love.graphics.circle("fill", Input.gamepad_cursor_x, Input.gamepad_cursor_y, Input.gamepad_cursor_size)
            Draw.setColor(1, 1, 1, 1)
            love.graphics.circle("line", Input.gamepad_cursor_x, Input.gamepad_cursor_y, Input.gamepad_cursor_size)
        elseif MOUSE_SPRITE and love.window.hasMouseFocus() then
            Draw.draw(MOUSE_SPRITE, love.mouse.getX() / Kristal.getGameScale(),
                      love.mouse.getY() / Kristal.getGameScale())
        end
    end

    Draw._clearUnusedCanvases()

    local screenshot_size = MathUtils.lerp(20, 0, SCREENSHOT_DISPLAY)
    if screenshot_size > 0 and not TAKING_SCREENSHOT then
        local w = love.graphics.getWidth() / Kristal.getGameScale()
        local h = love.graphics.getHeight() / Kristal.getGameScale()
        love.graphics.rectangle("fill", 0, 0, screenshot_size, h)
        love.graphics.rectangle("fill", w - screenshot_size, 0, screenshot_size, h)
        love.graphics.rectangle("fill", 0, 0, w, screenshot_size)
        love.graphics.rectangle("fill", 0, h - screenshot_size, w, screenshot_size)
    end
    TAKING_SCREENSHOT = false
end

function Kristal.drawBorders()
    if Kristal.bordersEnabled() then
        Draw.setColor(1, 1, 1, 1)

        local border = Kristal.getBorder()

        local dynamic = Kristal.Config["borders"] == "dynamic"

        if dynamic and BORDER_FADING == "OUT" and BORDER_FADE_FROM then
            border = BORDER_FADE_FROM
        end

        if border then
            -- ugly hack for a ternary with falsy value in the middle
            local border_texture = (isClass(border) and {} or { Assets.getTexture("borders/" .. border) })[1]

            love.graphics.scale(Kristal.getGameScale())
            Draw.setColor(1, 1, 1, dynamic and BORDER_ALPHA or 1)
            love.graphics.push("all")
            local border_width, border_height = 1920 * BORDER_SCALE, 1080 * BORDER_SCALE
            love.graphics.translate(
                (love.graphics.getWidth() / Kristal.getGameScale() - border_width) / 2,
                (love.graphics.getHeight() / Kristal.getGameScale() - border_height) / 2
            )
            if border_texture then
                Draw.draw(border_texture, 0, 0, 0, BORDER_SCALE)
            end
            if dynamic then
                if isClass(border) then
                    border:draw()
                end
                Kristal.callEvent(KRISTAL_EVENT.onBorderDraw, border.id, border_texture)
            end
            love.graphics.pop()
            Draw.setColor(1, 1, 1, 1)
            Draw.reset()
        end

        LAST_BORDER = border
    end
end

function love.update(dt)
    BASE_DT = dt
    if FAST_FORWARD then
        CURRENT_SPEED_MULT = FAST_FORWARD_SPEED
        dt = dt * FAST_FORWARD_SPEED
    else
        CURRENT_SPEED_MULT = 1
    end
    DT = dt
    DTMULT = dt * 30
    RUNTIME = RUNTIME + dt

    local state = Kristal.getState()
    if state ~= nil and state.update then
        state:update()
    end

    if BORDER_FADING == "OUT" then
        BORDER_ALPHA = BORDER_ALPHA - (dt / BORDER_FADE_TIME)
        if BORDER_ALPHA <= 0 and BORDER_TRANSITIONING then
            BORDER_FADING = "IN"
            BORDER_FADE_FROM = nil
            BORDER_TRANSITIONING = false
        end
    elseif BORDER_FADING == "IN" then
        BORDER_ALPHA = BORDER_ALPHA + (dt / BORDER_FADE_TIME)
    end
    BORDER_ALPHA = MathUtils.clamp(BORDER_ALPHA, 0, 1)

    if MOUSE_VISIBLE then
        local cursor_speed = (16 * (dt * 30))
        local thumb_x, thumb_y = Input.getLeftThumbstick()
        Input.gamepad_cursor_x = Input.gamepad_cursor_x + thumb_x * cursor_speed
        Input.gamepad_cursor_y = Input.gamepad_cursor_y + thumb_y * cursor_speed
        Input.gamepad_cursor_x = MathUtils.clamp(
            Input.gamepad_cursor_x,
            0,
            love.graphics.getWidth() / Kristal.getGameScale()
        )
        Input.gamepad_cursor_y = MathUtils.clamp(
            Input.gamepad_cursor_y,
            0,
            love.graphics.getHeight() / Kristal.getGameScale()
        )
    end

    LibTimer.update()
    Music.update()
    Assets.update()
    TextInput.update()

    Kristal.Stage:update()

    SCREENSHOT_DISPLAY = MathUtils.approach(SCREENSHOT_DISPLAY, 1, 4 * dt)

    if Kristal.Loader.waiting > 0 then
        while Kristal.Loader.out_channel:getCount() > 0 do
            local msg = Kristal.Loader.out_channel:pop()
            if msg then
                if msg.status == "finished" then
                    Kristal.Loader.waiting = Kristal.Loader.waiting - 1

                    Kristal.Loader.message = ""

                    if Kristal.Loader.waiting == 0 then
                        Kristal.Overlay.setLoading(false)
                    end

                    Assets.loadData(msg.data.assets)
                    Kristal.Mods.loadData(msg.data.mods, msg.data.failed_mods)

                    if Kristal.Loader.end_funcs[msg.key] then
                        Kristal.Loader.end_funcs[msg.key]()
                        Kristal.Loader.end_funcs[msg.key] = nil
                    end
                elseif msg.status == "loading" then
                    Kristal.Loader.message = msg.path
                elseif msg.status == "warning" then
                    Logging.warnNotify(msg.message)
                end
            end
        end
    end

    if Kristal.HTTPS.waiting > 0 then
        local msg = Kristal.HTTPS.out_channel:pop()
        if msg then
            Kristal.HTTPS.waiting = Kristal.HTTPS.waiting - 1

            if Kristal.HTTPS.end_funcs[msg.key] then
                Kristal.HTTPS.end_funcs[msg.key](msg.response, msg.body, msg.headers)
                Kristal.HTTPS.end_funcs[msg.key] = nil
            end
        end
    end

    -- Update overlay last (after loader, which sometimes updates the overlay)
    Kristal.Overlay:update()
end

function love.textinput(key)
    local state = Kristal.getState()
    if state and state.owns_window_input and state.onTextInput then
        state:onTextInput(key)
        return
    end
    TextInput.onTextInput(key)
    Kristal.callEvent(KRISTAL_EVENT.onTextInput, key)
end

function love.mousepressed(win_x, win_y, button, istouch, presses)
    Input.active_gamepad = nil
    local state = Kristal.getState()
    if state and state.owns_window_input and state.onMousePressed then
        state:onMousePressed(win_x, win_y, button, istouch, presses)
        return
    end
    local x, y = Input.getMousePosition(win_x, win_y)
    if Kristal.DebugSystem then
        Kristal.DebugSystem:onMousePressed(x, y, button, istouch, presses)
    end
    Input.onMousePressed(x, y, button, istouch, presses)
    Kristal.callEvent(KRISTAL_EVENT.onMousePressed, x, y, button, istouch, presses)
end

function love.mousemoved(x, y, dx, dy, istouch)
    local state = Kristal.getState()
    if state and state.owns_window_input and state.onMouseMoved then
        state:onMouseMoved(x, y, dx, dy, istouch)
        return
    end
    -- Adjust to be inside of the screen
    x, y = Input.getMousePosition(x, y)
    dx, dy = Input.getMousePosition(dx, dy, true)
    Kristal.callEvent(KRISTAL_EVENT.onMouseMoved, x, y, dx, dy, istouch)
end

function love.mousereleased(x, y, button, istouch, presses)
    local state = Kristal.getState()
    if state and state.owns_window_input and state.onMouseReleased then
        state:onMouseReleased(x, y, button, istouch, presses)
        return
    end
    if Kristal.DebugSystem then
        Kristal.DebugSystem:onMouseReleased(x, y, button, istouch, presses)
    end
    Input.onMouseReleased(x, y, button, istouch, presses)
    Kristal.callEvent(KRISTAL_EVENT.onMouseReleased, x, y, button, istouch, presses)
end

function love.keypressed(key, scancode, is_repeat)
    if not is_repeat then
        Input.onKeyPressed(key, false)
    else
        TextInput.onKeyPressed(key)
    end
end

function love.keyreleased(key)
    Input.onKeyReleased(key)
end

--- Whether or not developer mode is enabled.
---@return boolean
function Kristal.isDevMode()
    if Mod ~= nil then
        -- We're in a project, so use the project's value... unless overridden
        return DEBUG_OVERRIDE or Mod.info.dev
    end

    -- We're not in a mod; use our global value
    return not RELEASE_MODE
end

--- Whether or not to show the "dev mode enabled" warning.
---@return boolean
function Kristal.shouldDisplayDevWarning()
    if Mod ~= nil then
        -- We're in a project

        if Mod.info.dev then
            -- Don't show it, the project allows developer mode
            return false
        end

        return DEBUG_OVERRIDE
    end

    -- We're not even in a project
    return false
end

function Kristal.onKeyPressed(key, is_repeat)
    local owning_state = Kristal.getState()
    if owning_state and owning_state.owns_window_input then
        if owning_state.onKeyPressed then owning_state:onKeyPressed(key, is_repeat) end
        return
    end
    if not TextInput.active and not (Input.gamepad_locked and Input.isGamepad(key)) then
        if not StringUtils.startsWith(key, "gamepad:") then
            Input.active_gamepad = nil
        end

        local state = Kristal.getState()
        if state and state.onKeyPressed and not OVERLAY_OPEN then
            state:onKeyPressed(key, is_repeat)
        end
    end

    if Input.shouldProcess(key) and not TextInput.active then
        if Input.ctrl() and Input.shift() and Input.alt() and key == "t" and not is_repeat then -- Panic button for binds
            Input.resetBinds()
            Input.saveBinds()
            Assets.playSound("impact")
            Logging.warnNotify("Input binds reset to defaults")
            return
        end

        if Mod ~= nil then
            if Input.ctrl() and Input.shift() and Input.alt() and key == "m" and not is_repeat then -- Enable developer mode for the current project
                if (not DEBUG_OVERRIDE) and (not Mod.info.dev) then
                    DEBUG_OVERRIDE = true
                    Assets.playSound("bump")
                    Assets.playSound("him_quick")

                    Logging.infoNotify("Developer mode enabled for this session")
                end
                return
            end
        end

        if Kristal.isDevMode() then
            if Input.is("debug_menu", key) then
                if Kristal.DebugSystem then
                    Input.clear("debug_menu")
                    if Kristal.DebugSystem:isMenuOpen() then
                        Assets.playSound("ui_move")
                        Kristal.DebugSystem:closeMenu()
                    else
                        Kristal.DebugSystem:openMenu()
                    end
                end
            elseif Input.is("console", key) then
                if Kristal.DebugSystem and Kristal.DebugSystem:isMenuOpen() then
                    Assets.playSound("ui_move")
                    Kristal.DebugSystem:closeMenu()
                elseif Kristal.Console then
                    if not Kristal.Console.is_open then
                        Input.clear("console")
                        Kristal.Console:open()
                    end
                end
            end
        end
    end

    if Kristal.DebugSystem then
        Kristal.DebugSystem:onKeyPressed(key, is_repeat)
    end

    local console_open = Kristal.Console and Kristal.Console.is_open

    if not is_repeat and Input.shouldProcess(key) then
        if not RELEASE_MODE and Input.is("editor", key) and Kristal.getState() == Game
            and Game.state == "OVERWORLD" and Game.world and Game.world.map then
            Input.clear("editor")
            Kristal.enterEditor({ map_id = Game.world.map.id, game_preview = true })
        elseif Kristal.isDevMode() then
            -- Developer hotkeys
            if key == "f2" or (Input.is("fast_forward", key) and not console_open) then
                FAST_FORWARD = not FAST_FORWARD
            elseif key == "f3" then
                love.system.openURL("https://kristal.cc/wiki")
            elseif key == "f6" then
                DEBUG_RENDER = not DEBUG_RENDER
            elseif key == "f8" then
                Hotswapper.LOGGER:infoNotify("Hotswapping files...\nNOTE: Might be unstable. If anything goes wrong, it's not our fault :P")
                Hotswapper.scan()
            elseif key == "r" and Input.ctrl() and (not console_open) then
                -- CTRL+R to reload
                if (not Kristal.isLoading()) and (Kristal.getState() ~= LoadingState) then
                    if Kristal.getModOption("hardReset") or Input.alt() and Input.shift() then
                        love.event.quit("restart")
                    else
                        if Mod then
                            if Input.alt() then
                                Kristal.quickReload("none")
                            elseif Input.shift() then
                                Kristal.quickReload("save")
                            else
                                Kristal.quickReload("temp")
                            end
                        else
                            Kristal.returnToMenu()
                        end
                    end
                end
            end
        end

        if key == "f4" or (key == "return" and Input.alt()) then
            Kristal.toggleFullscreen()
        elseif key == "f9" and Input.shift() then
            love.filesystem.createDirectory("screenshots")
            -- FIXME: the game might freeze when using love.system.openURL to open a file directory
            if (love.system.getOS() == "Windows") then
                os.execute('start /B \"\" \"' .. love.filesystem.getSaveDirectory() .. '/screenshots\"')
            else
                love.system.openURL("file://" .. love.filesystem.getSaveDirectory() .. "/screenshots")
            end
        elseif key == "f9" then
            love.filesystem.createDirectory("screenshots")
            love.graphics.captureScreenshot("screenshots/" .. os.time() .. "-" .. RUNTIME .. ".png")
            love.system.vibrate(0.1)
            Assets.playSound("camera_flash")
            SCREENSHOT_DISPLAY = 0
            TAKING_SCREENSHOT = true
        end
    end

    if not is_repeat then
        TextInput.onKeyPressed(key)
    end
end

function Kristal.onKeyReleased(key)
    local owning_state = Kristal.getState()
    if owning_state and owning_state.owns_window_input then
        if owning_state.onKeyReleased then owning_state:onKeyReleased(key) end
        return
    end
    if Kristal.DebugSystem then
        Kristal.DebugSystem:onKeyReleased(key)
    end
    if not TextInput.active and not OVERLAY_OPEN then
        local state = Kristal.getState()
        if state.onKeyReleased then
            state:onKeyReleased(key)
        end
    end
end

function Kristal.onWheelMoved(x, y)
    local owning_state = Kristal.getState()
    if owning_state and owning_state.owns_window_input then
        if owning_state.onWheelMoved then owning_state:onWheelMoved(x, y) end
        return
    end
    if Kristal.DebugSystem then
        Kristal.DebugSystem:onWheelMoved(x, y)
    end
    if not TextInput.active and not OVERLAY_OPEN then
        local state = Kristal.getState()
        if state.onWheelMoved then
            state:onWheelMoved(x, y)
        end
    end
end

local function error_printer(msg, layer)
    Logging.error((debug.traceback("Error: " .. tostring(msg), 1 + (layer or 1)):gsub("\n[^\n]+$", "")))
end

--- Kristal alternative to the default love.errorhandler. \
--- Called when an error occurs.
---@param  msg string|table     The error message.
---@param trace_level integer?
---@return function? handler The error handler, called every frame instead of the main loop.
function Kristal.errorHandler(msg, trace_level)
    if Mod then
        local status, err = pcall(function()
            Kristal.callEvent(KRISTAL_EVENT.cleanup)
        end)
        if not status then
            -- msg = err
        end
    end

    Draw.reset()

    local copy_color = { 1, 1, 1, 1 }
    local anim_index = 1
    local starwalker_error = (love.math.random(100) <= 5) -- 5% chance for starwalker
    local font = love.graphics.newFont("assets/fonts/main.ttf", 32, "mono")
    local smaller_font = love.graphics.newFont("assets/fonts/main.ttf", 16, "mono")

    local starwalker, starwalkertext, banana_anim

    if starwalker_error then
        starwalker = love.graphics.newImage("assets/sprites/kristal/starwalker.png")
        starwalkertext = love.graphics.newImage("assets/sprites/kristal/starwalkertext.png")
    else
        banana_anim = {
            love.graphics.newImage("assets/sprites/kristal/banana_1.png"),
            love.graphics.newImage("assets/sprites/kristal/banana_2.png"),
            love.graphics.newImage("assets/sprites/kristal/banana_3.png"),
            love.graphics.newImage("assets/sprites/kristal/banana_4.png"),
            love.graphics.newImage("assets/sprites/kristal/banana_5.png"),
            love.graphics.newImage("assets/sprites/kristal/banana_6.png"),
            love.graphics.newImage("assets/sprites/kristal/banana_7.png")
        }
    end

    local critical = false
    local trace = nil
    if type(msg) == "table" then
        if msg.critical then
            if msg.critical == "error in error handling" then
                critical = true
                msg = "critical error"
            else
                if msg.msg then
                    trace = msg.critical
                    msg = tostring(msg.msg)
                else
                    msg = msg.critical
                end
            end
        elseif msg.msg then
            local split = StringUtils.split(msg.msg, "\n")
            trace = table.concat(split, "\n", 2)
            msg = split[1]
        end
    end

    msg = tostring(msg or "nil")

    if trace_level == nil then trace_level = 2 end

    if not critical and not trace then
        error_printer(msg, trace_level)
    elseif trace then
        Logging.error("Error: " .. msg .. "\n" .. trace)
    end

    if not love.window or not love.graphics or not love.event then
        return
    end

    if not love.window.isOpen() then
        local width, height = SCREEN_WIDTH, SCREEN_HEIGHT
        if Kristal.Config and Kristal.Config["borders"] ~= "off" then
            width, height = BORDER_WIDTH * BORDER_SCALE, BORDER_HEIGHT * BORDER_SCALE
        end
        local success, status = pcall(love.window.setMode, width, SCREEN_HEIGHT * height)
        if not success or not status then
            return
        end
    end

    local state = Kristal.getState()
    local editor_error = state and state.editor_mode
    local window_scale = 1
    if not editor_error then
        if Kristal.Config and Kristal.Config["borders"] ~= "off" then
            window_scale = math.min(love.graphics.getWidth() / (BORDER_WIDTH * BORDER_SCALE),
                                    love.graphics.getHeight() / (BORDER_HEIGHT * BORDER_SCALE))
        else
            window_scale = math.min(love.graphics.getWidth() / SCREEN_WIDTH, love.graphics.getHeight() / SCREEN_HEIGHT)
        end
    end

    local window_width = love.graphics.getWidth() / window_scale
    local window_height = love.graphics.getHeight() / window_scale

    -- Reset state.
    if Input then Input.clear(nil, true) end
    if love.mouse then
        love.mouse.setVisible(true)
        love.mouse.setGrabbed(false)
        love.mouse.setRelativeMode(false)
        if love.mouse.isCursorSupported() then
            love.mouse.setCursor()
        end
    end
    if love.joystick then
        -- Stop all joystick vibrations.
        for i, v in ipairs(love.joystick.getJoysticks()) do
            v:setVibration()
        end
    end
    if love.audio then love.audio.stop() end

    Draw.reset()

    Draw.setColor(1, 1, 1, 1)

    local coroutine_crash
    if not trace then
        trace = ""
        if not critical then
            trace = debug.traceback("", trace_level)
        end
        if COROUTINE_TRACEBACK then
            trace = COROUTINE_TRACEBACK .. "\n" .. trace
            coroutine_crash = true
        end
    end

    COROUTINE_TRACEBACK = nil

    love.graphics.origin()

    local split = StringUtils.split(msg, ": ")

    local version_string = "Kristal v" .. tostring(Kristal.Version)
    local trimmed_commit = GitFinder:fetchTrimmedCommit()
    if trimmed_commit then
        version_string = version_string .. " (" .. trimmed_commit .. ")"
    end

    local mod_string = ""
    local lib_string = ""

    local w = 0
    local h = 18
    if Mod then
        mod_string = "Project: " .. Mod.info.id .. " " .. (Mod.info.version or "v?.?.?")
        if TableUtils.getKeyCount(Mod.libs) > 0 then
            lib_string = "Libraries:"
            for _, lib in Kristal.iterLibraries() do
                -- Very rare edge case where `lib` ends up being `nil`, we'll add an
                -- "Unknown Library" string here if this ever happens
                local line
                if not (lib and lib.info) then
                    line = "Unknown Library"
                else
                    line = (lib.info.id or "") .. " " .. (lib.info.version or "v?.?.?")
                end
                lib_string = lib_string .. "\n" .. line
                w = math.max(w, smaller_font:getWidth(line))
                h = h + 16
            end
        end
    end
    local show_libraries = false

    local function draw()
        local pos = 32
        local ypos = pos
        love.graphics.origin()
        love.graphics.clear(0, 0, 0, 1)
        love.graphics.scale(window_scale)

        Draw.setColor(1, 1, 1, 1)
        love.graphics.setFont(smaller_font)
        love.graphics.printf(version_string, -20, 10, window_width, "right")
        love.graphics.printf(mod_string, 20, 10, window_width)

        love.graphics.setFont(font)

        local warp = window_width - pos * 2
        if not critical then
            local header = string.format(
                "Error at %s - %s",
                ((#split - 1 > 0) and split[#split - 1] or "???"),
                split[#split]
            )

            local _, lines = font:getWrap(header, warp)
            love.graphics.printf(
                { "Error at ", { 0.6, 0.6, 0.6, 1 }, ((#split - 1 > 0) and split[#split - 1] or "???"), { 1, 1, 1, 1 },
                    " - " .. split[#split] }, pos,
                ypos,
                window_width - pos)
            ypos = ypos + (32 * #lines)
            love.graphics.setFont(font)

            local shown_coroutine = false
            for l in trace:gmatch("(.-)\n") do
                if not l:match("boot.lua") then
                    if l:match("stack traceback:") then
                        love.graphics.setFont(font)
                        if coroutine_crash and not shown_coroutine then
                            love.graphics.printf("Coroutine Traceback:", pos, ypos, warp)
                            shown_coroutine = true
                        elseif coroutine_crash then
                            love.graphics.printf("Main Traceback:", pos, ypos, warp)
                        else
                            love.graphics.printf("Traceback:", pos, ypos, warp)
                        end
                        ypos = ypos + 32
                    else
                        if ypos >= window_height - 40 - 32 then
                            love.graphics.printf("...", pos, ypos, warp)
                            break
                        end
                        love.graphics.setFont(smaller_font)
                        local _, e_lines = smaller_font:getWrap(l, warp)
                        love.graphics.printf(l, pos, ypos, warp)
                        ypos = ypos + 16 * #e_lines
                    end
                end
            end
        else
            love.graphics.printf(
                "Critical Error!\nTry replicating the bug, we might catch it next time...",
                pos,
                ypos,
                warp
            )

            love.graphics.setFont(font)
            love.graphics.printf("Known causes:", pos, ypos + 96, warp)

            love.graphics.setFont(smaller_font)
            love.graphics.printf("- Stack overflow (recursive loop?)", pos + 24, ypos + 96 + 32, warp)
        end

        if starwalker_error then
            Draw.draw(
                starwalkertext,
                window_width - starwalkertext:getWidth() - 20,
                window_height - starwalkertext:getHeight() - (starwalker:getHeight() * 2)
            )

            love.graphics.push()
            love.graphics.scale(2, 2)
            Draw.draw(
                starwalker,
                (window_width / 2) - starwalker:getWidth(),
                (window_height / 2) - starwalker:getHeight()
            )
            love.graphics.pop()
        else
            anim_index = anim_index + (DT * 4)
            if anim_index >= 8 then
                anim_index = 1
            end

            local banana = banana_anim[math.floor(anim_index)]

            love.graphics.push()
            love.graphics.scale(2, 2)
            Draw.draw(banana, (window_width / 2) - banana:getWidth(), (window_height / 2) - banana:getHeight())
            love.graphics.pop()
        end

        -- DT shouldnt exceed 30FPS
        DT = math.min(love.timer.getDelta(), 1 / 30)

        copy_color[1] = copy_color[1] + (DT * 2)
        copy_color[3] = copy_color[3] + (DT * 2)

        love.graphics.setFont(smaller_font)
        if Kristal.getModOption("hardReset") then
            Draw.setColor(1, 1, 1, 1)
            love.graphics.print("Press ESC to restart the game", 8, window_height - (critical and 20 or 40))
        else
            Draw.setColor(1, 1, 1, 1)
            love.graphics.print("Press ESC to return to menu", 8, window_height - (critical and 20 or 40))
        end
        if not critical then
            Draw.setColor(copy_color)
            love.graphics.print("Press CTRL+C to copy traceback to clipboard", 8, window_height - 20)
        end

        if show_libraries then
            Draw.setColor(0, 0, 0, 0.7)
            love.graphics.rectangle("fill", 20, 38, w + 4, h + 2)
            Draw.setColor(1, 1, 1, 1)
            love.graphics.printf(lib_string, 22, 40, window_width, "left")
        end

        love.graphics.present()
    end

    local function copyToClipboard()
        if not love.system then return end
        copy_color = { 0, 1, 0, 1 }
        love.system.setClipboardText(tostring(msg) ..
            "\n" .. trace .. "\n\n" .. version_string .. "\n" .. mod_string .. "\n" .. lib_string)
        draw()
    end

    return function()
        if love.graphics.isActive() and love.graphics.getCanvas() then
            love.graphics.setCanvas()
        end

        love.event.pump()

        for e, a, b, c in love.event.poll() do
            if e == "quit" then
                return 1
            elseif e == "keypressed" and a == "escape" then
                if Kristal.getModOption("hardReset") then
                    return "restart"
                else
                    return "reload"
                end
            elseif e == "keypressed" and a == "r" and love.keyboard.isDown("lctrl", "rctrl") and love.keyboard.isDown("lalt", "ralt") and love.keyboard.isDown("lshift", "rshift") then
                return "restart"
            elseif e == "keypressed" and a == "c" and love.keyboard.isDown("lctrl", "rctrl") and not critical then
                copyToClipboard()
            elseif e == "touchpressed" then
                local name = love.window.getTitle()
                if #name == 0 or name == "Untitled" then name = "Game" end
                local buttons = { "Yes", "No", enterbutton = 1, escapebutton = 2 }
                if love.system and not critical then
                    buttons[3] = "Copy to clipboard"
                end
                local errormessage = Kristal.getModOption("hardReset") and "Would you like to restart Kristal?" or
                    "Would you like to return to the Kristal menu?"
                local pressed = love.window.showMessageBox(name, errormessage, buttons)
                if pressed == 1 then
                    if Kristal.getModOption("hardReset") then
                        return "restart"
                    else
                        return "reload"
                    end
                elseif pressed == 3 then
                    copyToClipboard()
                end
            elseif e == "gamepadpressed" and b == "a" then
                if Kristal.getModOption("hardReset") then
                    return "restart"
                else
                    return "reload"
                end
            elseif e == "gamepadpressed" and b == "y" then
                copyToClipboard()
            end
        end

        if love.timer then
            DT = love.timer.step()
        end

        local x, y = love.mouse:getPosition()

        show_libraries = false
        if 20 < x and x < 20 + smaller_font:getWidth(mod_string) and 10 < y and y < 26 then
            show_libraries = true
        end

        draw()

        love.timer.sleep(0.01)
    end
end

--- Returns whether Kristal is currently loading something.
---@return boolean loading Whether Kristal is loading something or not.
function Kristal.isLoading()
    return Kristal.Loader.waiting > 0
end

--- Switches the Gamestate to the given one.
---@param state table|string The gamestate to switch to.
---| "Loading" # The loading state, before entering the main menu.
---| "Menu"    # The main menu state.
---| "Game"    # The game state, entered when loading a project.
---| "Testing" # The testing state, used in development.
---| "Empty"   # An empty state, which does nothing.
---@param ... any Arguments passed to the gamestate.
function Kristal.setState(state, ...)
    local previous = Kristal.getState()

    if previous ~= nil and previous.leave then
        previous:leave()
    end

    if type(state) == "string" then
        Kristal.CurrentState = Kristal.States[state]
    else
        Kristal.CurrentState = state
    end

    if not Kristal.EnteredStates[Kristal.CurrentState] and Kristal.CurrentState.init then
        Kristal.EnteredStates[Kristal.CurrentState] = true
        Kristal.CurrentState:init()
    end

    if Kristal.CurrentState.enter then
        Kristal.CurrentState:enter(previous, ...)
    end
end

--- Pushes a new Gamestate onto the stack.
---@param state table|string The gamestate to switch to.
---| "Loading" # The loading state, before entering the main menu.
---| "Menu"    # The main menu state.
---| "Game"    # The game state, entered when loading a project.
---| "Testing" # The testing state, used in development.
---| "Empty"   # An empty state, which does nothing.
---@param ... any Arguments passed to the gamestate.
function Kristal.pushState(state, ...)
    local previous = Kristal.getState()

    if previous ~= nil and previous.pause then
        previous:pause()
    end

    table.insert(Kristal.StateStack, previous)

    if type(state) == "string" then
        Kristal.CurrentState = Kristal.States[state]
    else
        Kristal.CurrentState = state
    end

    if not Kristal.EnteredStates[Kristal.CurrentState] and Kristal.CurrentState.init then
        Kristal.EnteredStates[Kristal.CurrentState] = true
        Kristal.CurrentState:init()
    end

    if Kristal.CurrentState.enter then
        Kristal.CurrentState:enter(previous, ...)
    end
end

--- Pops the current Gamestate off the stack, returning to the previous one.
function Kristal.popState()
    local previous = Kristal.getState()

    if previous ~= nil and previous.leave then
        previous:leave()
    end

    Kristal.CurrentState = table.remove(Kristal.StateStack, #Kristal.StateStack)

    if Kristal.CurrentState == nil then
        error("Attempt to pop state with empty stack!")
    end

    if Kristal.CurrentState.resume then
        Kristal.CurrentState:resume()
    end
end

---@return table state The current Gamestate.
function Kristal.getState()
    return Kristal.CurrentState
end

--- Opens editor mode around the currently loaded game context.
---@param options? {project_id?: string, map_id?: string, restore_active_document?: boolean, game_preview?: boolean}
---@return boolean success
function Kristal.enterEditor(options)
    if RELEASE_MODE then return false end
    if Kristal.getState() == Kristal.States["Editor"]
        or Kristal.getState() == Kristal.States["EditorTransition"] then return true end
    if Kristal.getState() ~= Game or not Mod then return false end
    options = options or {}
    options.project_id = options.project_id or Mod.info.id
    options.map_id = options.map_id or (Game.world and Game.world.map and Game.world.map.id)
    if options.transition == false then
        Kristal.pushState("Editor", options)
    else
        Kristal.pushState("EditorTransition", "enter", options)
    end
    return true
end

--- Closes editor mode and restores its underlying game context.
---@return boolean success
function Kristal.exitEditor()
    if Kristal.getState() ~= Kristal.States["Editor"] then return false end
    return Kristal.States["Editor"]:beginExitTransition()
end

--- Loads a project through the normal registry path and opens it in editor mode.
---@param id string
---@return boolean success
function Kristal.loadModIntoEditor(id)
    if RELEASE_MODE then return false end
    return Kristal.loadMod(id, nil, nil, function()
        if Kristal.preInitMod(id) then
            Kristal.setDesiredWindowTitleAndIcon()
            Kristal.setState("Game")
            Kristal.resetDevMode()
            Kristal.enterEditor({
                project_id = id,
                transition = false,
                restore_active_document = true,
                game_preview = false,
                return_to_menu = true
            })
        end
    end)
end

--- Unloads the active project and opens another project directly in editor mode.
---@param id string
---@return boolean success
function Kristal.switchEditorProject(id)
    if RELEASE_MODE or Kristal.isLoading() or type(id) ~= "string"
        or id == "" or not Kristal.Mods.getMod(id) then return false end

    Kristal.setState("Empty")
    Kristal.clearModState()
    Kristal.loadAssets("", "mods", "", function()
        if not Kristal.loadModIntoEditor(id) then
            Logging.error("Failed to switch editor project to '" .. id .. "'")
            Kristal.setDesiredWindowTitleAndIcon()
            Kristal.setState(MainMenu)
        end
    end)
    Kristal.DebugSystem:refresh()
    if not Kristal.Console.is_open then TextInput.endInput() end
    return true
end

---@return number runtime The current runtime (`RUNTIME`), affected by timescale / fast-forward.
function Kristal.getTime()
    return RUNTIME
end

--- Helper function to set the current RPC information, and update the presence if enabled.
---@param presence table The presence information to set.
function Kristal.setPresence(presence)
    DISCORD_RPC_PRESENCE = presence or {}
    if DISCORD_RPC_AVAILABLE and Kristal.Config["discordRPC"] then
        DiscordRPC.updatePresence(presence)
    end
end

---@return table presence Get the current presence information.
function Kristal.getPresence()
    return DISCORD_RPC_PRESENCE
end

--- Sets the master volume to the given value and saves it to the config.
---@param volume number The volume to set.
function Kristal.setVolume(volume)
    Kristal.Config["masterVolume"] = MathUtils.clamp(volume, 0, 1)
    love.audio.setVolume(volume)
end

--- Called internally to make sure the correct cursor is displayed.
function Kristal.updateCursor()
    if MOUSE_VISIBLE then
        Kristal.showCursor()
    elseif not MOUSE_VISIBLE then
        Kristal.hideCursor()
    end

    if not Kristal.Config["systemCursor"] then
        love.mouse.setVisible(false)
    else
        if Kristal.Config["alwaysShowCursor"] then love.mouse.setVisible(true) end
    end
end

--- Hides the mouse cursor.
function Kristal.hideCursor()
    if (not Kristal.Config["systemCursor"]) then
        love.mouse.setVisible(false)
    end
    if (Kristal.Config["systemCursor"]) and not Kristal.Config["alwaysShowCursor"] then
        love.mouse.setVisible(false)
    end

    MOUSE_VISIBLE = false
end

--- Shows the mouse cursor.
function Kristal.showCursor()
    if Kristal.Config["systemCursor"] then
        love.mouse.setVisible(true)
    end
    MOUSE_VISIBLE = true
end

--- Returns the current master volume from the config.
---@return number volume The current master volume.
function Kristal.getVolume()
    return Kristal.Config["masterVolume"]
end

function Kristal.resetDevMode()
    DEBUG_OVERRIDE = false

    FAST_FORWARD = false
    DEBUG_RENDER = false
    NOCLIP = false
    INVINCIBILITY = false
end

--- Clears all state expected to be changed by projects. \
--- Called internally when exiting or reloading a project.
function Kristal.clearModState()
    -- Clear disruptive active globals
    Object._clearCache()
    Draw._clearStacks()

    MOD_LOADING = false

    Kristal.LoadedModScripts = {}

    -- End the current project
    Kristal.callEvent(KRISTAL_EVENT.unload)
    Kristal.callEvent(KRISTAL_EVENT.cleanup)
    Mod = nil

    Kristal.resetDevMode()
    Debug.reset()

    -- Close the console or debug menu if open
    -- (We don't care much if someone "smuggles" them out of the Game state, but we'll try to close them if we can)
    if Kristal.DebugSystem ~= nil then
        Kristal.DebugSystem:closeMenu()

        if Kristal.DebugSystem.context ~= nil then
            Kristal.DebugSystem.context:close()
        end

        if Kristal.DebugSystem.window ~= nil then
            Kristal.DebugSystem.window:close()
        end
    end

    if Kristal.Console then
        Kristal.Console:close()
    end

    Kristal.Mods.clear()
    Kristal.clearModHooks()
    Kristal.clearModSubclasses()

    -- Stop sounds and music
    love.audio.stop()
    Music.clear()

    -- Reset global variables
    Registry.restoreOverridenGlobals()

    package.loaded["src.engine.vars"] = nil
    require("src.engine.vars")
    -- Reset Game state
    package.loaded["src.engine.game.game"] = nil
    Kristal.States["Game"] = require("src.engine.game.game")
    Game = Kristal.States["Game"]
    Game.chapter = 2

    Kristal.setDesiredWindowTitleAndIcon()

    -- Restore assets and registry
    Assets.restoreData()
    Registry.restoreData()

    -- Refresh the collision registry
    CollisionRegistry.refresh()

    -- force garbage collection
    collectgarbage("collect")
end

--- Exits the current project and returns to the Kristal menu.
function Kristal.returnToMenu()
    local state = Kristal.getState()
    if state and state.closeGamePreviewFromGameMenu
        and state:closeGamePreviewFromGameMenu() then return end

    -- Go to empty state
    Kristal.setState("Empty")

    -- Clear the project
    Kristal.clearModState()

    -- Quit the game if the menu is disabled
    if AUTO_MOD_START and TARGET_MOD then
        love.event.quit(0)
        return
    end

    -- Reload projects and return to memu
    Kristal.loadAssets("", "mods", "", function()
        Kristal.setDesiredWindowTitleAndIcon()
        Kristal.setState(MainMenu)
    end)

    Kristal.DebugSystem:refresh()

    -- End input if it's open
    if not Kristal.Console.is_open then
        TextInput.endInput()
    end
end

--- Reloads the current project.
---@param mode string The mode to reload the project in.
---| "temp" # Creates a temp-save and reloads the project from there.
---| "save" # Reloads the project from the last save.
---| "none" # Fully reloads the project from the start of the game.
function Kristal.quickReload(mode)
    if Kristal.isLoading() then
        error("Attempt to reload while loading")
    end

    local dev_debug_override = DEBUG_OVERRIDE
    local dev_fast_forward = FAST_FORWARD
    local dev_debug_render = DEBUG_RENDER
    local dev_noclip = NOCLIP
    local dev_invincibility = INVINCIBILITY

    -- Temporarily save game variables
    local save, save_id, encounter, shop
    if mode == "temp" then
        save = Game:save()
        save_id = Game.save_id
        encounter = Game.battle and Game.battle.encounter and Game.battle.encounter.id
        shop = Game.shop and Game.shop.id
    elseif mode == "save" then
        save_id = Game.save_id
    end

    -- Temporarily save the current project id
    local mod_id = Mod.info.id

    -- Go to empty state
    Kristal.setState("Empty")

    -- Clear the project
    Kristal.clearModState()

    -- Refresh the debug menu since we're changing states
    if Kristal.DebugSystem then
        Kristal.DebugSystem:refresh()
    end

    -- Reload projects
    Kristal.loadAssets("", "mods", "", function()
        Kristal.setDesiredWindowTitleAndIcon()
        -- Reload the current project directly
        if mode ~= "save" then
            Kristal.loadMod(mod_id, nil, nil, function()
                -- Pre-initialize the current project
                if Kristal.preInitMod(mod_id) then
                    Kristal.setDesiredWindowTitleAndIcon()
                    if save then
                        -- Switch to Game and load the temp save
                        Kristal.setState(Game, save, save_id, false)
                        -- If we had an encounter, restart the encounter
                        if encounter then
                            Game:encounter(encounter, false)
                        elseif shop then -- If we were in a shop, re-enter it
                            Game:enterShop(shop)
                        end
                    else
                        -- Switch to Game
                        Kristal.setState(Game)
                    end

                    if Kristal.isDevMode() then
                        DEBUG_OVERRIDE = dev_debug_override
                        FAST_FORWARD = dev_fast_forward
                        DEBUG_RENDER = dev_debug_render
                        NOCLIP = dev_noclip
                        INVINCIBILITY = dev_invincibility
                    end
                end
            end)
        else
            Kristal.loadMod(mod_id, save_id, nil, function()
                if Kristal.preInitMod(mod_id) then
                    Kristal.setDesiredWindowTitleAndIcon()
                    Kristal.setState("Game", save_id)
                    Debug.reset()
                    Kristal.resetDevMode()
                    if Kristal.isDevMode() then
                        DEBUG_OVERRIDE = dev_debug_override
                        FAST_FORWARD = dev_fast_forward
                        DEBUG_RENDER = dev_debug_render
                        NOCLIP = dev_noclip
                        INVINCIBILITY = dev_invincibility
                    end
                end
            end)
        end
    end)
end

--- Clears all currently loaded assets. Called internally in the Loading state.
---@param include_mods boolean Whether to clear loaded projects.
function Kristal.clearAssets(include_mods)
    Assets.clear()
    if include_mods then
        Kristal.Mods.clear()
    end
end

--- Loads assets of the specified type from the given directory, and calls the given callback when done.
---@param dir    string       The directory to load assets from.
---@param loader string       The type of assets to load.
---@param paths? string|table The specific asset paths to load.
---@param after? function     The function to call when done.
function Kristal.loadAssets(dir, loader, paths, after)
    Kristal.Loader.message = ""
    Kristal.Overlay.setLoading(true)
    Kristal.Loader.waiting = Kristal.Loader.waiting + 1

    if after then
        Kristal.Loader.end_funcs[Kristal.Loader.next_key] = after
    end

    if Kristal.Config["verboseLoader"] then
        Kristal.Loader.in_channel:push("verbose")
    end

    Kristal.Loader.in_channel:push({
        key = Kristal.Loader.next_key,
        dir = dir,
        loader = loader,
        paths = paths
    })
    Kristal.Loader.next_key = Kristal.Loader.next_key + 1
end

--- Initializes the specified project and loads its assets. \
--- If an `after` callback is not provided, enters the project, including dark transition if enabled.
---@param id         string   The id of the project to load.
---@param save_id?   number   The id of the save to load the project from. (1-3)
---@param save_name? string   The name to use for the save file.
---@param after?     function The function to call after assets have been loaded.
---@return boolean   success  Whether the project was loaded successfully.
function Kristal.loadMod(id, save_id, save_name, after)
    -- Get the project data (loaded from mod.json)
    local mod = Kristal.Mods.getAndLoadMod(id)

    -- No project found; nothing to load
    if not mod then return false end

    -- Create the Mod table, which is a global table that
    -- can contain a project's custom variables and functions
    -- with Mod.info referencing the project data (from the .json)
    Mod = Mod or { info = mod, libs = {} }

    -- Check for mod.lua
    if mod.script_chunks["mod"] then
        -- Execute mod.lua
        local result = mod.script_chunks["mod"]()
        -- If mod.lua returns a table, use that as the global Mod table (optional)
        if type(result) == "table" then
            Mod = result
            if not Mod.info then
                Mod.info = mod
            end
        end
    end

    -- Create the Mod.libs table, which similarly to the
    -- Mod table, can contain a library's custom variables
    -- and functions with lib.info referncing the library data
    Mod.libs = Mod.libs or {}
    for _, lib_id in ipairs(mod.lib_order) do
        local lib_info = mod.libs[lib_id]

        local lib = { info = lib_info }

        ACTIVE_LIB = lib

        -- Add the current library to the libs table first, before lib.lua execution
        Mod.libs[lib_id] = lib

        -- Check for lib.lua
        if lib_info.script_chunks["lib"] then
            -- Execute lib.lua
            local result = lib_info.script_chunks["lib"]()
            -- If lib.lua returns a table, use that as the lib table (optional)
            if type(result) == "table" then
                lib = result
                if not lib.info then
                    lib.info = lib_info
                end
            end
        end

        ACTIVE_LIB = nil

        -- Add the current library to the libs table (again, with the real final value)
        Mod.libs[lib_id] = lib
        -- Cache the library to be accessible through modRequire/libRequire
        Kristal.LoadedModScripts["libraries." .. lib_id .. ".lib"] = lib
    end

    if Mod.info.dev == nil then
        -- No explicit dev mode value, default to true
        Mod.info.dev = true
    end

    Kristal.loadModAssets(mod.id, "all", "", after or function()
        if Kristal.preInitMod(mod.id) then
            Kristal.setDesiredWindowTitleAndIcon()
            Kristal.setState("Game", save_id, save_name)
            Kristal.resetDevMode()
            Debug.reset()
        end
    end)

    return true
end

--- Loads assets from a project and its libraries. Called internally by `Kristal.loadMod`.
---@param id           string       The id of the project to load assets from.
---@param asset_type?  string       The type of assets to load. (Defaults to "all")
---@param asset_paths? string|table The specific asset paths to load.
---@param after        function     The function to call after assets have been loaded.
function Kristal.loadModAssets(id, asset_type, asset_paths, after)
    -- Get the project data (loaded from mod.json)
    local mod = Kristal.Mods.getAndLoadMod(id)

    -- No project found; nothing to load
    if not mod then return end

    -- How many assets we need to load (1 for the project, 1 for each library)
    local load_count = 1 + #mod.lib_order

    -- Begin project loading
    MOD_LOADING = true

    local function finishLoadStep()
        -- Finish one load process
        load_count = load_count - 1
        -- Check if all load processes are done (project and libraries)
        if load_count == 0 then
            -- Finish project loading
            MOD_LOADING = false

            -- Call the after function
            after()
        end
    end

    -- Finally load all assets (libraries first)
    for _, lib_id in ipairs(mod.lib_order) do
        Kristal.loadAssets(mod.libs[lib_id].path, asset_type or "all", asset_paths or "", finishLoadStep)
    end
    Kristal.loadAssets(mod.path, asset_type or "all", asset_paths or "", finishLoadStep)
end

local function shouldWindowUseModBranding()
    local mod = TARGET_MOD and Kristal.Mods.getMod(TARGET_MOD) or (Mod and Mod.info)
    local use_mod_branding = false
    if mod then
        -- NOTE: setWindowTitle is the previous name of setWindowTitleAndIcon
        if TARGET_MOD then
            -- Unless the project explicitly says it doesn't want to use mod branding, use it
            use_mod_branding = (mod.setWindowTitleAndIcon or mod.setWindowTitle) ~= false
        else
            -- If the project explicitly says it wants to use mod branding, use it
            use_mod_branding = mod.setWindowTitleAndIcon or mod.setWindowTitle
        end
    end
    return use_mod_branding and mod
end

--- Called internally. Returns the current running/target project's name
--- if it wants us to, or the default. \
--- Also see Kristal.setDesiredWindowTitleAndIcon().
function Kristal.getDesiredWindowTitle()
    local mod = shouldWindowUseModBranding()
    return mod and mod.name or Kristal.game_default_name
end

--- Called internally. Sets the title and icon of the game window
--- to either what project requests to be or the defaults.
function Kristal.setDesiredWindowTitleAndIcon()
    local mod = shouldWindowUseModBranding()
    love.window.setIcon(mod and mod.window_icon_data or Kristal.icon)
    love.window.setTitle(mod and mod.name or Kristal.game_default_name)
end

--- Called internally. Calls the `preInit` event on the project and initializes the registry.
---@param id string        The id of the project to pre-initialize.
---@return boolean success Whether the project should use default handling to enter the game.
function Kristal.preInitMod(id)
    -- Get the project data (loaded from mod.json)
    local mod = Kristal.Mods.getAndLoadMod(id)

    -- No project found; nothing to load
    if not mod then return false end

    -- Whether to call the "after" function
    local use_callback = true

    -- Call preInit on all libraries
    for _, lib_id in pairs(mod.lib_order) do
        local lib_result = Kristal.libCall(lib_id, "preInit")
        use_callback = use_callback and not lib_result
    end

    -- Call Mod:preInit
    local mod_result = Kristal.modCall("preInit")
    use_callback = use_callback and not mod_result

    -- Initialize registry
    Registry.initialize()

    -- Refresh collision registry
    CollisionRegistry.refresh()

    -- Return true if no "preInit" explicitly returns true
    return use_callback
end

--- Called internally. Resets the window properties to the user config.
function Kristal.resetWindow()
    local window_scale = Kristal.getWindowScale()
    local window_width = SCREEN_WIDTH * window_scale
    local window_height = SCREEN_HEIGHT * window_scale

    if Kristal.bordersEnabled() then
        local border_width, border_height = Kristal.getRelativeBorderSize()
        window_width = window_width + border_width
        window_height = window_height + border_height
    end

    local properties = {
        fullscreen = Kristal.Config["fullscreen"],
        vsync = Kristal.Config["vSync"],
    }

    if Kristal.isForcedFullscreen() then
        properties.fullscreen = true
    end

    local major, _, _, _ = love.getVersion()

    if major < 12 then
        properties.highdpi = true
        properties.usedpiscale = false
    end

    love.window.updateMode(
        love.window.fromPixels(window_width),
        love.window.fromPixels(window_height),
        properties
    )

    Kristal.refreshWindowText()
end

--- Forces live Text objects to rebuild canvases after a window mode change.
function Kristal.refreshWindowText()
    local stages = { Kristal.Stage, Kristal.States["Testing"].stage, Game.stage, MainMenu.stage }

    for _, stage in pairs(stages) do
        if stage ~= nil then
            for _, obj in ipairs(stage:getObjects(Text)) do
                obj:forceRedraw()
            end
        end
    end
end

function Kristal.isFullscreen()
    if Kristal.isForcedFullscreen() then
        return true
    end

    return Kristal.Config["fullscreen"]
end

function Kristal.setFullscreen(toggled)
    if Kristal.isForcedFullscreen() then
        return
    end

    if Kristal.isFullscreen() == toggled then
        return
    end

    Kristal.Config["fullscreen"] = toggled

    local window_scale = Kristal.getWindowScale()
    local window_width = SCREEN_WIDTH * window_scale
    local window_height = SCREEN_HEIGHT * window_scale

    if Kristal.bordersEnabled() then
        local border_width, border_height = Kristal.getRelativeBorderSize()
        window_width = window_width + border_width
        window_height = window_height + border_height
    end

    love.window.updateMode(
        love.window.fromPixels(window_width),
        love.window.fromPixels(window_height),
        {
            fullscreen = toggled
        }
    )
end

function Kristal.toggleFullscreen()
    Kristal.setFullscreen(not Kristal.isFullscreen())
    return Kristal.isFullscreen()
end

---@return boolean forced Whether the game is forced to be in fullscreen mode (on mobile platforms and consoles).
function Kristal.isForcedFullscreen()
    return love.system.getOS() == "Android" or love.system.getOS() == "iOS" or Kristal.isConsole()
end

---@return boolean console Whether Kristal is in console mode.
function Kristal.isConsole()
    local os = love.system.getOS()
    ---@diagnostic disable-next-line: undefined-field
    return USING_CONSOLE or (love._console ~= nil) or (os == "NX")
end

function Kristal.getWindowScale()
    if Kristal.Config["autoWindowScale"] then
        local display_width, display_height = love.window.getDesktopDimensions()

        local game_width, game_height = SCREEN_WIDTH, SCREEN_HEIGHT
        if Kristal.bordersEnabled() then
            game_width = BORDER_WIDTH * BORDER_SCALE
            game_height = BORDER_HEIGHT * BORDER_SCALE
        end

        -- DR does a weird for loop to calculate the window scale, this is equivalent
        -- Weirdly enough, DR doesn't allow exact matches - a 1280x960 display will still produce a 640x480 window... so neither does this

        return MathUtils.clamp(math.ceil(math.min(display_width / game_width, display_height / game_height)) - 1, 1, 11)
    end

    return Kristal.Config["windowScale"]
end

---@return table types The available border types, or `nil` if borders are disabled.
function Kristal.getBorderTypes()
    local types = {}

    if not Kristal.isForcedFullscreen() then
        table.insert(types, { "off", "OFF", nil })
    end

    table.insert(types, { "dynamic", "Dynamic", nil })
    table.insert(types, { "simple", "Simple", "simple" })
    table.insert(types, { "none", "None", nil })

    return types
end

---@return boolean enabled Whether borders are enabled.
function Kristal.bordersEnabled()
    return Kristal.isForcedFullscreen() or Kristal.Config["borders"] ~= "off"
end

--- Returns the dimensions of the screen border, or (0, 0) if borders are disabled.
---@return number width  The width of the border.
---@return number height The height of the border.
function Kristal.getBorderSize()
    if Kristal.bordersEnabled() then
        local window_scale = Kristal.getWindowScale()
        return (BORDER_WIDTH * BORDER_SCALE) * window_scale,
            (BORDER_HEIGHT * BORDER_SCALE) * window_scale
    end
    return 0, 0
end

--- Returns the dimensions of the screen border relative to the game's size.
---@return number width  The width of the border.
---@return number height The height of the border.
function Kristal.getRelativeBorderSize()
    if Kristal.bordersEnabled() then
        local window_scale = Kristal.getWindowScale()
        return ((BORDER_WIDTH * BORDER_SCALE) - SCREEN_WIDTH) * window_scale,
            ((BORDER_HEIGHT * BORDER_SCALE) - SCREEN_HEIGHT) * window_scale
    end
    return 0, 0
end

---@return Border? border The currently displayed border, or `nil` if borders are disabled.
function Kristal.getBorder()
    if not REGISTRY_LOADED then
        return nil
    end

    local border = Kristal.getBorderData(Kristal.Config["borders"])

    if border[1] == "dynamic" then
        return Kristal.processDynamicBorder()
    elseif border[3] then
        if type(border[3]) == "function" then
            return border[3]()
        end
        return border[3]
    end
    return nil
end

---@return Border? border The currently displayed border if dynamic borders are enabled.
function Kristal.processDynamicBorder()
    if Kristal.getState() == Game then
        return Game:getBorder()
    elseif Kristal.getState() == MainMenu then
        return ImageBorder("castle")
    end
end

--- Fades out the screen border.
---@param time?     number  The time it takes to fade out the border. Defaults to `0.5`.
---@param keep_old? boolean Whether the old border stays during fadeout. Defaults to `false`.
function Kristal.hideBorder(time, keep_old)
    BORDER_FADING = "OUT"
    BORDER_FADE_TIME = time or 0.5
    BORDER_FADE_FROM = keep_old and LAST_BORDER or nil
    BORDER_TRANSITIONING = false
end

--- Transitions the screen border, fading it out and then back in to the current border.
---@param time? number The total time it takes to fade in and out. Defaults to `1`.
function Kristal.transitionBorder(time)
    if BORDER_ALPHA > 0 then
        BORDER_FADING = "OUT"
    end
    BORDER_FADE_TIME = (time or 1) / 2
    BORDER_FADE_FROM = LAST_BORDER
    BORDER_TRANSITIONING = true
end

--- Fades in the screen border.
---@param time? number The time it takes to fade in the border. Defaults to `0.5`.
function Kristal.showBorder(time)
    BORDER_FADING = "IN"
    BORDER_FADE_TIME = time or 0.5
    BORDER_FADE_FROM = nil
    BORDER_TRANSITIONING = false
    LAST_BORDER = Kristal.getBorder()
end

---@return string name The name of the current border config option.
function Kristal.getBorderName()
    local border = Kristal.getBorderData(Kristal.Config["borders"])
    return border[2]
end

--- Returns the border data table for the given border config id.
---@param id string The id of the border to get.
---@return table data The border data.
function Kristal.getBorderData(id)
    local types = Kristal.getBorderTypes()
    for _, border in ipairs(types) do
        if border[1] == id then
            return border
        end
    end
    return types[1]
end

---@return number scale The current game scale, based on the window dimensions.
function Kristal.getGameScale()
    if Kristal.bordersEnabled() then
        return math.min(love.graphics.getWidth() / (BORDER_WIDTH * BORDER_SCALE),
                        love.graphics.getHeight() / (BORDER_HEIGHT * BORDER_SCALE))
    else
        return math.min(love.graphics.getWidth() / SCREEN_WIDTH, love.graphics.getHeight() / SCREEN_HEIGHT)
    end
end

--- Returns the offsets of the game display, for calculating screen position.
---@return number x The x offset.
---@return number y The y offset.
function Kristal.getSideOffsets()
    return (love.graphics.getWidth() - (SCREEN_WIDTH * Kristal.getGameScale())) / 2,
        (love.graphics.getHeight() - (SCREEN_HEIGHT * Kristal.getGameScale())) / 2
end

--- Returns the soul color which should be used.
---@return number r The red value of the color.
---@return number g The green value of the color.
---@return number b The blue value of the color.
---@return number a The alpha value of the color.
function Kristal.getSoulColor()
    if Kristal.getState() == Game then
        return Game:getSoulColor()
    end
    return 1, 0, 0, 1
end

--- Called internally. Returns the default config.
---@return table config The default config.
function Kristal.getDefaultConfig()
    local config = {
        windowScale = 1,
        autoWindowScale = true,
        skipIntro = false,
        showFPS = false,
        fps = 30,
        vSync = false,
        frameSkip = false,
        fullscreen = false,
        simplifyVFX = false,
        autoRun = false,
        masterVolume = 0.6,
        favorites = {},
        systemCursor = false,
        alwaysShowCursor = false,
        objectSelectionSlowdown = true,
        borders = "off",
        leftStickDeadzone = 0.2,
        rightStickDeadzone = 0.2,
        defaultName = "",
        skipNameEntry = false,
        verboseLoader = false,
        loggerOnlyWarns = false
    }

    return config
end

--- Called internally. Loads the saved user config, with default values.
---@return table config The user config.
function Kristal.loadConfig()
    Logging.infoNotify("Loading settings from " .. FormatString("settings.json", ConsoleFormats.GRAY))
    local config = Kristal.getDefaultConfig()

    if love.filesystem.getInfo("settings.json") then
        local success, message = pcall(JSON.decode, love.filesystem.read("settings.json"))
        if not success then
            Logging.errorNotify("Error loading settings.json: " .. tostring(message) .. "\nUsing default config.")
            return config
        end

        local config_type = type(message)
        if config_type ~= "table" then
            Logging.errorNotify("Error loading settings.json: Expected table, got " .. config_type .. "\nUsing default config.")
            return config
        end

        TableUtils.merge(config, message)
    else
        Logging.infoNotify("No settings.json found, using default config.")
    end

    return config
end

--- Saves the current config table to the `settings.json`.
function Kristal.saveConfig()
    Logging.infoNotify("Saving " .. FormatString("settings.json", ConsoleFormats.GRAY))
    local success, message = love.filesystem.write("settings.json", JSON.encode(Kristal.Config))

    if not success then
        Logging.errorNotify("Error saving settings.json: " .. tostring(message))
    end
end

--- Saves the game.
---@param id?   number The save file index to save to. (Defaults to the currently loaded save index)
---@param data? table  The data to save to the file. (Defaults to the output of `Game:save()`)
function Kristal.saveGame(id, data)
    id = id or Game.save_id
    local path = "saves/" .. Mod.info.id .. "/file_" .. id .. ".json"

    Logging.info(FormatString("Writing save file "):add(FormatString(tostring(id), ConsoleFormats.GREEN)):add(" to path "):add(FormatString(path, ConsoleFormats.GRAY)))

    data = data or Game:save()
    Game.save_id = id
    Game.quick_save = nil

    love.filesystem.createDirectory("saves/" .. Mod.info.id)
    love.filesystem.write(path, JSON.encode(data))
end

--- Loads the game from a save file.
---@param id?   number  The save file index to load. (Defaults to the currently loaded save index)
---@param fade? boolean Whether the game should fade in after loading. (Defaults to `false`)
function Kristal.loadGame(id, fade)
    id = id or Game.save_id
    local path = "saves/" .. Mod.info.id .. "/file_" .. id .. ".json"

    Logging.info(FormatString("Loading save file "):add(FormatString(tostring(id), ConsoleFormats.GREEN)):add(" from path "):add(FormatString(path, ConsoleFormats.GRAY)))

    if love.filesystem.getInfo(path) then
        local data = JSON.decode(love.filesystem.read(path))
        Game:load(data, id, fade)
    else
        Logging.info(FormatString("Save file "):add(FormatString(tostring(id), ConsoleFormats.GREEN)):add(" does not exist, starting new game."))
        Game:load(nil, id, fade)
    end
end

--- Returns the data from the specified save file.
---@param id?   number    The save file index to load. (Defaults to the currently loaded save index)
---@param path? string    The save folder to load from. (Defaults to the current project's save folder)
---@return table? data The data loaded from the save file, or `nil` if the file doesn't exist.
function Kristal.getSaveFile(id, path)
    id = id or Game.save_id
    local full_path = "saves/" .. (path or Mod.info.id) .. "/file_" .. id .. ".json"
    if love.filesystem.getInfo(full_path) then
        return JSON.decode(love.filesystem.read(full_path))
    end
    return nil
end

--- Returns whether the specified save file exists.
---@param id?   number    The save file index to check. (Defaults to the currently loaded save index)
---@param path? string    The save folder to check. (Defaults to the current project's save folder)
---@return boolean exists Whether the save file exists.
function Kristal.hasSaveFile(id, path)
    id = id or Game.save_id
    local full_path = "saves/" .. (path or Mod.info.id) .. "/file_" .. id .. ".json"
    return love.filesystem.getInfo(full_path) ~= nil
end

--- Returns whether the specified save folder has any save files.
---@param path? string    The save folder to check. (Defaults to the current project's save folder)
---@return boolean exists Whether the save folder has any save files.
function Kristal.hasAnySaves(path)
    local full_path = "saves/" .. (path or Mod.info.id)
    return love.filesystem.getInfo(full_path) and (#love.filesystem.getDirectoryItems(full_path) > 0)
end

--- Saves the given data to a file in the save folder.
---@param file  string The file name to save to.
---@param data  table  The data to save.
---@param path? string The save folder to save to. (Defaults to the current project's save folder)
function Kristal.saveData(file, data, path)
    love.filesystem.createDirectory("saves/" .. (path or Mod.info.id))
    love.filesystem.write("saves/" .. (path or Mod.info.id) .. "/" .. file .. ".json", JSON.encode(data or {}))
end

--- Loads and returns the data from a file in the save folder.
---@param file  string    The file name to load.
---@param path? string    The save folder to load from. (Defaults to the current project's save folder)
---@return table? data The data loaded from the file, or `nil` if the file doesn't exist.
function Kristal.loadData(file, path)
    local full_path = "saves/" .. (path or Mod.info.id) .. "/" .. file .. ".json"
    if love.filesystem.getInfo(full_path) then
        return JSON.decode(love.filesystem.read(full_path))
    end
end

--- Erases a file from the save folder.
---@param file  string The file name to erase.
---@param path? string The save folder to erase from. (Defaults to the current project's save folder)
function Kristal.eraseData(file, path)
    love.filesystem.remove("saves/" .. (path or Mod.info.id) .. "/" .. file .. ".json")
end

--- Calls a function from the current `Mod`, if it exists.
---@param f   string The function name to call.
---@param ... any    The arguments to pass to the function.
---@return ...       The returned values from the function call, if it exists.
function Kristal.modCall(f, ...)
    if Mod and Mod[f] and type(Mod[f]) == "function" then
        return Mod[f](Mod, ...)
    end
end

--- Calls a function from the specified library, if it exists. \
--- If `id` is not specified, the function will be called in all libraries, and the return value \
--- will be `or`'d between libraries.
---@param id  string? The library ID to call the function from, or `nil` to call in all libraries.
---@param f   string     The function name to call.
---@param ... any        The arguments to pass to the function.
---@return ...           The returned values from the function call, if it exists.
function Kristal.libCall(id, f, ...)
    if not Mod then return end

    if not id then
        local result = {}
        for _, lib in Kristal.iterLibraries() do
            if lib[f] and type(lib[f]) == "function" then
                local lib_results = { lib[f](lib, ...) }
                if (#lib_results > 0) then
                    result = lib_results
                end
            end
        end
        return TableUtils.unpack(result)
    else
        local lib = Mod.libs[id]
        if lib and lib[f] and type(lib[f]) == "function" then
            return lib[f](lib, ...)
        end
    end
end

--- Calls a function from all libraries, and then the current project.
---@param f   string  The function name to call.
---@param ... any     The arguments to pass to the function.
---@return any result The result of the function calls `or`'d together.
function Kristal.callEvent(f, ...)
    if not Mod then return end
    local lib_result = { Kristal.libCall(nil, f, ...) }
    local mod_result = { Kristal.modCall(f, ...) }
    --print("EVENT: "..tostring(f), #mod_result, #lib_result)
    if (#mod_result > 0) then
        return TableUtils.unpack(mod_result)
    else
        return TableUtils.unpack(lib_result)
    end
end

--- Gets a value from the current `Mod`.
---@param key string The key of the value to get.
---@return any value The value at the key, or `nil` if it doesn't exist.
function Kristal.modGet(key)
    if Mod and Mod[key] then
        return Mod[key]
    end
end

--- Gets a value from the current project's `mod.json`.
---@param key string The key of the value to get.
---@return any value The value at the key, or `nil` if it doesn't exist.
function Kristal.getModOption(key)
    return Mod and Mod.info and Mod.info[key]
end

--- Gets a library config option, defined in either `lib.json` or modified by the `mod.json`. \
--- Default values can be defined inside your library's `lib.json`:
--- ```json
--- "config": {
---    "option": "value"
--- }
--- ```
--- These can then be overridden inside a `mod.json` like so:
--- ```json
--- "config": {
---    "your_library_id": {
---        "option": "new value"
---    }
--- }
--- ```
---@param lib_id      string  The library ID to get the config option from.
---@param key         string  The key of the config option to get.
---@param merge?      boolean If the option is a table, whether to merge it with the default value. (Defaults to `false`)
---@param deep_merge? boolean If merge is enabled, whether to merge the tables deeply. (Defaults to `false`)
---@return any value          The value of the config option, or `nil` if it doesn't exist.
function Kristal.getLibConfig(lib_id, key, merge, deep_merge)
    if not Mod then return end

    local lib = Mod.libs[lib_id]

    if not lib then error("No library found: " .. lib_id) end

    local lib_config = lib.info and lib.info.config or {}
    local mod_config = Mod.info and Mod.info.config and Utils.getAnyCase(Mod.info.config, lib_id) or {}

    local lib_value = Utils.getAnyCase(lib_config, key)
    local mod_value = Utils.getAnyCase(mod_config, key)

    if mod_value ~= nil and lib_value == nil then
        return mod_value
    elseif lib_value ~= nil and mod_value == nil then
        return lib_value
    elseif type(lib_value) == "table" and merge then
        return TableUtils.merge(TableUtils.copy(lib_value, true), mod_value, deep_merge)
    else
        return mod_value
    end
end

--- Executes a `.lua` script inside the project folder.
---@param path string      The script name to execute.
---@param ...  any         The arguments to pass to the script.
---@return boolean success Whether the script was executed successfully.
---@return any     ...     The returned values from the script.
function Kristal.executeModScript(path, ...)
    local chunk = Mod and (Mod.info.script_chunks[path] or Mod.info.script_chunks[path .. "/init"])
    if not chunk then
        return false
    else
        return true, chunk(...)
    end
end

--- Executes a `.lua` script inside the specified library folder. \
--- If `id` is not specified, the first script found from any library will be executed.
---@param lib  string?  The library ID to execute the script from, or `nil` to execute from any library.
---@param path string      The script name to execute.
---@param ...  any         The arguments to pass to the script.
---@return boolean success Whether the script was executed successfully.
---@return any     ...     The returned values from the script.
function Kristal.executeLibScript(lib, path, ...)
    if not Mod then
        return false
    end

    if not lib then
        for _, library in Kristal.iterLibraries() do
            local chunk = library.info.script_chunks[path] or library.info.script_chunks[path .. "/init"]
            if chunk then
                return true, library.info.script_chunks[path](...)
            end
        end
        return false
    else
        local library = Mod.info.libs[lib]
        local chunk = library and (library.script_chunks[path] or library.script_chunks[path .. "/init"])
        if not chunk then
            return false
        else
            return true, chunk(...)
        end
    end
end

function Kristal.iterLibraries()
    local index = 0

    return function()
        index = index + 1

        if index <= #Mod.info.lib_order then
            local lib_id = Mod.info.lib_order[index]

            return lib_id, Mod.libs[lib_id]
        end
    end
end

--- Clears all project-defined hooks from `Utils.hook`, and restores the original functions. \
--- Called internally when a project is unloaded.
function Kristal.clearModHooks()
    for _, hook in ipairs(HookSystem.__MOD_HOOKS) do
        hook.target[hook.name] = hook.orig
    end
    HookSystem.__MOD_HOOKS = {}
end

--- Removes all project-defined classes from base classes' `__includers` table.
--- Called internally when a project is unloaded.
function Kristal.clearModSubclasses()
    for class, subs in pairs(MOD_SUBCLASSES) do
        for _, sub in ipairs(subs) do
            if class.__includers then
                TableUtils.removeValue(class.__includers, sub)
            end
        end
    end
    MOD_SUBCLASSES = {}
end

---@alias (private) API_TYPE "function" | "functionvariant" | "method" | "methodvariant" | "callback" | "field" | "constant" | "custom"
---@alias (private) DEPRECATION_TYPE_NEW_NAME "replaced" | "renamed"

--- Logs a warning informing developers that the called function or method is deprecated.
--- Paramaters are identical to LÖVE 12's' `love.markDeprecated`.
---@param level integer Callstack level responsible for calling the deprecated API
---@param name string The name of the API that was called
---@param api_type API_TYPE What kind of API was called to emit the warning
---@param deprecation_type DEPRECATION_TYPE_NEW_NAME
---@param new_name string The new name of the API if it was renamed, or the replacement(s).
--- Should not be specified if deprecation_type is "noreplacement".
---@overload fun(level:integer, name:string, api_type: API_TYPE, deprecation_type: "noreplacement")
function Kristal.markDeprecated(level, name, api_type, deprecation_type, new_name)
    local api_name_type = ""
    if api_type == "functionvariant" then
        api_name_type = "function variant " .. name
    elseif api_type == "methodvariant" then
        api_name_type = "method variant " ..name
    elseif api_type == "custom" then
        api_name_type = name
    else
        api_name_type = api_type .. " " .. name
    end
    local deprecation_message = string.format("Using deprecated %s", api_name_type)
    if deprecation_type == "replaced" then
        deprecation_message = string.format("%s (replaced by %s)", deprecation_message, new_name)
    ---@diagnostic disable-next-line: unknown-diag-code # LuaLS doesn't have unnecessary-if
    ---@diagnostic disable-next-line: unnecessary-if # EmmyLua doesn't understand that deprecation_type could be "noreplacement"
    elseif deprecation_type == "renamed" then
        deprecation_message = string.format("%s (renamed to %s)", deprecation_message, new_name)
    end
    local info = debug.getinfo(level + 1, "Sl")
    if not info then
        Logging.warnNotify("Failed to find debug info for deprecation warning: " .. deprecation_message)
        return
    end
    local source_line = string.format("%s:%s", info.short_src, info.currentline)
    Logging.warnNotify(string.format("%s: %s", source_line, deprecation_message))
end

--- Executes a `.lua` script inside the project folder.
---@param path string  The script name to execute.
---@param ...  any     The arguments to pass to the script.
---@return any ...     The returned values from the script.
---@diagnostic disable-next-line: lowercase-global
function modRequire(path, ...)
    if Kristal.LoadedModScripts[path] ~= nil then
        return Kristal.LoadedModScripts[path]
    end
    local success, result
    if StringUtils.startsWith(path, "libraries.") then
        local _,_, lib_id, remaining_path = string.find(path, "libraries%.([^.]*)%.(.*)")
        assert(lib_id and remaining_path, "Invalid library require syntax. Expected \"libraries.<lib ID>.<script>\"")
        result = libRequire(lib_id, remaining_path)
    else
        local path_slashes = path:gsub("%.", "/")
        success, result = Kristal.executeModScript(path_slashes, ...)
        if not success then
            error("No script found: " .. path_slashes)
        end
    end
    Kristal.LoadedModScripts[path] = result
    return result
end

--- Executes a `.lua` script inside the specified library folder.
---@param lib  string  The library ID to execute the script from.
---@param path string  The script name to execute.
---@param ...  any     The arguments to pass to the script.
---@return any ...     The returned values from the script.
---@diagnostic disable-next-line: lowercase-global
function libRequire(lib, path, ...)
    assert(Mod.info.libs[lib], string.format("Unknown library \"%s\".", lib))
    local full_path = "libraries." .. lib .. "." ..path
    if Kristal.LoadedModScripts[full_path] then
        return Kristal.LoadedModScripts[full_path]
    end
    path = path:gsub("%.", "/")
    local success, result = Kristal.executeLibScript(lib, path, ...)
    if not success then
        error("No script found: " .. path)
    end
    Kristal.LoadedModScripts[full_path] = result
    return result
end

--- Executes a cached Lua script from an editor plugin.
---@param plugin_id string The editor plugin ID.
---@param path string The script path, using dot or slash separators.
---@param ... any Arguments passed to the script the first time it is loaded.
---@return any ... The script's cached return values.
---@diagnostic disable-next-line: lowercase-global
function pluginRequire(plugin_id, path, ...)
    return EditorPlugins:require(plugin_id, path, ...)
end

return Kristal
