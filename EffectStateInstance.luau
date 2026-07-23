--[[
an active skill for clients
thing to store effects and avoid errors
can resume effects for late clients if it should be persistent
]]

local player = game.Players.LocalPlayer

local S_RS = game:GetService("ReplicatedStorage")
local S_Run = game:GetService("RunService")

local services = S_RS.Services
local miscService = require(services.Misc)

local effectStateInstance = {}
effectStateInstance.__index = effectStateInstance

-- specifications of how an effect should spawn
export type SpawnConfig = {
	Properties: {[string]: any},
	WeldTo: "Root" | "LeftHand" | "RightHand",
	WeldOffset: CFrame?,
	Parent: Instance?
}

-- specifications of resuming sent from the server
export type ResumeParams = {
	StartTime: number,
	Duration: number,
	ResumeData: {[string]: any},
}

export type EffectStateInstance = {
	AssetToClone: Instance,
	OwnerClientBody: {},
	Id: number,
	Manager: {StateInstances: {[string]: EffectStateInstance}},
	SkillsetModule: {}?,
	SkillModule: {}?,
	StoredData: {[string]: any},
	Persistent: boolean,
	SpawnConfig: SpawnConfig,
	ActiveAsset: Instance,
	HasStarted: boolean,
	HasEnded: boolean,
	CleanupTime: number?, -- the amount of time it takes for an effect to be deleted while waiting for a fade out animation to play or something
	on_start: (asset: Instance, clientBody: {}, effectStateInstance: EffectStateInstance, skillModule: {}, skillsetModule: {}, startTime: number, any) -> nil?,
	on_end: (asset: Instance, clientBody: {}, effectStateInstance: EffectStateInstance, skillModule: {}, skillsetModule: {}, startTime: number, endTime: number, any) -> nil?,
	on_resume: (asset: Instance, clientBody: {}, effectStateInstance: EffectStateInstance, skillModule: {}, skillsetModule: {}, startTime: number, duration: number, now: number, resumeData: {[string]: any}) -> nil?,
	on_heartbeat: (asset: Instance, clientBody: {}, effectStateInstance: EffectStateInstance, skillModule: {}, skillsetModule: {}, startTime: number, dt: number) -> nil?,
	StartTime: number?;
	EndTime: number?;
	Delete_conn: RBXScriptConnection?;
	-- functions
	Start: (self: EffectStateInstance, any) -> nil,
	End: (self: EffectStateInstance, any) -> any,
	Resume: () -> nil,
	Destroy_on_heartbeat: (self: EffectStateInstance) -> nil,
	New_on_heartbeat: (self: EffectStateInstance, newFunc: (asset: Instance, clientBody: {}, effectStateInstance: EffectStateInstance, skillModule: {}, skillsetModule: {}, startTime: number, dt: number) -> nil) -> nil,
}


--[[
creates a new effect state instance, which is a way to handle modular effects instead of having them be one-shot
helps reduce errors
can help with skins or removal on death
if an effect is persistent, it is server owned and resumed on new clients who join.
passes extra params to :Start() or :Resume()

calls :Start(...) automatically.
if isResuming is true and there are resuming params then calls :Start(...) but skips on_start(...) and calls Resume(startTime: numver, duration: number, resumeData : {})
if isResuming is true that inherently skips the additional params {...}
]]
function effectStateInstance.New(
	assetToClone: Instance,
	ownerClientBody: {},
	id: number,
	manager: {StateInstances: {[string]: EffectStateInstance}},
	skillsetModule: {}?,
	skillModule: {}?,
	cleanupTime: number?,
	on_start: (asset: Instance, clientBody: {}, skillModule: {}, skillsetModule: {}, startTime: number, any) -> nil?,
	on_end: (asset: Instance, clientBody: {}, skillModule: {}, skillsetModule: {}, startTime: number, endTime: number, any) -> nil?,
	persistent: boolean?,
	on_resume: (asset: Instance, clientBody: {}, skillModule: {}, skillsetModule: {}, startTime: number, duration: number, now: number, resumeData: {[string]: any}) -> nil?,
	on_heartbeat: (asset: Instance, clientBody: {}, effectStateInstance: EffectStateInstance, skillModule: {}, skillsetModule: {}, startTime: number, dt: number) -> nil?,
	spawnConfig: SpawnConfig?,
	isResuming: boolean?,
	resumeParams: ResumeParams?,
	... -- only for start. if its resuming then it skips this data
)
	
	local newEffectStateInstance = {}
	
	newEffectStateInstance.AssetToClone = assetToClone -- in RS or something
	newEffectStateInstance.OwnerClientBody = ownerClientBody
	newEffectStateInstance.Id = id
	newEffectStateInstance.SkillsetModule = skillsetModule or nil
	newEffectStateInstance.SkillModule = skillModule or nil
	newEffectStateInstance.Persistent = persistent or false
	newEffectStateInstance.SpawnConfig = spawnConfig or {}
	newEffectStateInstance.Manager = manager
	newEffectStateInstance.StoredData = {}
	
	newEffectStateInstance.ActiveAsset = nil -- the asset in use
	newEffectStateInstance.HasStarted = false
	newEffectStateInstance.HasEnded = false
	newEffectStateInstance.CleanupTime = cleanupTime or 0
	
	newEffectStateInstance.on_start = on_start or function() end
	newEffectStateInstance.on_end = on_end or function() end
	newEffectStateInstance.on_resume = (persistent and on_resume) and on_resume or function() end
	newEffectStateInstance.on_heartbeat = on_heartbeat or function() end
	
	newEffectStateInstance.Delete_conn = nil 
	newEffectStateInstance.Values = {}
	
	setmetatable(newEffectStateInstance, effectStateInstance)
	-- call start
	newEffectStateInstance:Start(isResuming, ...)
	newEffectStateInstance.HasStarted = true
	
	-- resume if available
	if isResuming and resumeParams then
		print("| Calling :Resume() from newEffectStateInstance.New()")
		newEffectStateInstance:Resume(resumeParams.StartTime, resumeParams.Duration, resumeParams.ResumeData)
		newEffectStateInstance.HasResumed = true
	end
	
	return newEffectStateInstance
end

--[[
removes the instance CLASS
does NOT fire on_end
DOES remove the asset destroying conn and the instances
wehever instances are stored should be a weak table to auto remove the indexes
]]
function effectStateInstance:Destroy()
	
	if self.Delete_conn then
		self.Delete_conn:Disconnect()
	end
	
	self.Manager.StateInstances[self.Id] = nil
	
	-- wait until cleanupTime is over to remove the instance fully but it should be removed from manager at this point
	task.delay(self.CleanupTime, function()
		--print("Awaiting cleanup to destroy effectStateInstance's instance")
		if self.ActiveAsset then
			self.ActiveAsset:Destroy()
			self.ActiveAsset = nil
		end
		--print("deleted instance: ", self.AssetToClone.Name, self.Id)
	end)
	
	setmetatable(self, nil)
end

--[[
this runs when .New() is called. calls .on_start() too
makes the asset object and parents it
the params sent here will be send to .on_start()
]]
function effectStateInstance:Start(isResuming: boolean?, ...)
	if self.HasStarted then warn("Effect has already started!!!") return end
	
	local spawnConfig: SpawnConfig = self.SpawnConfig
	
	local asset = self.AssetToClone:Clone()
	
	--[[
		handle params
	]]
	
	-- properties
	for propertyName: string, propertyValue: any in pairs(spawnConfig.Properties or {}) do
		asset[propertyName] = propertyValue
	end
	
	-- parenting
	asset.Parent = spawnConfig.Parent or workspace.FX
	
	self.ActiveAsset = asset
	
	-- DO WELD STUFF HERE
	if spawnConfig.WeldTo then
		if spawnConfig.WeldTo == "Root" then
			miscService:WeldToRoot(asset, self.OwnerClientBody.Character, spawnConfig.WeldOffset, true)
		elseif spawnConfig.WeldTo == "RightHand" then
			miscService:WeldToHand(asset, self.OwnerClientBody.Character, "Right", spawnConfig.WeldOffset, true)
		elseif spawnConfig.WeldTo == "Leftand" then
			miscService:WeldToHand(asset, self.OwnerClientBody.Character, "Left", spawnConfig.WeldOffset, true)
		else
			warn("Can not weld state effect because given WeldTo value is not accepted. Wanted 'Root' | 'LeftHand' | 'RightHand', got", spawnConfig.WeldTo)
		end
	else
		
	end
	
	-- create connection so this object automatically deletes when the asset is destroyed
	self.Delete_conn = self.ActiveAsset.Destroying:Connect(function()
		self:End()
	end)
	
	self.StartTime = workspace:GetServerTimeNow()
	
	-- only if effect isnt being resumed
	if not isResuming then
		self.on_start(self.ActiveAsset, self.OwnerClientBody, self, self.SkillModule, self.SkillsetModule, self.StartTime, ...)
	end
	
end

--[[
deletes the active asset (after cleanupTime is over)
calls on_end()
deletes this class
uses the params given as arguments for on_end()
]]
function effectStateInstance:End(...)
	
	if self.HasEnded then warn("Effect has already ended!!!") return end
	self.HasEnded = true
	
	self.EndTime = workspace:GetServerTimeNow()
	self.on_end(self.ActiveAsset, self.OwnerClientBody, self, self.SkillsetModule, self.SkillModule, self.StartTime, self.EndTime, ...)
	
	-- die
	self:Destroy()
	
end


--[[
calls .on_resume with the correct params
]]
function effectStateInstance:Resume(startTime: number, duration: number, resumeData: {[string]: any})
	
	-- if client latency causes them to miss the effect duration oh well. automatically calls end() BUT WITH NO PARAMS
	local now = workspace:GetServerTimeNow()
	if (now - startTime) >= duration then
		print("Client Latency caused resume function to miss the duration by ", now - startTime)
		self:End()
		return
	end
	
	print("| Resuming Instance for", player.Name, ":", self.AssetToClone.Name)
	-- call!!
	self.on_resume(self.ActiveAsset, self.OwnerClientBody, self, self.SkillModule, self.SkillsetModule, startTime, duration, now, resumeData)
	
end

-- sets the new on_heartbeat function. calls :Destroy_on_heartbeat() first
function effectStateInstance:New_on_heartbeat(newFunc: (asset: Instance, clientBody: {}, effectStateInstance: EffectStateInstance, skillModule: {}, skillsetModule: {}, startTime: number, dt: number) -> nil)
	self:Destroy_on_heartbeat() -- isnt actually necessary lol
	self.on_heartbeat  = newFunc
end

--[[
removes the current on_heartbeat() function
]]
function effectStateInstance:Destroy_on_heartbeat()
	self.on_heartbeat = function() end
end


return effectStateInstance
