--- All types of character in the overworld inherit from the `Character` class.
---
--- This class is not to be confused with the psuedo-event [`NPC`](lua://NPC.init) that is used for characters placed in the overworld.
---@class Character : Object
---@overload fun(actor: string|Actor, x?: number, y?: number) : Character
---@field unique_id string?
---@field object_id string?
local Character, super = Class(Object)

function Character:init(actor, x, y)
    if type(actor) == "string" then
        actor = Registry.createActor(actor)
    end

    super.init(self, x, y, actor:getSize())

    self.is_player = false
    self.is_follower = false

    -- The party member id represented by this character
    self.party = nil

    self.facing = "down"

    self:setActor(actor)

    self:setOrigin(0.5, 1)
    self:setScale(2)

    self.last_collided_x = false
    self.last_collided_y = false

    self.moved = 0

    self.noclip = true

    self.enemy_collision = false

    self.spin_timer = 0
    self.spin_speed = 0

    self.alert_timer = 0
    self.alert_icon = nil
    self.alert_callback = nil
end

function Character:getDebugInfo()
    local info = super.getDebugInfo(self)

    table.insert(info, "Actor: " .. self.actor.id)

    if self.party then
        table.insert(info, "Party Member: " .. self.party)
    end

    table.insert(info, "Noclip: " .. (self.noclip and "True" or "False"))
    return info
end

function Character:onAdd(parent)
    if parent:includes(World) then
        ---@diagnostic disable-next-line: assign-type-mismatch
        local world = parent ---@type World
        self.world = world
    end
end

function Character:getUniqueID()
    if self.unique_id then
        return self.unique_id
    else
        return (self.world or Game.world).map:getUniqueID() .. "#" .. self.object_id
    end
end

function Character:setFlag(flag, value)
    local uid = self:getUniqueID()
    Game:setFlag(uid .. ":" .. flag, value)
end

function Character:getFlag(flag, default)
    local uid = self:getUniqueID()
    return Game:getFlag(uid .. ":" .. flag, default)
end

function Character:getPartyMember()
    if self.party then
        return Game:getPartyMember(self.party)
    end

    for _, party in pairs(Game.party_data) do
        local actor = party:getActor()
        if actor and actor.id == self.actor.id then
            return party
        end
    end
end

function Character:setActor(actor)
    if type(actor) == "string" then
        actor = Registry.createActor(actor)
    end

    self.actor = actor

    self.width = actor:getWidth()
    self.height = actor:getHeight()

    self.collider = Hitbox(self, self.actor:getHitbox())

    if self.sprite then
        self.sprite:remove()
    end

    self.sprite = self.actor:createSprite()
    self.sprite:setFacing(self:getFacing())
    self.sprite.inherit_color = true
    self.sprite.on_footstep = function(s, n) self:onFootstep(n) end
    self:addChild(self.sprite)
end

--- Gets the character's current facing direction.
---@return FacingDirection
function Character:getFacing()
    return self.facing
end

--- Makes the character face in the direction specified by `dir`.
---@param dir FacingDirection The direction the character should face. Must be "up", "down", "left", or "right".
function Character:setFacing(dir)
    self.facing = dir
    self.sprite:setFacing(dir)
end

function Character:faceTowards(target)
    self:setFacing(Utils.facingFromAngle(Utils.angle(self.x, self.y, target.x, target.y)))
end

function Character:facePlayer()
    if Game.world and Game.world.player then
        self:faceTowards(Game.world.player)
    end
end

function Character:moveTo(x, y, keep_facing)
    if type(x) == "string" then
        keep_facing = y
        x, y = self.world.map:getMarker(x)
    end
    self:move(x - self.x, y - self.y, 1, keep_facing)
end

function Character:move(x, y, speed, keep_facing)
    local movex, movey = x * (speed or 1), y * (speed or 1)

    local moved = false
    moved = self:moveX(movex, movey) or moved
    moved = self:moveY(movey, movex) or moved

    if moved then
        self.moved = math.max(self.moved, math.max(math.abs(movex) / DTMULT, math.abs(movey) / DTMULT))

        self.sprite.walking = true
        self.sprite.walk_speed = self.moved > 0 and math.max(4, self.moved) or 0
    end

    if not keep_facing and (movex ~= 0 or movey ~= 0) then
        local dir = self:getFacing()
        if self.sprite.directional then
            local angle = math.atan2(movey, movex)
            if not Utils.isFacingAngle(dir, angle) then
                dir = Utils.facingFromAngle(math.atan2(movey, movex))
            end
        else
            if movex > 0 then
                dir = "right"
            elseif movex < 0 then
                dir = "left"
            elseif movey > 0 then
                dir = "down"
            elseif movey < 0 then
                dir = "up"
            end
        end

        self:setFacing(dir)
    end

    return moved
end

function Character:moveX(amount, move_y)
    return self:doMoveAmount("x", amount, move_y)
end
function Character:moveY(amount, move_x)
    return self:doMoveAmount("y", amount, move_x)
end

function Character:doMoveAmount(type, amount, other_amount)
    other_amount = other_amount or 0

    if amount == 0 then
        self["last_collided_" .. type] = false
        return false, false
    end

    local other = type == "x" and "y" or "x"

    local sign = MathUtils.sign(amount)
    for i = 1, math.ceil(math.abs(amount)) do
        local moved = sign
        if (i > math.abs(amount)) then
            moved = (math.abs(amount) % 1) * sign
        end

        local last_a = self[type]
        local last_b = self[other]

        self[type] = self[type] + moved

        if (not self.noclip) and (not NOCLIP) then
            Object.startCache()
            local collided, target = self.world:checkCollision(self:getCollider(), self.enemy_collision)
            if collided and not (other_amount > 0) then
                for j = 1, 2 do
                    Object.uncache(self)
                    self[other] = self[other] - j
                    collided, target = self.world:checkCollision(self:getCollider(), self.enemy_collision)
                    if not collided then break end
                end
            end
            if collided and not (other_amount < 0) then
                self[other] = last_b
                for j = 1, 2 do
                    Object.uncache(self)
                    self[other] = self[other] + j
                    collided, target = self.world:checkCollision(self:getCollider(), self.enemy_collision)
                    if not collided then break end
                end
            end
            Object.endCache()

            if collided then
                self[type] = last_a
                self[other] = last_b

                if target and target.onCollide then
                    target:onCollide(self)
                end

                self["last_collided_" .. type] = true
                return i > 1, target
            end
        end
    end
    self["last_collided_" .. type] = false
    return true, false
end

function Character:onFootstep(num)
    if self.world and self.world.map then
        self.world.map:onFootstep(self, num)
    end
    Kristal.callEvent(KRISTAL_EVENT.onFootstep, self, num)
end

--- Walks this character to a new `x` and `y` over `time` seconds.
---@overload fun(self: Character, marker: string, time?: number, facing?: string, keep_facing?: boolean, after?: fun())
---@param x             number                  The new `x` value to approach.
---@param y             number                  The new `y` value to approach.
---@param marker        string                  A map marker whose position the object should approach.
---@param time?         number                  The amount of time, in seconds, that the slide should take. (Defaults to 1 second)
---@param facing?       string                  The direction the character should face when they finish their walk. If `keep_facing` is `true`, they will instead face way immediately.
---@param keep_facing?  boolean                 If `true`, the facing direction of the character will be preserved. Otherwise, they will face the direction they are walking. (Defaults to `false`)
---@param after?        fun(chara: Character)   A callback function that is run after the character has finished walking.
---@return boolean success Whether the walking will occur. False if the character's current position is already at the specified position, and true otherwise.
function Character:walkTo(x, y, time, facing, keep_facing, ease, after)
    if type(x) == "string" then
        after = ease
        ease = keep_facing
        ---@diagnostic disable-next-line: cast-local-type
        keep_facing = facing
        ---@diagnostic disable-next-line: cast-local-type
        facing = time
        time = y
        x, y = self.world.map:getMarker(x)
    end

    if self:slideTo(x, y, time, ease, function()
        if facing then self:setFacing(facing) end
        if after then after(self) end
    end) then
        if facing and keep_facing then
            self:setFacing(facing)
        end
        self.physics.move_target.move_func = function(_, dx, dy) self:doWalkToStep(dx, dy, keep_facing) end
        return true
    elseif facing and self:getFacing() ~= facing then
        self:setFacing(facing)
    end
    return false
end

--- Walks this character to a new `x` and `y` at `speed` pixels per frame.
---@overload fun(self: Character, marker: string, speed?: number, facing?: string, keep_facing?: boolean, after?: fun())
---@param x             number                  The new `x` value to approach.
---@param y             number                  The new `y` value to approach.
---@param marker        string                  A map marker whose position the object should approach.
---@param speed?        number                  The amount that the object's `x` and `y` should approach the specified position, in pixels per frame at 30FPS. (Defaults to `4`)
---@param facing?       string                  The direction the character should face when they finish their walk. If `keep_facing` is `true`, they will instead face way immediately.
---@param keep_facing?  boolean                 If `true`, the facing direction of the character will be preserved. Otherwise, they will face the direction they are walking. (Defaults to `false`)
---@param after?        fun(chara: Character)   A callback function that is run after the character has finished walking.
---@return boolean success Whether the walking will occur. False if the character's current position is already at the specified position, and true otherwise.
function Character:walkToSpeed(x, y, speed, facing, keep_facing, after)
    if type(x) == "string" then
        ---@diagnostic disable-next-line: cast-local-type
        after = keep_facing
        ---@diagnostic disable-next-line: cast-local-type
        keep_facing = facing
        ---@diagnostic disable-next-line: cast-local-type
        facing = speed
        speed = y
        x, y = self.world.map:getMarker(x)
    end

    if self:slideToSpeed(x, y, speed, function()
        if facing then self:setFacing(facing) end
        if after then after(self) end
    end) then
        if facing and keep_facing then
            self:setFacing(facing)
        end
        self.physics.move_target.move_func = function(_, dx, dy) self:doWalkToStep(dx, dy, keep_facing) end
        return true
    elseif facing and self:getFacing() ~= facing then
        self:setFacing(facing)
    end
    return false
end

--- Walks the character along a given path.
---@param path      string|table        The name of a path in the current map file, or a table defining several points (as additional tables) that constitute a path.
---@param options   table               A table defining additional properties to control the walk.
---|"facing" # The direction the character should face when they finish their walk. If `keep_facing` is `true`, they will instead face way immediately.
---|"keep_facing" # If `true`, the facing direction of the character will be preserved. Otherwise, they will face the direction they are walking. (Defaults to `false`)
---| "time" # The amount of time, in seconds, that the object should take to travel along the full path.
---| "speed" # The speed at which the object should travel along the path, in pixels per frame at 30FPS.
---| "ease" # The ease type to use when travelling along the path. Unused if `speed` is specified instead of `time`. (Defaults to "linear")
---| "after" # A function that will be called when the end of the path is reached. Receives no arguments.
---| "relative" # Whether the path should be relative to the object's current position, or simply set its position directly.
---| "loop" # Whether the path should loop back to the first point when reaching the end, or if it should stop.
---| "reverse" # If true, reverse all of the points on the path.
---| "skip" # A number defining how many points of the path to skip.
---| "snap" # Whether the object's position should immediately "snap" to the first point, or if its initial position should be counted as a point on the path.
---@return nil
function Character:walkPath(path, options)
    options = options or {}

    if options["facing"] and options["keep_facing"] then
        self:setFacing(options["facing"])
    end

    local old_after = options.after
    options.after = function()
        if options["facing"] then
            self:setFacing(options["facing"])
        end
        if old_after then
            old_after()
        end
    end

    options.move_func = function(_, dx, dy)
        self:doWalkToStep(dx, dy, options["keep_facing"])
    end

    return self:slidePath(path, options)
end

function Character:doWalkToStep(x, y, keep_facing)
    local was_noclip = self.noclip
    self.noclip = true
    self:move(x, y, 1, keep_facing)
    self.noclip = was_noclip
end

function Character:shakeSelf(x, y, friction, delay)
    super.shake(self, x, y, friction, delay)
end

function Character:stopShakeSelf()
    super.stopShake(self)
end

function Character:shake(x, y, friction, delay)
    if self.sprite then
        self.sprite:shake(x, y, friction, delay)
    else
        self:shakeSelf(x, y, friction, delay)
    end
end

function Character:stopShake()
    if self.sprite then
        self.sprite:stopShake()
    else
        self:stopShakeSelf()
    end
end

function Character:flash(sprite, offset_x, offset_y, layer)
    local sprite_to_use = sprite or self.sprite
    return sprite_to_use:flash(offset_x, offset_y, layer)
end

--- Creates an alert bubble (tiny !) above this character.
---@param duration?     number  The number of frames to show the bubble for. (Defaults to `20`)
---@param options?      table   A table defining additional properties to control the bubble.
---|"play_sound"    # Whether the alert sound will be played. (Defaults to `true`)
---|"sprite"        # The sprite to use for the alert bubble. (Defaults to `"effects/alert"`)
---|"offset_x"      # The x-offset of the icon.
---|"offset_y"      # The y-offset of the icon.
---|"layer"         # The layer to put the icon on. (Defaults to `100`)
---|"callback"      # A callback that is run when the alert finishes.
---@return Sprite
function Character:alert(duration, options)
    options = options or {}
    if options["play_sound"] == nil or options["play_sound"] then
        local sound_to_use = options["sound"] or "alert"
        Assets.stopAndPlaySound(sound_to_use)
    end
    local sprite_to_use = options["sprite"] or "effects/alert"
    self.alert_timer = duration and duration * 30 or 20
    if self.alert_icon then self.alert_icon:remove() end
    self.alert_icon = Sprite(sprite_to_use, (self.width / 2) + (options["offset_x"] or 0), options["offset_y"] or 0)
    self.alert_icon:setOrigin(0.5, 1)
    self.alert_icon.layer = options["layer"] or 100
    self:addChild(self.alert_icon)
    self.alert_callback = options["callback"]
    return self.alert_icon
end

function Character:setSprite(sprite)
    self.sprite:setSprite(sprite)
end

function Character:setCustomSprite(sprite, ox, oy)
    self.sprite:setCustomSprite(sprite, ox, oy)
end

function Character:setWalkSprite(sprite)
    self.sprite:setWalkSprite(sprite)
end

--- Resets the character's to their default animation or sprite.
function Character:resetSprite()
    self.sprite:resetSprite()
end

function Character:setAnimation(animation, after)
    self.sprite:setAnimation(animation, after)
end

function Character:play(speed, loop, reset, on_finished)
    self.sprite:play(speed, loop, function(sprite) ---@param sprite ActorSprite
        if reset then sprite:resetSprite() end
        if on_finished then on_finished(sprite) end
    end)
end

--- Moves the character to a new position with a jumping arc motion.
---@overload fun(self: Character, marker:string, speed?: number, time?: number, jump_sprite?: string, land_sprite?: string)
---@param x             number  The x-coordinate to move the character to.
---@param y             number  The y-cooridinate to move the character to.
---@param marker        string  The name of a marker in the map to move the character to.
---@param speed?        number  The speed, as upwards velocity of the character when they start the jump. Defaults to `0`.
---@param time?         number  The time, in seconds, that the jump will take. Defaults to 1 second.
---@param jump_sprite?  string  The sprite that will be used whilst the character is in midair.
---@param land_sprite?  string  The sprite that will be used just as the character leaves the ground and as they land.
function Character:jumpTo(x, y, speed, time, jump_sprite, land_sprite)
    if type(x) == "string" then
        land_sprite = jump_sprite
        jump_sprite = time
        time = speed
        speed = y
        x, y = self.world.map:getMarker(x)
    end

    self.jump_start_x = self.x
    self.jump_start_y = self.y
    self.jump_dest_x = x
    self.jump_dest_y = y
    self.jump_speed = speed or 0
    self.jump_time = time or 1

    self.jump_sprite = jump_sprite
    self.land_sprite = land_sprite
    self.jump_use_sprites = false
    if (jump_sprite ~= nil) then
        self.jump_use_sprites = true
    end

    self.jump_init = false
    self.jump_progress = 0
    self.jump_timer = 0
    self.jump_sprite_timer = 0
    self.jump_fake_gravity = 0
    self.jump_arc_y = 0

    self.jumping = true
end

---@protected
function Character:processJump()
    if (not self.jump_init) then
        self.jump_fake_gravity = (self.jump_speed / ((self.jump_time * 30) * 0.5))
        self.jump_init = true

        self.jump_false_end_x = self.jump_dest_x
        self.jump_false_end_y = self.jump_dest_y

        if (self.jump_use_sprites) then
            if self.land_sprite == nil then
                self.sprite:set(self.jump_sprite)
                self.jump_progress = 2
            else
                self.sprite:set(self.land_sprite)

                -- TODO: theres a bunch of offsets here.

                --[[
                if (landsprite == spr_kris_dw_landed) -- If it's the Kris kneeling one,
                    {
                        self.x = self.x - 4
                        self.y = self.y + 2
                        self.jump_false_end_x  = self.jump_false_end_x  - 8
                        self.jump_start_x = self.jump_start_x - 8
                        self.jump_start_y = self.jump_start_y - 8
                    }
                    if (landsprite == spr_susie_dw_landed)
                    {
                        self.x = self.x - 8
                        self.jump_false_end_x = self.jump_false_end_x - 8
                        self.jump_start_x = self.jump_start_x + 12
                        self.jump_start_y = self.jump_start_y - 12
                    }
                    if (landsprite == spr_teacup_ralsei_land)
                    {
                        self.y = self.y + 4
                        self.jump_start_y = self.jump_start_y + 8
                        self.jump_start_x = self.jump_start_x -  12
                        self.jump_false_end_x = self.jump_false_end_x - 6
                        self.jump_false_end_y = self.jump_false_end_y + 4
                    }
                    if (jumpsprite == spr_ralsei_jump)
                    {
                        shadowoffx = shadowoffx - 10
                        shadowoffy = shadowoffy - 4
                    }
                }]]
                self.jump_progress = 1
            end
        else
            self.jump_progress = 2
        end
    end
    if (self.jump_progress == 1) then
        self.jump_sprite_timer = self.jump_sprite_timer + DT
        if (self.jump_sprite_timer >= 5 / 30) then
            self.sprite:set(self.jump_sprite)
            self.jump_progress = 2
        end
    end
    if (self.jump_progress == 2) then
        self.jump_timer = self.jump_timer + DT
        self.jump_speed = self.jump_speed - (self.jump_fake_gravity * DTMULT)
        self.jump_arc_y = self.jump_arc_y - (self.jump_speed * DTMULT)

        self.x = MathUtils.lerp(self.jump_start_x, self.jump_false_end_x, (self.jump_timer / self.jump_time))
        local real_y = MathUtils.lerp(self.jump_start_y, self.jump_false_end_y, (self.jump_timer / self.jump_time))
        self.y = real_y + self.jump_arc_y

        if (self.jump_timer >= self.jump_time) then
            self.x = self.jump_dest_x
            self.y = self.jump_dest_y

            self.jump_progress = 3
            self.jump_sprite_timer = 0
        end
    end
    if (self.jump_progress == 3) then
        if self.land_sprite == nil then
            self.jump_sprite_timer = 10 / 30
        elseif (self.jump_use_sprites) then
            self.sprite:set(self.land_sprite)
            self.jump_sprite_timer = self.jump_sprite_timer + DT
        else
            self.jump_sprite_timer = 10 / 30
        end
        if (self.jump_sprite_timer >= 5 / 30) then
            self.sprite:resetSprite()
            self.jumping = false
        end
    end
end

function Character:statusMessage(type, arg, color, kill)
    local x, y = self:getRelativePos(0, self.height, self.world)

    local percent = DamageNumber(type, arg, x, y - 20, color)
    if kill then
        percent.kill_others = true
    end
    percent.layer = WORLD_LAYERS["below_ui"]
    self.world:addChild(percent)

    return percent
end

function Character:recruitMessage(type, color)
    local x, y = self:getRelativePos(0, self.height, self.world)

    local message = RecruitMessage(type, x, y - 40, color)
    message.layer = WORLD_LAYERS["below_ui"]
    self.world:addChild(message)

    return message
end

--- Replaces this character object with a new [`Follower`](lua://Follower.init).
---@param index integer The follower's index in the follower list.
---@param save boolean Whether the follower should persist across rooms. (Defaults to `false`)
---@return Follower
function Character:convertToFollower(index, save)
    local follower = Follower(self.actor, self.x, self.y)
    follower.layer = self.layer
    follower:setFacing(self:getFacing())
    self.world:spawnFollower(follower, { index = index, party = self.party })
    if save then
        Game:addFollower(follower, index)
    end
    self:remove()
    return follower
end

--- Replaces this character object with a new [`Player`](lua://Player.init).
---@return Player
function Character:convertToPlayer()
    self.world:spawnPlayer(self.x, self.y, self.actor, self.party)
    local player = self.world.player
    player:setLayer(self.layer)
    player:setFacing(self:getFacing())
    self:remove()
    return player
end

--- Replaces this character object with a new [`NPC`](lua://NPC.init).
---@return NPC
function Character:convertToNPC(properties)
    local npc = NPC(self.actor, self.x, self.y, properties)
    npc.layer = self.layer
    npc.party = self.party
    npc:setFacing(self:getFacing())
    self.world:addChild(npc)
    self:remove()
    return npc
end

--- Replaces this character object with a new [`Character`](lua://Character.init).
---@return Character
function Character:convertToCharacter()
    local character = Character(self.actor, self.x, self.y)
    character.layer = self.layer
    character.party = self.party
    character:setFacing(self:getFacing())
    self.world:addChild(character)
    self:remove()
    return character
end

--- Replaces this character object with a new [`ChaserEnemy`](lua://ChaserEnemy.init).
---@param properties table? A table of properties to pass to the new enemy.
---@return ChaserEnemy
function Character:convertToEnemy(properties)
    local enemy = ChaserEnemy(self.actor, self.x, self.y, properties)
    enemy.layer = self.layer
    enemy.party = self.party
    enemy:setFacing(self:getFacing())
    self.world:addChild(enemy)
    self:remove()
    return enemy
end

--- Responsible for updating the equipment this character is currently using.
---@protected
function Character:updateEquipment()
    local party_member = self:getPartyMember()

    if not party_member then
        return
    end

    if party_member:getWeapon() then
        party_member:getWeapon():onWorldUpdate(self)
    end

    for i = 1, 2 do
        if party_member:getArmor(i) then
            party_member:getArmor(i):onWorldUpdate(self)
        end
    end
end

--- Responsible for updating the walking speed of the ActorSprite.
---@protected
function Character:updateWalkSpeed()
    if self.moved <= 0 then
        return
    end

    self.sprite.walk_speed = math.max(4, self.moved)
end

--- Responsible for updating the walking state of the ActorSprite.
---@protected
function Character:updateWalking()
    if self.moved > 0 then
        self.sprite.walking = true
    else
        self.sprite.walking = false
    end
end

--- Responsible for updating the moved timer.
---@protected
function Character:updateMoved()
    if self.moved <= 0 then
        return
    end

    self.moved = 0
end

--- Responsible for updating the jumping state.
---@protected
function Character:updateJumping()
    if not self.jumping then
        return
    end

    self:processJump()
end

--- Responsible for updating the spinning state.
---@protected
function Character:updateSpin()
    if (self.spin_speed ~= 0) then
        self.spin_timer = self.spin_timer + (1 / self.spin_speed) * DTMULT
        local facing = self:getFacing()

        if (self.spin_timer >= 1) then
            if (facing == "down") then
                self:setFacing("left")
            elseif (facing == "left") then
                self:setFacing("up")
            elseif (facing == "up") then
                self:setFacing("right")
            elseif (facing == "right") then
                self:setFacing("down")
            end

            self.spin_timer = 0
        end

        if (self.spin_timer <= -1) then
            if (facing == "down") then
                self:setFacing("right")
            elseif (facing == "left") then
                self:setFacing("down")
            elseif (facing == "up") then
                self:setFacing("left")
            elseif (facing == "right") then
                self:setFacing("up")
            end

            self.spin_timer = 0
        end
    else
        self.spin_timer = 0
    end
end

--- Responsible for updating the alert bubble above this character, if it exists.
---@protected
function Character:updateAlert()
    if self.alert_timer <= 0 then
        return
    end

    self.alert_timer = MathUtils.approach(self.alert_timer, 0, DTMULT)

    if self.alert_timer > 0 then
        return
    end

    self.alert_icon:remove()
    self.alert_icon = nil

    if self.alert_callback then
        self.alert_callback()
        self.alert_callback = nil
    end
end

--- Responsible for updating the actor this character uses.
---@protected
function Character:updateActor()
    self.actor:onWorldUpdate(self)
end

function Character:update()
    self:updateActor()

    self:updateEquipment()
    self:updateWalkSpeed()
    self:updateWalking()
    self:updateMoved()
    self:updateJumping()
    self:updateSpin()
    self:updateAlert()

    super.update(self)
end

--- Makes the character start spinning.
---@param speed number  The spin speed to set on the character. Negative numbers = anticlockwise, positive numbers = clockwise. Higher value = slower spin.
function Character:spin(speed)
    self.spin_speed = speed
end

function Character:draw()
    super.draw(self)

    self.actor:onWorldDraw(self)

    if DEBUG_RENDER then
        self.collider:draw(0, 1, 0)
    end
end

---@param encounter Encounter
---@param battler Battler
function Character:onReturnFromBattle(encounter, battler) end

return Character
