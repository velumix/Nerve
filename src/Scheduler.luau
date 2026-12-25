--!strict

local RunService: any = if typeof(game) == "Instance" then game:GetService("RunService") else nil

--[=[
	@type PhaseName "PreRender" | "PreAnimation" | "PreSimulation" | "PostSimulation"
	@within Scheduler

	Canonical frame phases managed by the Nerve scheduler.
]=]
export type PhaseName = "PreRender" | "PreAnimation" | "PreSimulation" | "PostSimulation"

--[=[
	@type PhaseInput PhaseName | "RenderStepped" | "Stepped" | "Heartbeat"
	@within Scheduler

	Canonical phase names plus legacy RunService aliases accepted by `Schedule`.
]=]
export type PhaseInput = PhaseName | "RenderStepped" | "Stepped" | "Heartbeat"

--[=[
	@type StepCallback (dt: number, elapsed: number) -> ()
	@within Scheduler
]=]
export type StepCallback = (dt: number, elapsed: number) -> ()

--[=[
	@interface TaskConfig
	.Name string -- Unique or descriptive identifier used for ordering, profiling, and diagnostics.
	.Callback StepCallback -- Function invoked on each scheduled step.
	.Phase PhaseInput? -- Frame phase (defaults to `"PostSimulation"`).
	.Priority number? -- Deterministic execution order within the phase (lower runs first, defaults to `500`).
	.RenderPriority number? -- Optional `Enum.RenderPriority` bucket for client `"PreRender"` tasks bound via `BindToRenderStep`.
	.Interval number? -- Optional minimum seconds between invocations (`nil` or `0` runs every frame).
	.Stagger number? -- Optional initial delay offset in seconds before the first interval tick.
	.MaxCatchUp number? -- Maximum interval ticks executed per frame (defaults to `1`).
	.Enabled boolean? -- Starts active when `true` or `nil`; starts paused when `false`.
	@within Scheduler
]=]
export type TaskConfig = {
	Name: string,
	Callback: StepCallback,
	Phase: PhaseInput?,
	Priority: number?,
	RenderPriority: number?,
	Interval: number?,
	Stagger: number?,
	MaxCatchUp: number?,
	Enabled: boolean?,
}

--[=[
	@interface TaskHandle
	.Name string
	.Phase PhaseName
	.Priority number
	.RenderPriority number?
	@within Scheduler

	Handle returned by `Schedule` to pause, resume, reconfigure, or disconnect a
	scheduled task. Exposes both `Disconnect` and `Destroy` for `Trove`
	compatibility.
]=]
export type TaskHandle = {
	Name: string,
	Phase: PhaseName,
	Priority: number,
	RenderPriority: number?,
	Pause: (self: TaskHandle) -> (),
	Resume: (self: TaskHandle) -> (),
	SetInterval: (self: TaskHandle, interval: number?) -> (),
	SetPriority: (self: TaskHandle, priority: number) -> (),
	IsActive: (self: TaskHandle) -> boolean,
	IsPaused: (self: TaskHandle) -> boolean,
	Disconnect: (self: TaskHandle) -> (),
	Destroy: (self: TaskHandle) -> (),
}

export type TaskStats = {
	Name: string,
	Phase: PhaseName,
	Priority: number,
	RenderPriority: number?,
	Interval: number,
	Paused: boolean,
	Runs: number,
	Errors: number,
	LastDurationMs: number,
	PeakDurationMs: number,
	AverageDurationMs: number,
}

export type SchedulerStats = {
	Realm: "Client" | "Server",
	ActiveTasks: number,
	PausedTasks: number,
	PhaseConnections: number,
	RenderBuckets: number,
	TotalSteps: number,
	TotalErrors: number,
	Tasks: { TaskStats },
}

export type PhaseConnection = {
	Disconnect: (self: any) -> (),
}

export type SchedulerDriverOptions = {
	IsClient: boolean?,
	IsServer: boolean?,
	Clock: (() -> number)?,
	ConnectPhase: ((phase: PhaseName, callback: (dt: number) -> ()) -> PhaseConnection)?,
	BindRenderStep: ((bindingName: string, renderPriority: number, callback: (dt: number) -> ()) -> ())?,
	UnbindRenderStep: ((bindingName: string) -> ())?,
	OnError: ((taskName: string, phase: PhaseName, err: string) -> ())?,
	ErrorThrottleSeconds: number?,
	EnableProfiler: boolean?,
}

type TaskRecord = {
	Id: number,
	Name: string,
	Phase: PhaseName,
	Priority: number,
	RenderPriority: number?,
	Interval: number,
	MaxCatchUp: number,
	Accumulator: number,
	StaggerRemaining: number,
	Elapsed: number,
	Callback: StepCallback,
	Paused: boolean,
	Disconnected: boolean,
	ProfileLabel: string,
	Runs: number,
	Errors: number,
	TotalDurationSec: number,
	LastDurationSec: number,
	PeakDurationSec: number,
	LastErrorClock: number,
	SuppressedErrors: number,
	Handle: TaskHandle?,
}

type BucketState = {
	Key: string,
	Phase: PhaseName,
	RenderPriority: number?,
	BindingName: string?,
	Connection: PhaseConnection?,
	Tasks: { TaskRecord },
	Dirty: boolean,
	Stepping: boolean,
	PendingRemovals: boolean,
}

local PHASE_ALIASES: { [string]: PhaseName } = {
	PreRender = "PreRender",
	RenderStepped = "PreRender",
	PreAnimation = "PreAnimation",
	PreSimulation = "PreSimulation",
	Stepped = "PreSimulation",
	PostSimulation = "PostSimulation",
	Heartbeat = "PostSimulation",
}

local PRIORITY_PRESETS = table.freeze({
	First = 0,
	Input = 100,
	Camera = 200,
	Character = 300,
	Vehicle = 400,
	Simulation = 500,
	Default = 500,
	World = 600,
	UI = 700,
	Background = 900,
	Last = 1000,
})

local PHASE_NAMES = table.freeze({
	PreRender = "PreRender" :: PhaseName,
	PreAnimation = "PreAnimation" :: PhaseName,
	PreSimulation = "PreSimulation" :: PhaseName,
	PostSimulation = "PostSimulation" :: PhaseName,
})

local DEFAULT_ERROR_THROTTLE_SECONDS = 5

local function normalizePhase(phaseInput: PhaseInput?): PhaseName
	if phaseInput == nil then
		return "PostSimulation"
	end
	assert(type(phaseInput) == "string", `Scheduler phase must be a string; got {typeof(phaseInput)}`)
	local canonical = PHASE_ALIASES[phaseInput]
	assert(
		canonical ~= nil,
		`Unknown Scheduler phase "{phaseInput}". Expected PreRender, PreAnimation, PreSimulation, or PostSimulation`
	)
	return canonical
end

local function makeBucketKey(phase: PhaseName, renderPriority: number?): string
	if renderPriority ~= nil then
		return `{phase}:{renderPriority}`
	end
	return phase
end

local function compareTasks(left: TaskRecord, right: TaskRecord): boolean
	if left.Priority ~= right.Priority then
		return left.Priority < right.Priority
	end
	if left.Name ~= right.Name then
		return left.Name < right.Name
	end
	return left.Id < right.Id
end

local function defaultConnectPhase(phase: PhaseName, callback: (dt: number) -> ()): PhaseConnection
	if phase == "PreRender" then
		return RunService.PreRender:Connect(callback)
	elseif phase == "PreAnimation" then
		return RunService.PreAnimation:Connect(callback)
	elseif phase == "PreSimulation" then
		return RunService.PreSimulation:Connect(callback)
	elseif phase == "PostSimulation" then
		return RunService.PostSimulation:Connect(callback)
	end
	error(`Unsupported RunService phase "{phase}"`)
end

local function defaultBindRenderStep(bindingName: string, renderPriority: number, callback: (dt: number) -> ())
	RunService:BindToRenderStep(bindingName, renderPriority, callback)
end

local function defaultUnbindRenderStep(bindingName: string)
	pcall(function()
		RunService:UnbindFromRenderStep(bindingName)
	end)
end

local function defaultErrorHandler(taskName: string, phase: PhaseName, err: string)
	warn(`[Nerve.Scheduler] Task "{taskName}" failed in {phase}: {err}`)
end

--[=[
	@class Scheduler
	@server
	@client

	Centralized frame-phase task scheduler for Nerve services and controllers.
	Replaces scattered `RunService` connections and `while task.wait(...)` loops
	with one lazily bound connection per active phase (or `RenderPriority`
	bucket), deterministic priority ordering, built-in interval throttling,
	per-task error isolation, and profiling telemetry.
]=]
local Scheduler = {}
Scheduler.__index = Scheduler
Scheduler.Phase = PHASE_NAMES
Scheduler.Priority = PRIORITY_PRESETS

export type SchedulerInstance = typeof(setmetatable(
	{} :: {
		_isClient: boolean,
		_isServer: boolean,
		_clock: () -> number,
		_connectPhase: (phase: PhaseName, callback: (dt: number) -> ()) -> PhaseConnection,
		_bindRenderStep: (bindingName: string, renderPriority: number, callback: (dt: number) -> ()) -> (),
		_unbindRenderStep: (bindingName: string) -> (),
		_onError: (taskName: string, phase: PhaseName, err: string) -> (),
		_errorThrottleSeconds: number,
		_enableProfiler: boolean,
		_nextTaskId: number,
		_buckets: { [string]: BucketState },
		_tasksById: { [number]: TaskRecord },
		_totalSteps: number,
		_totalErrors: number,
		_destroyed: boolean,
	},
	Scheduler
))

local function resolveRealm(options: SchedulerDriverOptions?): (boolean, boolean)
	if options and (options.IsClient ~= nil or options.IsServer ~= nil) then
		local isClient = options.IsClient == true
		local isServer = if options.IsServer ~= nil then options.IsServer == true else not isClient
		return isClient, isServer
	end
	if RunService ~= nil then
		return RunService:IsClient(), RunService:IsServer()
	end
	return false, true
end

--[=[
	Creates an isolated scheduler instance. Primarily used internally by
	`NerveServer` / `NerveClient` and by deterministic unit tests.

	@param options SchedulerDriverOptions?
	@return SchedulerInstance
]=]
function Scheduler.New(options: SchedulerDriverOptions?): SchedulerInstance
	local opts = options or {} :: SchedulerDriverOptions
	local isClient, isServer = resolveRealm(opts)
	local hasProfiler = type(debug) == "table"
		and type(debug.profilebegin) == "function"
		and type(debug.profileend) == "function"

	local self = setmetatable({
		_isClient = isClient,
		_isServer = isServer,
		_clock = opts.Clock or os.clock,
		_connectPhase = opts.ConnectPhase or defaultConnectPhase,
		_bindRenderStep = opts.BindRenderStep or defaultBindRenderStep,
		_unbindRenderStep = opts.UnbindRenderStep or defaultUnbindRenderStep,
		_onError = opts.OnError or defaultErrorHandler,
		_errorThrottleSeconds = if opts.ErrorThrottleSeconds ~= nil
			then math.max(0, opts.ErrorThrottleSeconds)
			else DEFAULT_ERROR_THROTTLE_SECONDS,
		_enableProfiler = if opts.EnableProfiler ~= nil then opts.EnableProfiler else hasProfiler,
		_nextTaskId = 0,
		_buckets = {} :: { [string]: BucketState },
		_tasksById = {} :: { [number]: TaskRecord },
		_totalSteps = 0,
		_totalErrors = 0,
		_destroyed = false,
	}, Scheduler)

	return self
end

function Scheduler._ensureBucket(self: SchedulerInstance, phase: PhaseName, renderPriority: number?): BucketState
	local key = makeBucketKey(phase, renderPriority)
	local existing = self._buckets[key]
	if existing then
		return existing
	end

	local bucket: BucketState = {
		Key = key,
		Phase = phase,
		RenderPriority = renderPriority,
		BindingName = nil,
		Connection = nil,
		Tasks = {},
		Dirty = false,
		Stepping = false,
		PendingRemovals = false,
	}
	self._buckets[key] = bucket

	if renderPriority ~= nil then
		local bindingName = `Nerve.Scheduler.RenderStep.{renderPriority}`
		bucket.BindingName = bindingName
		self._bindRenderStep(bindingName, renderPriority, function(dt: number)
			self:_stepBucket(bucket, dt)
		end)
	else
		bucket.Connection = self._connectPhase(phase, function(dt: number)
			self:_stepBucket(bucket, dt)
		end)
	end

	return bucket
end

function Scheduler._teardownBucketIfEmpty(self: SchedulerInstance, bucket: BucketState)
	if #bucket.Tasks > 0 or bucket.Stepping then
		return
	end
	if bucket.Connection then
		bucket.Connection:Disconnect()
		bucket.Connection = nil
	end
	if bucket.BindingName then
		self._unbindRenderStep(bucket.BindingName)
		bucket.BindingName = nil
	end
	self._buckets[bucket.Key] = nil
end

local function compactBucket(bucket: BucketState)
	if not bucket.PendingRemovals then
		return
	end
	bucket.PendingRemovals = false
	local tasks = bucket.Tasks
	local writeIdx = 1
	for readIdx = 1, #tasks do
		local record = tasks[readIdx]
		if not record.Disconnected then
			tasks[writeIdx] = record
			writeIdx += 1
		end
	end
	for clearIdx = writeIdx, #tasks do
		tasks[clearIdx] = nil
	end
end

function Scheduler._invokeTask(self: SchedulerInstance, record: TaskRecord, stepDt: number)
	record.Elapsed += stepDt
	local startClock = self._clock()
	if self._enableProfiler then
		debug.profilebegin(record.ProfileLabel)
	end

	local ok, err = pcall(record.Callback, stepDt, record.Elapsed)

	if self._enableProfiler then
		debug.profileend()
	end

	local durationSec = math.max(0, self._clock() - startClock)
	record.Runs += 1
	record.TotalDurationSec += durationSec
	record.LastDurationSec = durationSec
	if durationSec > record.PeakDurationSec then
		record.PeakDurationSec = durationSec
	end

	if not ok then
		record.Errors += 1
		self._totalErrors += 1
		local now = self._clock()
		if self._errorThrottleSeconds == 0 or (now - record.LastErrorClock) >= self._errorThrottleSeconds then
			local suffix = if record.SuppressedErrors > 0 then ` (+{record.SuppressedErrors} suppressed)` else ""
			record.LastErrorClock = now
			record.SuppressedErrors = 0
			self._onError(record.Name, record.Phase, `{tostring(err)}{suffix}`)
		else
			record.SuppressedErrors += 1
		end
	end
end

function Scheduler._stepBucket(self: SchedulerInstance, bucket: BucketState, dt: number)
	if self._destroyed then
		return
	end
	local safeDt = if type(dt) == "number" and dt == dt and dt >= 0 then dt else 0
	self._totalSteps += 1

	if bucket.PendingRemovals then
		compactBucket(bucket)
	end
	if bucket.Dirty then
		table.sort(bucket.Tasks, compareTasks)
		bucket.Dirty = false
	end

	local count = #bucket.Tasks
	if count == 0 then
		self:_teardownBucketIfEmpty(bucket)
		return
	end

	bucket.Stepping = true
	-- Snapshot current length so tasks scheduled mid-step start cleanly on the next frame.
	for idx = 1, count do
		local record = bucket.Tasks[idx]
		if record == nil or record.Disconnected or record.Paused then
			continue
		end

		if record.Interval <= 0 then
			self:_invokeTask(record, safeDt)
		else
			if record.StaggerRemaining > 0 then
				record.StaggerRemaining -= safeDt
				if record.StaggerRemaining > 0 then
					continue
				end
				-- Carry over any remainder past the initial stagger into the accumulator.
				record.Accumulator += -record.StaggerRemaining
				record.StaggerRemaining = 0
			else
				record.Accumulator += safeDt
			end

			local ticks = 0
			while record.Accumulator >= record.Interval and ticks < record.MaxCatchUp do
				if record.Disconnected or record.Paused then
					break
				end
				local stepDt = if record.MaxCatchUp == 1 then record.Accumulator else record.Interval
				record.Accumulator = if record.MaxCatchUp == 1 then 0 else (record.Accumulator - record.Interval)
				ticks += 1
				self:_invokeTask(record, stepDt)
			end
			-- Prevent unbounded backlog accumulation after stalls.
			if record.Accumulator >= record.Interval * record.MaxCatchUp then
				record.Accumulator = math.fmod(record.Accumulator, record.Interval)
			end
		end
	end
	bucket.Stepping = false

	if bucket.PendingRemovals then
		compactBucket(bucket)
	end
	if bucket.Dirty then
		table.sort(bucket.Tasks, compareTasks)
		bucket.Dirty = false
	end
	self:_teardownBucketIfEmpty(bucket)
end

--[=[
	Registers a task on the scheduler and returns a `TaskHandle`.

	@param config TaskConfig
	@return TaskHandle
]=]
function Scheduler.Schedule(self: SchedulerInstance, config: TaskConfig): TaskHandle
	assert(not self._destroyed, "Cannot schedule tasks on a destroyed Nerve Scheduler")
	assert(type(config) == "table", `Scheduler.Schedule expects a config table; got {typeof(config)}`)
	assert(type(config.Name) == "string" and #config.Name > 0, "TaskConfig.Name must be a non-empty string")
	assert(type(config.Callback) == "function", `TaskConfig.Callback for "{config.Name}" must be a function`)

	local phase = normalizePhase(config.Phase)
	if phase == "PreRender" and not self._isClient then
		error(`[Nerve.Scheduler] Task "{config.Name}" cannot use client-only phase "PreRender" on the server`, 2)
	end

	local renderPriority = config.RenderPriority
	if renderPriority ~= nil then
		assert(
			phase == "PreRender",
			`[Nerve.Scheduler] RenderPriority is only valid for phase "PreRender" (task "{config.Name}")`
		)
		assert(
			type(renderPriority) == "number" and renderPriority == renderPriority,
			`[Nerve.Scheduler] RenderPriority for "{config.Name}" must be a finite number`
		)
	end

	local priority = if config.Priority ~= nil then config.Priority else PRIORITY_PRESETS.Default
	assert(
		type(priority) == "number" and priority == priority,
		`[Nerve.Scheduler] Priority for "{config.Name}" must be a finite number`
	)

	local interval = if config.Interval ~= nil then config.Interval else 0
	assert(
		type(interval) == "number" and interval == interval and interval >= 0,
		`[Nerve.Scheduler] Interval for "{config.Name}" must be a non-negative number`
	)

	local stagger = if config.Stagger ~= nil then config.Stagger else 0
	assert(
		type(stagger) == "number" and stagger == stagger and stagger >= 0,
		`[Nerve.Scheduler] Stagger for "{config.Name}" must be a non-negative number`
	)

	local maxCatchUp = if config.MaxCatchUp ~= nil then math.floor(config.MaxCatchUp) else 1
	assert(maxCatchUp >= 1, `[Nerve.Scheduler] MaxCatchUp for "{config.Name}" must be >= 1`)

	self._nextTaskId += 1
	local taskId = self._nextTaskId
	local bucket = self:_ensureBucket(phase, renderPriority)

	local record: TaskRecord = {
		Id = taskId,
		Name = config.Name,
		Phase = phase,
		Priority = priority,
		RenderPriority = renderPriority,
		Interval = interval,
		MaxCatchUp = maxCatchUp,
		Accumulator = 0,
		StaggerRemaining = stagger,
		Elapsed = 0,
		Callback = config.Callback,
		Paused = config.Enabled == false,
		Disconnected = false,
		ProfileLabel = `Nerve.Step.{config.Name}`,
		Runs = 0,
		Errors = 0,
		TotalDurationSec = 0,
		LastDurationSec = 0,
		PeakDurationSec = 0,
		LastErrorClock = -1e9,
		SuppressedErrors = 0,
		Handle = nil,
	}

	self._tasksById[taskId] = record
	table.insert(bucket.Tasks, record)
	bucket.Dirty = true

	local handle: TaskHandle
	handle = {
		Name = record.Name,
		Phase = record.Phase,
		Priority = record.Priority,
		RenderPriority = record.RenderPriority,
		Pause = function()
			if not record.Disconnected then
				record.Paused = true
			end
		end,
		Resume = function()
			if not record.Disconnected then
				record.Paused = false
			end
		end,
		SetInterval = function(_, newInterval: number?)
			local resolved = if newInterval ~= nil then newInterval else 0
			assert(
				type(resolved) == "number" and resolved == resolved and resolved >= 0,
				`[Nerve.Scheduler] Interval for "{record.Name}" must be a non-negative number`
			)
			record.Interval = resolved
			if resolved == 0 then
				record.Accumulator = 0
				record.StaggerRemaining = 0
			end
		end,
		SetPriority = function(_, newPriority: number)
			assert(
				type(newPriority) == "number" and newPriority == newPriority,
				`[Nerve.Scheduler] Priority for "{record.Name}" must be a finite number`
			)
			record.Priority = newPriority
			handle.Priority = newPriority
			bucket.Dirty = true
		end,
		IsActive = function(): boolean
			return not record.Disconnected and not record.Paused
		end,
		IsPaused = function(): boolean
			return record.Paused
		end,
		Disconnect = function()
			if record.Disconnected then
				return
			end
			record.Disconnected = true
			record.Paused = true
			self._tasksById[taskId] = nil
			bucket.PendingRemovals = true
			if not bucket.Stepping then
				compactBucket(bucket)
				self:_teardownBucketIfEmpty(bucket)
			end
		end,
		Destroy = function()
			handle:Disconnect()
		end,
	}
	record.Handle = handle

	return handle
end

--[=[
	Convenience helper for periodic interval tasks on `"PostSimulation"` (or an
	optional overridden phase/priority).

	@param interval number -- Seconds between invocations.
	@param name string
	@param callback StepCallback
	@param options { Phase: PhaseInput?, Priority: number?, Stagger: number?, MaxCatchUp: number? }?
	@return TaskHandle
]=]
function Scheduler.Every(
	self: SchedulerInstance,
	interval: number,
	name: string,
	callback: StepCallback,
	options: { Phase: PhaseInput?, Priority: number?, Stagger: number?, MaxCatchUp: number? }?
): TaskHandle
	assert(type(interval) == "number" and interval > 0, `Scheduler.Every interval for "{name}" must be > 0`)
	local opts = options or {}
	return self:Schedule({
		Name = name,
		Phase = opts.Phase or "PostSimulation",
		Priority = opts.Priority,
		Interval = interval,
		Stagger = opts.Stagger,
		MaxCatchUp = opts.MaxCatchUp,
		Callback = callback,
	})
end

--[=[
	Manually advances one phase (or render-priority bucket). Useful for
	deterministic unit tests and headless simulation harnesses.

	@param phase PhaseInput
	@param dt number
	@param renderPriority number?
]=]
function Scheduler.Step(self: SchedulerInstance, phase: PhaseInput, dt: number, renderPriority: number?)
	local canonical = normalizePhase(phase)
	local bucket = self._buckets[makeBucketKey(canonical, renderPriority)]
	if bucket then
		self:_stepBucket(bucket, dt)
	end
end

--[=[
	Returns a snapshot of live scheduler telemetry across all active and paused
	tasks.

	@return SchedulerStats
]=]
function Scheduler.GetStats(self: SchedulerInstance): SchedulerStats
	local tasks: { TaskStats } = {}
	local activeTasks = 0
	local pausedTasks = 0
	local phaseConnections = 0
	local renderBuckets = 0

	for _, bucket in self._buckets do
		if bucket.Connection then
			phaseConnections += 1
		end
		if bucket.BindingName then
			renderBuckets += 1
		end
	end

	for _, record in self._tasksById do
		if not record.Disconnected then
			if record.Paused then
				pausedTasks += 1
			else
				activeTasks += 1
			end
			local avgMs = if record.Runs > 0 then (record.TotalDurationSec / record.Runs) * 1000 else 0
			table.insert(tasks, {
				Name = record.Name,
				Phase = record.Phase,
				Priority = record.Priority,
				RenderPriority = record.RenderPriority,
				Interval = record.Interval,
				Paused = record.Paused,
				Runs = record.Runs,
				Errors = record.Errors,
				LastDurationMs = record.LastDurationSec * 1000,
				PeakDurationMs = record.PeakDurationSec * 1000,
				AverageDurationMs = avgMs,
			})
		end
	end

	table.sort(tasks, function(left, right)
		if left.Phase ~= right.Phase then
			return left.Phase < right.Phase
		end
		if left.Priority ~= right.Priority then
			return left.Priority < right.Priority
		end
		return left.Name < right.Name
	end)

	return {
		Realm = if self._isClient and not self._isServer then "Client" else "Server",
		ActiveTasks = activeTasks,
		PausedTasks = pausedTasks,
		PhaseConnections = phaseConnections,
		RenderBuckets = renderBuckets,
		TotalSteps = self._totalSteps,
		TotalErrors = self._totalErrors,
		Tasks = tasks,
	}
end

--[=[
	Disconnects every scheduled task and unbinds all backing RunService
	connections owned by this scheduler instance.
]=]
function Scheduler.Destroy(self: SchedulerInstance)
	if self._destroyed then
		return
	end
	self._destroyed = true

	for _, record in self._tasksById do
		record.Disconnected = true
		record.Paused = true
	end
	table.clear(self._tasksById)

	for _, bucket in self._buckets do
		table.clear(bucket.Tasks)
		if bucket.Connection then
			bucket.Connection:Disconnect()
			bucket.Connection = nil
		end
		if bucket.BindingName then
			self._unbindRenderStep(bucket.BindingName)
			bucket.BindingName = nil
		end
	end
	table.clear(self._buckets)
end

return Scheduler
