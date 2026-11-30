--[[
    PZM_Logger.lua
    Author: SiaCatty

    Shared logging utility for the PZTheMutants framework.
]]

require "PZTheMutants/PZM_Core"

PZTheMutants.Logger =
    PZTheMutants.Logger or {}

local Logger = PZTheMutants.Logger

---@enum PZMLogLevel
Logger.Level = {
    OFF = 0,
    ERROR = 1,
    WARN = 2,
    INFO = 3,
    DEBUG = 4,
    TRACE = 5,
}

-- Change this single value to control framework logging.
---@type PZMLogLevel
Logger.level = Logger.Level.INFO

Logger.writeToConsole = true
Logger.writeToFile = false

local LOG_FILE_NAME = "PZTheMutants"

local levelNames = {
    [Logger.Level.ERROR] = "ERROR",
    [Logger.Level.WARN] = "WARN",
    [Logger.Level.INFO] = "INFO",
    [Logger.Level.DEBUG] = "DEBUG",
    [Logger.Level.TRACE] = "TRACE",
}


local function getExecutionSide()
    local server = isServer()
    local client = isClient()

    if server and client then
        return "HOST"
    end

    if server then
        return "SERVER"
    end

    if client then
        return "CLIENT"
    end

    return "SP"
end


local function formatMessage(message, ...)
    if select("#", ...) == 0 then
        return tostring(message)
    end

    local success, formattedMessage =
        pcall(
            string.format,
            tostring(message),
            ...
        )

    if success then
        return formattedMessage
    end

    return tostring(message)
        .. " [log format error: "
        .. tostring(formattedMessage)
        .. "]"
end


local function emit(level, source, message)
    local levelName = levelNames[level] or "UNKNOWN"
    local sourceName = source or "General"

    local line =
        "[PZTheMutants]"
        .. "[" .. getExecutionSide() .. "]"
        .. "[" .. levelName .. "]"
        .. "[" .. tostring(sourceName) .. "] "
        .. message

    if Logger.writeToConsole then
        print(line)
    end

    if Logger.writeToFile then
        writeLog(LOG_FILE_NAME, line)
    end
end


---@param level PZMLogLevel
---@return boolean
function Logger.setLevel(level)
    if type(level) ~= "number"
        or level ~= math.floor(level)
        or level < Logger.Level.OFF
        or level > Logger.Level.TRACE then
        return false
    end

    Logger.level = math.floor(level)
    return true
end


function Logger.isEnabled(level)
    if type(level) ~= "number"
        or type(Logger.level) ~= "number"
        or Logger.level == Logger.Level.OFF then
        return false
    end

    return level <= Logger.level
end


function Logger.log(level, source, message, ...)
    if not Logger.isEnabled(level) then
        return
    end

    emit(
        level,
        source,
        formatMessage(message, ...)
    )
end


function Logger.error(source, message, ...)
    Logger.log(
        Logger.Level.ERROR,
        source,
        message,
        ...
    )
end


function Logger.warn(source, message, ...)
    Logger.log(
        Logger.Level.WARN,
        source,
        message,
        ...
    )
end


function Logger.info(source, message, ...)
    Logger.log(
        Logger.Level.INFO,
        source,
        message,
        ...
    )
end


function Logger.debug(source, message, ...)
    Logger.log(
        Logger.Level.DEBUG,
        source,
        message,
        ...
    )
end


function Logger.trace(source, message, ...)
    Logger.log(
        Logger.Level.TRACE,
        source,
        message,
        ...
    )
end