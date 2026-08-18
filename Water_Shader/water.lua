-- Water Reflection Shader (MTA:SA) - Blue Eagle

--=====================================================================
-- Configuration
--=====================================================================

local config = {
    -- 0 = low, 1 = medium, 2 = high.
    quality = 2,

    -- Smaller divisors make reflections sharper but cost more.
    reflectionDivisor = { [0] = 6, [1] = 4, [2] = 3 },

    -- Capture the reflection every N frames.
    reflectionInterval = { [0] = 3, [1] = 2, [2] = 1 },

    -- Refresh sky, sun, and clip values every 250 ms.
    environmentInterval = 250,

    -- Use a separate shader for waterclear256 when needed.
    separateClearWater = false,

    -- Disabled until water.jpg is replaced with a power-of-two texture.
    caustics = false,

    -- Use the depth buffer to reflect nearby geometry. Costs 8 taps per pixel.
    traceReflections = true,

    texturesBlended = { "*water*", "pol" },
    texturesClear   = { "waterclear256" },
}

-- Values sent to the shader when the resource starts.
local params = {
    -- Set from the active palette below; see `palettes`.
    gDeepWater              = { 0.010, 0.050, 0.078 },
    gShallowWater           = { 0.090, 0.300, 0.280 },
    gRefractionStrength     = 0.025,
    gMaxWaterTransparency   = 0.90,
    gWaterBrightness        = 1.0,
    gMinWaterTransparency   = 0.15,
    gFresnelPower           = 4.0,
    gFresnelScale           = 0.95,
    gFresnelBias            = 0.02,
    gSpecularPower          = 90.0,
    gSpecularIntensity      = 0.25,
    gNormalScale            = 0.30,
    gReflectionScale        = 0.55,
    gUVScale                = 0.03,
    gLayerScale2            = 1.70,
    gLayerScale3            = 0.43,
    gLayerWeight2           = 0.45,
    gLayerWeight3           = 0.35,
    gGrazingFadeFloor       = 0.30,
    gReflectionDistort      = 0.30,
    gSkyTint                = 0.25,
    gDepthBlendRange        = 7.0,
    gAlphaDepthRange        = 3.0,
    gOccluderBias           = 2.0,
    gEdgeFadeRange          = 1.0,
    gDetailFadeStart        = 90.0,
    gDetailFadeEnd          = 700.0,
    gDetailFadeFloor        = 0.25,
    gReflectionFadeStart    = 100.0,
    gReflectionFadeEnd      = 250.0,
    gReflectionRayLength    = 1500.0,
    gReflectionEdge         = 0.15,
    gCausticScale           = 0.06,
    gCausticIntensity       = 0.25,
    gCausticDepth           = 4.0,
    gSSRStepSize            = 2.5,
    gSSRStepGrowth          = 1.70,
    gSSRThickness           = 60.0,
    gSSRForegroundBias      = 3.0,
}

-- Water palettes. Switch them live with /waterpalette <name>.
local palettes = {
    river    = { deep = { 0.010, 0.050, 0.078 }, shallow = { 0.090, 0.300, 0.280 }, range = 7.0 },
    ocean    = { deep = { 0.005, 0.028, 0.070 }, shallow = { 0.040, 0.180, 0.240 }, range = 8.0 },
    tropical = { deep = { 0.010, 0.115, 0.150 }, shallow = { 0.130, 0.470, 0.410 }, range = 9.0 },
    murky    = { deep = { 0.022, 0.038, 0.022 }, shallow = { 0.110, 0.160, 0.085 }, range = 4.5 },
    clear    = { deep = { 0.004, 0.038, 0.062 }, shallow = { 0.055, 0.225, 0.235 }, range = 10.0 },
}

-- Scroll speed (UV units per second) for each wave layer.
local waveSpeeds = {
    { 0.010,  0.008 },
    { -0.017, 0.011 },
    { 0.004, -0.003 },
}
local causticSpeed = { 0.006, 0.004 }

-- Reused each frame to avoid extra string work.
local waveOffsetNames = { "gWaveOffset1", "gWaveOffset2", "gWaveOffset3" }

--=====================================================================
-- State
--=====================================================================

local shaders = {}
local reflectionTexture
local screenW, screenH = guiGetScreenSize()
local startTick = getTickCount()
local frameCounter = 0
local nextEnvironmentUpdate = 0
local depthSupported = false

local floor, max, sqrt = math.floor, math.max, math.sqrt
local sin, cos, pi = math.sin, math.cos, math.pi

local function setValue(name, ...)
    for i = 1, #shaders do
        dxSetShaderValue(shaders[i].handle, name, ...)
    end
end

--=====================================================================
-- Setup
--=====================================================================

local function createReflectionTexture()
    if isElement(reflectionTexture) then
        destroyElement(reflectionTexture)
        reflectionTexture = nil
    end

    local divisor = config.reflectionDivisor[config.quality] or 4
    local w = max(64, floor(screenW / divisor))
    local h = max(64, floor(screenH / divisor))

    reflectionTexture = dxCreateScreenSource(w, h)
    if not reflectionTexture then return false end

    setValue("sReflection", reflectionTexture)
    return true
end

local function applyShaders()
    -- Only disable depth when MTA clearly reports it as unavailable. Some
    -- builds omit the field even when depth works.
    local status = dxGetStatus()
    local format = status and status.DepthBufferFormat
    depthSupported = (format ~= "unknown")

    local blended = dxCreateShader("fx/water.fx", 999, 0, false, "world")
    if not blended then
        outputDebugString("[water] shader creation failed", 1)
        return false
    end
    shaders[#shaders + 1] = { handle = blended, useDepth = depthSupported }

    for _, tex in ipairs(config.texturesBlended) do
        engineApplyShaderToWorldTexture(blended, tex)
    end

    if config.separateClearWater then
        local clear = dxCreateShader("fx/water.fx", 1000, 0, false, "world")
        if clear then
            shaders[#shaders + 1] = { handle = clear, useDepth = false }
            for _, tex in ipairs(config.texturesClear) do
                engineApplyShaderToWorldTexture(clear, tex)
            end
        end
    end

    if not depthSupported then
        outputDebugString("[water] depth buffer unavailable - shoreline blending disabled", 2)
    end
    return true
end

-- Toggle each costly shader feature for the selected quality level.
local function applyQualityGates()
    local q = config.quality
    setValue("gWaveLayer2", q > 0)
    setValue("gWaveLayer3", q > 1)
    setValue("gReflectionBlur", q > 0)
    setValue("gEnableCaustics", config.caustics and q > 1)
    setValue("gTraceReflection", config.traceReflections and q > 0)
end

local function uploadStaticValues()
    for name, value in pairs(params) do
        if type(value) == "table" then
            setValue(name, unpack(value))
        else
            setValue(name, value)
        end
    end

    applyQualityGates()
    setValue("sPixelSize", 1 / screenW, 1 / screenH)

    for i = 1, #shaders do
        dxSetShaderValue(shaders[i].handle, "useDepth", shaders[i].useDepth)
    end
end

--=====================================================================
-- Environment (sky, sun, fog) - refreshed a few times per second
--=====================================================================

local function updateEnvironment()
    local topR, topG, topB, botR, botG, botB = getSkyGradient()
    local top = { topR / 255, topG / 255, topB / 255 }
    local bot = { botR / 255, botG / 255, botB / 255 }

    setValue("gSkyColorTop", top[1], top[2], top[3])
    setValue("gSkyColorBottom", bot[1], bot[2], bot[3])
    setValue("gSkyColor", (top[1] + bot[1]) / 2, (top[2] + bot[2]) / 2, (top[3] + bot[3]) / 2)

    -- Follow a simple sunrise-to-sunset arc.
    local hour, minute = getTime()
    local dayT = ((hour + minute / 60) - 6) / 12   -- 0 at sunrise, 1 at sunset
    local angle = dayT * pi
    local elevation = sin(angle)

    local dirX, dirY, dirZ = cos(angle), 0.15, elevation
    local intensity = max(0, elevation)

    if intensity <= 0.01 then
        -- Keep a faint cool highlight at night.
        dirX, dirZ = -dirX, -dirZ
        intensity = 0.08
        setValue("gSunColor", 0.55, 0.65, 0.9)
    else
        local r, g, b = getSunColor()
        setValue("gSunColor", (r or 255) / 255, (g or 255) / 255, (b or 255) / 255)
    end

    -- Rain softens the highlight.
    intensity = intensity * (1 - 0.85 * (getRainLevel() or 0))

    local len = sqrt(dirX * dirX + dirY * dirY + dirZ * dirZ)
    setValue("gSunDirection", dirX / len, dirY / len, dirZ / len)
    setValue("gSunIntensity", intensity)

    setValue("gFarPlane", getFarClipDistance())
end

--=====================================================================
-- Per-frame
--=====================================================================

local function onRender()
    if #shaders == 0 then return end

    frameCounter = frameCounter + 1
    local now = getTickCount()

    if now >= nextEnvironmentUpdate then
        nextEnvironmentUpdate = now + config.environmentInterval
        updateEnvironment()
    end

    -- Keep offsets small so the waves stay smooth during long sessions.
    local elapsed = (now - startTick) / 1000
    for i = 1, 3 do
        local speed = waveSpeeds[i]
        setValue(waveOffsetNames[i], (elapsed * speed[1]) % 1, (elapsed * speed[2]) % 1)
    end
    setValue("gCausticOffset", (elapsed * causticSpeed[1]) % 1, (elapsed * causticSpeed[2]) % 1)

    -- Refresh only the reflection capture, not the texture binding.
    local interval = config.reflectionInterval[config.quality] or 1
    if reflectionTexture and frameCounter % interval == 0 then
        dxUpdateScreenSource(reflectionTexture, true)
    end

    local cx, cy, cz = getCameraMatrix()
    setValue("gCameraPosition", cx, cy, cz)
end

--=====================================================================
-- Init / teardown
--=====================================================================

local function init()
    if not applyShaders() then return end

    setValue("sWaterNormal", dxCreateTexture("images/water_normal.png"))
    if config.caustics then
        setValue("sWater", dxCreateTexture("images/water.jpg", "dxt5"))
    end

    createReflectionTexture()
    uploadStaticValues()
    updateEnvironment()

    addEventHandler("onClientHUDRender", root, onRender)
end

addEventHandler("onClientResourceStart", resourceRoot, init)

-- Screen sources do not survive a resolution change.
addEventHandler("onClientRestore", root, function(didClearRenderTargets)
    screenW, screenH = guiGetScreenSize()
    setValue("sPixelSize", 1 / screenW, 1 / screenH)
    createReflectionTexture()
end)

--=====================================================================
-- Runtime tuning
--=====================================================================

local function setQuality(_, level)
    level = tonumber(level)
    if not level or level < 0 or level > 2 then
        outputChatBox("Usage: /waterquality <0-2>", 255, 200, 0)
        return
    end
    config.quality = floor(level)
    applyQualityGates()
    createReflectionTexture()
    outputChatBox("Water quality set to " .. config.quality, 0, 255, 120)
end
addCommandHandler("waterquality", setQuality)

local function setParam(_, name, a, b, c)
    if not name or not params[name] then
        outputChatBox("Usage: /waterparam <name> <value> [g] [b]", 255, 200, 0)
        return
    end
    a, b, c = tonumber(a), tonumber(b), tonumber(c)
    if not a then return end

    if b and c then
        params[name] = { a, b, c }
        setValue(name, a, b, c)
    else
        params[name] = a
        setValue(name, a)
    end
    outputChatBox(name .. " updated", 0, 255, 120)
end
addCommandHandler("waterparam", setParam)

local function setPalette(_, name)
    local p = name and palettes[name:lower()]
    if not p then
        local names = {}
        for k in pairs(palettes) do names[#names + 1] = k end
        table.sort(names)
        outputChatBox("Usage: /waterpalette " .. table.concat(names, " | "), 255, 200, 0)
        return
    end
    params.gDeepWater       = p.deep
    params.gShallowWater    = p.shallow
    params.gDepthBlendRange = p.range
    setValue("gDeepWater", unpack(p.deep))
    setValue("gShallowWater", unpack(p.shallow))
    setValue("gDepthBlendRange", p.range)
    outputChatBox("Water palette: " .. name:lower(), 0, 255, 120)
end
addCommandHandler("waterpalette", setPalette)

addCommandHandler("waterssr", function(_, on)
    config.traceReflections = (on ~= "0" and on ~= "off")
    applyQualityGates()
    outputChatBox("Reflection ray march " ..
        (config.traceReflections and "on" or "off"), 0, 255, 120)
end)

addCommandHandler("waterdebug", function()
    local status = dxGetStatus()
    outputChatBox("--- water shader ---", 0, 200, 255)
    outputChatBox(("shaders applied: %d  quality: %d"):format(#shaders, config.quality))
    outputChatBox(("depth buffer: %s  (useDepth = %s)")
        :format(tostring(status and status.DepthBufferFormat), tostring(depthSupported)))
    outputChatBox(("reflection source: %s   ray march: %s"):format(
        isElement(reflectionTexture) and "ok" or "MISSING",
        tostring(config.traceReflections)))
end)
