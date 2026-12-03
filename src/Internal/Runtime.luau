--!strict
-- RunService checks for bundle selection.

local RunService = game:GetService("RunService")

local Runtime = {}

export type Facts = {
	IsServer: boolean,
	IsRunning: boolean,
	IsStudio: boolean,
}

export type Half = "Server" | "Client" | "Offline"

local installed: { IsServer: boolean?, IsRunning: boolean?, IsStudio: boolean? } = {}

function Runtime.Read(): Facts
	return {
		IsServer = if installed.IsServer ~= nil then installed.IsServer else RunService:IsServer(),
		IsRunning = if installed.IsRunning ~= nil then installed.IsRunning else RunService:IsRunning(),
		IsStudio = if installed.IsStudio ~= nil then installed.IsStudio else RunService:IsStudio(),
	}
end

function Runtime.Half(isRunningOption: boolean?): Half
	local facts = Runtime.Read()
	-- An explicit IsRunning selects only the live server or client.
	if isRunningOption ~= nil then
		return if facts.IsServer and isRunningOption == true then "Server" else "Client"
	end
	if not facts.IsServer then
		return "Client"
	elseif facts.IsRunning then
		return "Server"
	elseif facts.IsStudio then
		return "Client"
	end
	return "Offline"
end

-- Tests restore RunService with Reset.
function Runtime.Install(facts: { IsServer: boolean?, IsRunning: boolean?, IsStudio: boolean? })
	installed = table.clone(facts)
end

function Runtime.Reset()
	installed = {}
end

return Runtime
