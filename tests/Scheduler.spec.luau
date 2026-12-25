--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Nerve = ReplicatedStorage.Nerve
local Lifecycle = require(Nerve.Lifecycle)
local Scheduler = require(Nerve.Scheduler)

return function()
	local now = 10
	local connectedPhases: { [string]: number } = {}
	local disconnectedPhases: { [string]: number } = {}
	local boundRenderSteps: { [string]: number } = {}
	local unboundRenderSteps: { [string]: number } = {}
	local recordedErrors: { string } = {}

	local function makeDriver(isClient: boolean)
		return {
			IsClient = isClient,
			IsServer = not isClient,
			Clock = function()
				return now
			end,
			ConnectPhase = function(phase: Scheduler.PhaseName)
				connectedPhases[phase] = (connectedPhases[phase] or 0) + 1
				return {
					Disconnect = function()
						disconnectedPhases[phase] = (disconnectedPhases[phase] or 0) + 1
					end,
				}
			end,
			BindRenderStep = function(bindingName: string, renderPriority: number)
				boundRenderSteps[bindingName] = renderPriority
			end,
			UnbindRenderStep = function(bindingName: string)
				unboundRenderSteps[bindingName] = (unboundRenderSteps[bindingName] or 0) + 1
			end,
			OnError = function(taskName: string, phase: Scheduler.PhaseName, err: string)
				table.insert(recordedErrors, `{taskName}:{phase}:{err}`)
			end,
			ErrorThrottleSeconds = 5,
			EnableProfiler = false,
		}
	end

	-- 1. Server scheduler rejects client-only PreRender phase
	local serverSched = Scheduler.New(makeDriver(false))
	local okPreRender = pcall(function()
		serverSched:Schedule({
			Name = "BadServerRender",
			Phase = "PreRender",
			Callback = function() end,
		})
	end)
	assert(not okPreRender, "Server scheduler must reject PreRender tasks")

	-- 2. Single connection per phase + deterministic priority and name ordering
	local order = {}
	local hLate = serverSched:Schedule({
		Name = "Late",
		Phase = "Heartbeat", -- legacy alias for PostSimulation
		Priority = 600,
		Callback = function(dt)
			table.insert(order, `Late:{dt}`)
		end,
	})
	local hEarlyB = serverSched:Schedule({
		Name = "EarlyB",
		Phase = "PostSimulation",
		Priority = 100,
		Callback = function()
			table.insert(order, "EarlyB")
		end,
	})
	local hEarlyA = serverSched:Schedule({
		Name = "EarlyA",
		Phase = "PostSimulation",
		Priority = 100,
		Callback = function()
			table.insert(order, "EarlyA")
		end,
	})

	assert(
		connectedPhases.PostSimulation == 1,
		`Expected exactly 1 PostSimulation connection, got {tostring(connectedPhases.PostSimulation)}`
	)

	serverSched:Step("PostSimulation", 0.05)
	assert(
		#order == 3 and order[1] == "EarlyA" and order[2] == "EarlyB" and order[3] == "Late:0.05",
		`Unexpected order: {table.concat(order, ", ")}`
	)

	-- 3. Pause / resume and lazy teardown when last task disconnects
	table.clear(order)
	hEarlyB:Pause()
	serverSched:Step("PostSimulation", 0.05)
	assert(#order == 2 and order[1] == "EarlyA" and order[2] == "Late:0.05", "Paused task must not execute")
	hEarlyB:Resume()

	hEarlyA:Disconnect()
	hEarlyB:Destroy()
	hLate:Disconnect()
	assert(disconnectedPhases.PostSimulation == 1, "Empty phase bucket must disconnect its backing RunService signal")

	-- 4. Interval, stagger, and single-tick catch-up behavior
	local intervalCalls = {}
	local hInterval = serverSched:Every(0.25, "PeriodicTick", function(dt)
		table.insert(intervalCalls, dt)
	end, { Stagger = 0.1 })

	serverSched:Step("PostSimulation", 0.1)
	assert(#intervalCalls == 0, "Staggered interval task should wait until stagger + interval elapse")
	serverSched:Step("PostSimulation", 0.2)
	assert(#intervalCalls == 0, "Interval task must not fire before interval")
	serverSched:Step("PostSimulation", 0.1)
	assert(
		#intervalCalls == 1 and math.abs(intervalCalls[1] - 0.3) < 1e-6,
		"Interval task should receive accumulated dt"
	)
	hInterval:Disconnect()

	-- 5. Error isolation + throttling
	local healthyRan = 0
	local hBroken = serverSched:Schedule({
		Name = "BrokenTask",
		Priority = 10,
		Callback = function()
			error("boom")
		end,
	})
	local hHealthy = serverSched:Schedule({
		Name = "HealthyTask",
		Priority = 20,
		Callback = function()
			healthyRan += 1
		end,
	})

	serverSched:Step("PostSimulation", 0.016)
	now += 1
	serverSched:Step("PostSimulation", 0.016)
	now += 6
	serverSched:Step("PostSimulation", 0.016)

	assert(healthyRan == 3, `Erroring task must not block sibling tasks; healthyRan={healthyRan}`)
	assert(#recordedErrors == 2, `Expected throttled errors (2), got {#recordedErrors}`)
	assert(
		string.find(recordedErrors[2], "+1 suppressed", 1, true) ~= nil,
		`Expected suppressed count in second error, got {recordedErrors[2]}`
	)
	hBroken:Disconnect()
	hHealthy:Disconnect()

	-- 6. Client scheduler: shared BindToRenderStep bucket per RenderPriority + Lifecycle.BindScheduled
	local clientSched = Scheduler.New(makeDriver(true))
	local clientLog = {}

	local handles = Lifecycle.BindScheduled({
		Cam = {
			Name = "Cam",
			StepConfig = {
				NervePreRender = { Priority = 200, RenderPriority = 200 },
			},
			NervePreRender = function(_, dt)
				table.insert(clientLog, `Cam:{dt}`)
			end,
		},
		Hud = {
			Name = "Hud",
			StepConfig = {
				NervePreRender = { Priority = 250, RenderPriority = 200 },
			},
			NervePreRender = function(_, dt)
				table.insert(clientLog, `Hud:{dt}`)
			end,
		},
	}, clientSched, "controller")

	assert(#handles == 2, "Expected two lifecycle-bound scheduler handles")
	assert(boundRenderSteps["Nerve.Scheduler.RenderStep.200"] == 200, "Expected single shared RenderStep bucket")
	clientSched:Step("PreRender", 0.016, 200)
	assert(#clientLog == 2 and clientLog[1] == "Cam:0.016" and clientLog[2] == "Hud:0.016", "Bucket order mismatch")

	local stats = clientSched:GetStats()
	assert(stats.Realm == "Client" and stats.ActiveTasks == 2 and stats.RenderBuckets == 1, "Unexpected client stats")

	-- 7. Adaptive, Unreliable, Budgeted, and Rate (Hz) modes
	local adaptiveRuns = 0
	local adaptiveHandle = clientSched:Schedule({
		Name = "AdaptiveFx",
		Phase = "PostSimulation",
		Mode = Scheduler.Mode.Adaptive,
		MinInterval = 0.05,
		MaxInterval = 0.25,
		TargetFrameMs = 16.67,
		Callback = function()
			adaptiveRuns += 1
		end,
	})
	-- Healthy 60Hz frames: should fire at ~0.05s
	for _ = 1, 4 do
		clientSched:Step("PostSimulation", 0.016)
	end
	assert(adaptiveRuns >= 1, `Adaptive task should run at MinInterval when healthy; runs={adaptiveRuns}`)
	local runsBeforeSpike = adaptiveRuns
	-- Heavy 60ms frame spikes: effective interval scales up toward MaxInterval (0.25s)
	clientSched:Step("PostSimulation", 0.06)
	clientSched:Step("PostSimulation", 0.06)
	local adaptiveStats = clientSched:GetStats()
	local foundAdaptive = nil
	for _, entry in adaptiveStats.Tasks do
		if entry.Name == "AdaptiveFx" then
			foundAdaptive = entry
			break
		end
	end
	assert(
		foundAdaptive ~= nil and foundAdaptive.EffectiveInterval > 0.05,
		"Adaptive interval must scale up under load"
	)
	assert(adaptiveRuns >= runsBeforeSpike, "Adaptive runs counter must stay monotonic")
	adaptiveHandle:Disconnect()

	-- Unreliable mode: drops frames when dt exceeds threshold, honors MaxConsecutiveDrops
	local unreliableRuns = 0
	local unreliableHandle = clientSched:Schedule({
		Name = "CosmeticRipple",
		Phase = "PostSimulation",
		Mode = Scheduler.Mode.Unreliable,
		DropDtThreshold = 0.03,
		MaxConsecutiveDrops = 2,
		Callback = function()
			unreliableRuns += 1
		end,
	})
	clientSched:Step("PostSimulation", 0.05) -- dropped #1
	clientSched:Step("PostSimulation", 0.05) -- dropped #2
	assert(unreliableRuns == 0, "Unreliable task must drop frames above DropDtThreshold")
	clientSched:Step("PostSimulation", 0.05) -- hits MaxConsecutiveDrops=2, forced run
	assert(unreliableRuns == 1, "Unreliable task must honor MaxConsecutiveDrops cap")
	unreliableHandle:Disconnect()

	-- Budgeted mode: round-robin cooperative execution within phase BudgetMs
	local budgetOrder = {}
	local b1 = clientSched:Schedule({
		Name = "BgA",
		Phase = "PostSimulation",
		Mode = Scheduler.Mode.Budgeted,
		BudgetMs = 2,
		Callback = function()
			table.insert(budgetOrder, "A")
			now += 0.003 -- exceeds 2ms budget so BgB defers to next frame
		end,
	})
	local b2 = clientSched:Schedule({
		Name = "BgB",
		Phase = "PostSimulation",
		Mode = Scheduler.Mode.Budgeted,
		BudgetMs = 2,
		Callback = function()
			table.insert(budgetOrder, "B")
			now += 0.003
		end,
	})
	clientSched:Step("PostSimulation", 0.016)
	clientSched:Step("PostSimulation", 0.016)
	assert(
		#budgetOrder == 2 and budgetOrder[1] == "A" and budgetOrder[2] == "B",
		"Budgeted tasks must round-robin fairly"
	)
	b1:Disconnect()
	b2:Disconnect()

	-- 8. Zero-overhead Dormant tasks + Group pause/resume + automatic idle connection teardown
	local dormantRuns = 0
	local preConnBefore = connectedPhases.PreAnimation or 0
	local preDiscBefore = disconnectedPhases.PreAnimation or 0
	local hDormant = clientSched:Schedule({
		Name = "IdleFeature",
		Group = "WaterFx",
		Phase = "PreAnimation",
		Dormant = true,
		Callback = function()
			dormantRuns += 1
		end,
	})
	assert(hDormant:IsDormant() and not hDormant:IsActive(), "Dormant task must start dormant")
	assert(
		(connectedPhases.PreAnimation or 0) == preConnBefore,
		"Starting dormant must NOT bind a RunService connection"
	)
	clientSched:Step("PreAnimation", 0.016)
	assert(dormantRuns == 0, "Dormant task must not execute")

	-- Resume via group wakes task and lazily connects PreAnimation
	local resumedCount = clientSched:ResumeGroup("WaterFx")
	assert(resumedCount == 1 and hDormant:IsActive(), "ResumeGroup must wake dormant tasks")
	assert((connectedPhases.PreAnimation or 0) == preConnBefore + 1, "Waking task must bind PreAnimation")
	clientSched:Step("PreAnimation", 0.016)
	assert(dormantRuns == 1, "Resumed task must run")

	-- Pause via group tears down idle PreAnimation connection automatically
	clientSched:PauseGroup("WaterFx")
	assert(hDormant:IsDormant(), "PauseGroup must return task to dormant state")
	assert(
		(disconnectedPhases.PreAnimation or 0) == preDiscBefore + 1,
		"Pausing last active task in a phase must disconnect its RunService signal"
	)
	hDormant:Disconnect()

	clientSched:Destroy()
	assert(unboundRenderSteps["Nerve.Scheduler.RenderStep.200"] == 1, "Destroy must unbind render step buckets")
	serverSched:Destroy()
end
