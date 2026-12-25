--!strict

type LifecycleObject = {
	Name: string,
	[any]: any,
}

local Lifecycle = {}

local function getSortedObjects(objects: { [string]: LifecycleObject }): { LifecycleObject }
	local names = {}

	for name in objects do
		table.insert(names, name)
	end

	table.sort(names)

	local sortedObjects = table.create(#names)
	for _, name in names do
		table.insert(sortedObjects, objects[name])
	end

	return sortedObjects
end

function Lifecycle.Run(
	objects: { [string]: LifecycleObject },
	methodName: string,
	objectKind: string,
	Promise: any
): any
	local phasePromises = {}

	for _, object in getSortedObjects(objects) do
		local lifecycleMethod = object[methodName]
		if type(lifecycleMethod) ~= "function" then
			continue
		end

		table.insert(
			phasePromises,
			Promise.try(function()
				debug.setmemorycategory(object.Name)
				return lifecycleMethod(object)
			end):catch(function(reason)
				return Promise.reject(
					`[Nerve] {objectKind} "{object.Name}" failed during {methodName}: {tostring(reason)}`
				)
			end)
		)
	end

	return Promise.all(phasePromises)
end

local SCHEDULE_HOOKS = table.freeze({
	{ Method = "NervePreRender", Phase = "PreRender" },
	{ Method = "NervePreAnimation", Phase = "PreAnimation" },
	{ Method = "NervePreSimulation", Phase = "PreSimulation" },
	{ Method = "NervePostSimulation", Phase = "PostSimulation" },
	{ Method = "NerveStep", Phase = "PostSimulation" },
})

function Lifecycle.BindScheduled(objects: { [string]: LifecycleObject }, scheduler: any, objectKind: string): { any }
	local handles = {}

	for _, object in getSortedObjects(objects) do
		local stepConfig = if type(object.StepConfig) == "table" then object.StepConfig else nil
		for _, hook in SCHEDULE_HOOKS do
			local stepMethod = object[hook.Method]
			if type(stepMethod) ~= "function" then
				continue
			end

			local hookConfig = if stepConfig then (stepConfig[hook.Method] or stepConfig[hook.Phase]) else nil
			local priority = if type(hookConfig) == "table" and hookConfig.Priority ~= nil
				then hookConfig.Priority
				else object.StepPriority
			local interval = if type(hookConfig) == "table" and hookConfig.Interval ~= nil
				then hookConfig.Interval
				else object.StepInterval
			local stagger = if type(hookConfig) == "table" and hookConfig.Stagger ~= nil
				then hookConfig.Stagger
				else object.StepStagger
			local renderPriority = if type(hookConfig) == "table" and hookConfig.RenderPriority ~= nil
				then hookConfig.RenderPriority
				else (if hook.Phase == "PreRender" then object.RenderPriority else nil)
			local mode = if type(hookConfig) == "table" and hookConfig.Mode ~= nil
				then hookConfig.Mode
				else object.StepMode
			local rate = if type(hookConfig) == "table" and hookConfig.Rate ~= nil
				then hookConfig.Rate
				else object.StepRate
			local minRate = if type(hookConfig) == "table" and hookConfig.MinRate ~= nil
				then hookConfig.MinRate
				else object.StepMinRate
			local minInterval = if type(hookConfig) == "table" then hookConfig.MinInterval else nil
			local maxInterval = if type(hookConfig) == "table" then hookConfig.MaxInterval else nil
			local budgetMs = if type(hookConfig) == "table" then hookConfig.BudgetMs else nil
			local maxCatchUp = if type(hookConfig) == "table" then hookConfig.MaxCatchUp else nil

			local ok, handleOrErr = pcall(function()
				return scheduler:Schedule({
					Name = `{object.Name}.{hook.Method}`,
					Phase = hook.Phase,
					Mode = mode,
					Priority = priority,
					RenderPriority = renderPriority,
					Rate = rate,
					MinRate = minRate,
					Interval = interval,
					MinInterval = minInterval,
					MaxInterval = maxInterval,
					BudgetMs = budgetMs,
					Stagger = stagger,
					MaxCatchUp = maxCatchUp,
					Callback = function(dt: number, elapsed: number)
						stepMethod(object, dt, elapsed)
					end,
				})
			end)
			if not ok then
				error(`[Nerve] {objectKind} "{object.Name}" failed to bind {hook.Method}: {tostring(handleOrErr)}`, 2)
			end
			table.insert(handles, handleOrErr)
		end
	end

	return handles
end

return table.freeze(Lifecycle)
