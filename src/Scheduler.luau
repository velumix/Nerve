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
	@type ScheduleMode "Instant" | "Fixed" | "Adaptive" | "Unreliable" | "Budgeted"
	@within Scheduler

	Execution rate and backpressure policy for a scheduled task:
	- `"Instant"`: Runs every frame, never throttled or dropped (camera, input, core physics).
	- `"Fixed"`: Runs on a fixed `Interval` (seconds) or `Rate` (Hz).
	- `"Adaptive"`: Scales smoothly between `MinInterval` (`1 / Rate`) and `MaxInterval` (`1 / MinRate`)
	  based on smoothed frame-time load vs `TargetFrameMs`.
	- `"Unreliable"`: Best-effort task that drops/skips frames when the phase exceeds `BudgetMs`
	  or frame `dt` exceeds `DropDtThreshold` (with optional `MaxConsecutiveDrops`).
	- `"Budgeted"`: Cooperative background task that executes only while remaining phase
	  `BudgetMs` is available, rotating fairly across frames.
]=]
export type ScheduleMode = "Instant" | "Fixed" | "Adaptive" | "Unreliable" | "Budgeted"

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
	.Mode ScheduleMode? -- Scheduling mode (`"Instant"`, `"Fixed"`, `"Adaptive"`, `"Unreliable"`, `"Budgeted"`).
	.Priority number? -- Deterministic execution order within the phase (lower runs first, defaults to `500`).
	.RenderPriority number? -- Optional `Enum.RenderPriority` bucket for client `"PreRender"` tasks bound via `BindToRenderStep`.
	.Rate number? -- Target execution frequency in Hz (converted to `Interval = 1 / Rate`).
	.MinRate number? -- Floor execution frequency in Hz for `"Adaptive"` mode (converted to `MaxInterval = 1 / MinRate`).
	.Interval number? -- Minimum seconds between invocations (`nil` or `0` runs every frame for `"Instant"`).
	.MinInterval number? -- Fastest interval in seconds for `"Adaptive"` mode.
	.MaxInterval number? -- Slowest interval in seconds for `"Adaptive"` mode under heavy load.
	.TargetFrameMs number? -- Frame-time target in milliseconds used by `"Adaptive"` mode (defaults to `16.67` client, `33.33` server).
	.BudgetMs number? -- Phase time budget in milliseconds for `"Unreliable"` / `"Budgeted"` tasks.
	.DropDtThreshold number? -- Frame `dt` threshold in seconds above which `"Unreliable"` tasks may drop a frame.
	.MaxConsecutiveDrops number? -- Optional cap on consecutive dropped frames for `"Unreliable"` tasks.
	.Stagger number? -- Optional initial delay offset in seconds before the first interval tick.
	.MaxCatchUp number? -- Maximum interval ticks executed per frame (defaults to `1`).
	.Group string? -- Optional subsystem group name for batch `PauseGroup`/`ResumeGroup` control.
	.Dormant boolean? -- When `true`, registers the task in zero-overhead dormant state until resumed.
	.Enabled boolean? -- Starts active when `true` or `nil`; starts dormant/paused when `false`.
	@within Scheduler
]=]
export type TaskConfig = {
	Name: string,
	Callback: StepCallback,
	Phase: PhaseInput?,
	Mode: ScheduleMode?,
	Priority: number?,
	RenderPriority: number?,
	Rate: number?,
	MinRate: number?,
	Interval: number?,
	MinInterval: number?,
	MaxInterval: number?,
	TargetFrameMs: number?,
	BudgetMs: number?,
	DropDtThreshold: number?,
	MaxConsecutiveDrops: number?,
	Stagger: number?,
	MaxCatchUp: number?,
	Group: string?,
	Dormant: boolean?,
	Enabled: boolean?,
}

--[=[
	@interface TaskHandle
	.Name string
	.Phase PhaseName
	.Mode ScheduleMode
	.Priority number
	.RenderPriority number?
	.Group string?
	@within Scheduler

	Handle returned by `Schedule` to pause (make dormant), resume (wake),
	reconfigure, or disconnect a scheduled task. Exposes both `Disconnect` and
	`Destroy` for `Trove` compatibility.
]=]
export type TaskHandle = {
	Name: string,
	Phase: PhaseName,
	Mode: ScheduleMode,
	Priority: number,
	RenderPriority: number?,
	Group: string?,
	Pause: (self: TaskHandle) -> (),
	Resume: (self: TaskHandle) -> (),
	Sleep: (self: TaskHandle) -> (),
	Wake: (self: TaskHandle) -> (),
	SetDormant: (self: TaskHandle, dormant: boolean) -> (),
	SetInterval: (self: TaskHandle, interval: number?) -> (),
	SetRate: (self: TaskHandle, rateHz: number?) -> (),
	SetMode: (self: TaskHandle, mode: ScheduleMode) -> (),
	SetPriority: (self: TaskHandle, priority: number) -> (),
	IsActive: (self: TaskHandle) -> boolean,
	IsPaused: (self: TaskHandle) -> boolean,
	IsDormant: (self: TaskHandle) -> boolean,
	Disconnect: (self: TaskHandle) -> (),
	Destroy: (self: TaskHandle) -> (),
}

export type TaskStats = {
	Name: string,
	Group: string?,
	Phase: PhaseName,
	Mode: ScheduleMode,
	Priority: number,
	RenderPriority: number?,
	Interval: number,
	EffectiveInterval: number,
	Paused: boolean,
	Dormant: boolean,
	Runs: number,
	Dropped: number,
	Errors: number,
	LastDurationMs: number,
	PeakDurationMs: number,
	AverageDurationMs: number,
}

export type SchedulerStats = {
	Realm: "Client" | "Server",
	ActiveTasks: number,
	PausedTasks: number,
	DormantTasks: number,
	PhaseConnections: number,
	RenderBuckets: number,
	TotalSteps: number,
	TotalDropped: number,
	TotalErrors: number,
	SmoothedFrameMs: number,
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
	DefaultBudgetMs: number?,
	DefaultTargetFrameMs: number?,
	EnableProfiler: boolean?,
}

type TaskRecord = {
	Id: number,
	Name: string,
	Group: string?,
	Phase: PhaseName,
	Mode: ScheduleMode,
	Priority: number,
	RenderPriority: number?,
	Interval: number,
	MinInterval: number,
	MaxInterval: number,
	EffectiveInterval: number,
	TargetFrameSec: number,
	BudgetSec: number,
	DropDtThreshold: number?,
	MaxConsecutiveDrops: number?,
	ConsecutiveDrops: number,
	MaxCatchUp: number,
	Accumulator: number,
	StaggerRemaining: number,
	Elapsed: number,
	Callback: StepCallback,
	Paused: boolean,
	InBucket: boolean,
	Disconnected: boolean,
	ProfileLabel: string,
	Runs: number,
	Dropped: number,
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
	BudgetCursor: number,
	SmoothedDt: number,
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

local MODE_NAMES = table.freeze({
	Instant = "Instant" :: ScheduleMode,
	Fixed = "Fixed" :: ScheduleMode,
	Adaptive = "Adaptive" :: ScheduleMode,
	Unreliable = "Unreliable" :: ScheduleMode,
	Budgeted = "Budgeted" :: ScheduleMode,
})

local VALID_MODES: { [string]: ScheduleMode } = {
	Instant = "Instant",
	Fixed = "Fixed",
	Adaptive = "Adaptive",
	Unreliable = "Unreliable",
	Budgeted = "Budgeted",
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
local CLIENT_DEFAULT_TARGET_FRAME_MS = 1000 / 60
local SERVER_DEFAULT_TARGET_FRAME_MS = 1000 / 30
local CLIENT_DEFAULT_BUDGET_MS = 10
local SERVER_DEFAULT_BUDGET_MS = 20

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

local function normalizeMode(modeInput: ScheduleMode?, hasInterval: boolean): ScheduleMode
	if modeInput == nil then
		return if hasInterval then "Fixed" else "Instant"
	end
	assert(type(modeInput) == "string", `Scheduler mode must be a string; got {typeof(modeInput)}`)
	local canonical = VALID_MODES[modeInput]
	assert(
		canonical ~= nil,
		`Unknown Scheduler mode "{modeInput}". Expected Instant, Fixed, Adaptive, Unreliable, or Budgeted`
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
		local sig = RunService.PreRender or RunService.RenderStepped
		return sig:Connect(callback)
	elseif phase == "PreAnimation" then
		return RunService.PreAnimation:Connect(callback)
	elseif phase == "PreSimulation" then
		local sig = RunService.PreSimulation or RunService.Stepped
		return sig:Connect(callback)
	elseif phase == "PostSimulation" then
		local sig = RunService.PostSimulation or RunService.Heartbeat
		return sig:Connect(callback)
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

local function compactBucket(bucket: BucketState)
	if not bucket.PendingRemovals then
		return
	end
	bucket.PendingRemovals = false
	local tasks = bucket.Tasks
	local writeIdx = 1
	for readIdx = 1, #tasks do
		local record = tasks[readIdx]
		if not record.Disconnected and not record.Paused then
			tasks[writeIdx] = record
			writeIdx += 1
		else
			record.InBucket = false
		end
	end
	for clearIdx = writeIdx, #tasks do
		tasks[clearIdx] = nil
	end
end

local function computeAdaptiveInterval(record: TaskRecord, smoothedDt: number): number
	local minInt = record.MinInterval
	local maxInt = record.MaxInterval
	if maxInt <= minInt then
		return minInt
	end
	local targetSec = record.TargetFrameSec
	if smoothedDt <= targetSec then
		return minInt
	end
	-- Scale smoothly from MinInterval at 1x target frame time to MaxInterval at 2.5x target frame time.
	local pressure = math.clamp((smoothedDt - targetSec) / (targetSec * 1.5), 0, 1)
	return minInt + (maxInt - minInt) * pressure
end

--[=[
	@class Scheduler
	@server
	@client

	Centralized frame-phase task scheduler for Nerve services and controllers.
	Supports `"Instant"`, `"Fixed"`, `"Adaptive"`, `"Unreliable"`, and
	`"Budgeted"` execution modes over one lazily bound RunService connection
	per active phase or `RenderPriority` bucket.
]=]
local Scheduler = {}
Scheduler.__index = Scheduler
Scheduler.Phase = PHASE_NAMES
Scheduler.Mode = MODE_NAMES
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
		_defaultBudgetSec: number,
		_defaultTargetFrameSec: number,
		_enableProfiler: boolean,
		_nextTaskId: number,
		_buckets: { [string]: BucketState },
		_tasksById: { [number]: TaskRecord },
		_totalSteps: number,
		_totalDropped: number,
		_totalErrors: number,
		_smoothedFrameSec: number,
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
	local defaultTargetMs = if opts.DefaultTargetFrameMs ~= nil
		then math.max(1, opts.DefaultTargetFrameMs)
		elseif isClient and not isServer then CLIENT_DEFAULT_TARGET_FRAME_MS
		else SERVER_DEFAULT_TARGET_FRAME_MS
	local defaultBudgetMs = if opts.DefaultBudgetMs ~= nil
		then math.max(0.5, opts.DefaultBudgetMs)
		elseif isClient and not isServer then CLIENT_DEFAULT_BUDGET_MS
		else SERVER_DEFAULT_BUDGET_MS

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
		_defaultBudgetSec = defaultBudgetMs / 1000,
		_defaultTargetFrameSec = defaultTargetMs / 1000,
		_enableProfiler = if opts.EnableProfiler ~= nil then opts.EnableProfiler else hasProfiler,
		_nextTaskId = 0,
		_buckets = {} :: { [string]: BucketState },
		_tasksById = {} :: { [number]: TaskRecord },
		_totalSteps = 0,
		_totalDropped = 0,
		_totalErrors = 0,
		_smoothedFrameSec = defaultTargetMs / 1000,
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
		BudgetCursor = 1,
		SmoothedDt = self._defaultTargetFrameSec,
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

function Scheduler._invokeTask(self: SchedulerInstance, record: TaskRecord, stepDt: number)
	record.Elapsed += stepDt
	record.ConsecutiveDrops = 0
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

function Scheduler._recordDrop(self: SchedulerInstance, record: TaskRecord)
	record.Dropped += 1
	record.ConsecutiveDrops += 1
	self._totalDropped += 1
end

function Scheduler._runIntervalTask(self: SchedulerInstance, record: TaskRecord, safeDt: number, interval: number)
	if interval <= 0 then
		self:_invokeTask(record, safeDt)
		return
	end

	if record.StaggerRemaining > 0 then
		record.StaggerRemaining -= safeDt
		if record.StaggerRemaining > 0 then
			return
		end
		record.Accumulator += -record.StaggerRemaining
		record.StaggerRemaining = 0
	else
		record.Accumulator += safeDt
	end

	local ticks = 0
	while record.Accumulator >= interval and ticks < record.MaxCatchUp do
		if record.Disconnected or record.Paused then
			break
		end
		local stepDt = if record.MaxCatchUp == 1 then record.Accumulator else interval
		record.Accumulator = if record.MaxCatchUp == 1 then 0 else (record.Accumulator - interval)
		ticks += 1
		self:_invokeTask(record, stepDt)
	end
	if record.Accumulator >= interval * record.MaxCatchUp then
		record.Accumulator = math.fmod(record.Accumulator, interval)
	end
end

function Scheduler._stepBucket(self: SchedulerInstance, bucket: BucketState, dt: number)
	if self._destroyed then
		return
	end
	local safeDt = if type(dt) == "number" and dt == dt and dt >= 0 then dt else 0
	self._totalSteps += 1
	local stepStartClock = self._clock()

	-- Exponential moving average of frame dt for Adaptive mode (fast attack on spikes, smooth recovery).
	local alpha = if safeDt > bucket.SmoothedDt then 0.35 else 0.12
	bucket.SmoothedDt = bucket.SmoothedDt + (safeDt - bucket.SmoothedDt) * alpha
	self._smoothedFrameSec = self._smoothedFrameSec + (safeDt - self._smoothedFrameSec) * alpha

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
	local budgetedQueue: { TaskRecord }? = nil

	for idx = 1, count do
		local record = bucket.Tasks[idx]
		if record == nil or record.Disconnected or record.Paused then
			continue
		end

		local mode = record.Mode
		if mode == "Instant" then
			record.EffectiveInterval = 0
			self:_invokeTask(record, safeDt)
		elseif mode == "Fixed" then
			record.EffectiveInterval = record.Interval
			self:_runIntervalTask(record, safeDt, record.Interval)
		elseif mode == "Adaptive" then
			local eff = computeAdaptiveInterval(record, bucket.SmoothedDt)
			record.EffectiveInterval = eff
			self:_runIntervalTask(record, safeDt, eff)
		elseif mode == "Unreliable" then
			local phaseElapsed = self._clock() - stepStartClock
			local overBudget = phaseElapsed >= record.BudgetSec
			local overDt = record.DropDtThreshold ~= nil and safeDt > record.DropDtThreshold
			local mustRunForCap = record.MaxConsecutiveDrops ~= nil
				and record.ConsecutiveDrops >= record.MaxConsecutiveDrops
			if (overBudget or overDt) and not mustRunForCap then
				record.EffectiveInterval = record.Interval
				self:_recordDrop(record)
			else
				record.EffectiveInterval = record.Interval
				self:_runIntervalTask(record, safeDt, record.Interval)
			end
		elseif mode == "Budgeted" then
			if budgetedQueue == nil then
				budgetedQueue = {}
			end
			table.insert(budgetedQueue :: { TaskRecord }, record)
		end
	end

	-- Cooperative round-robin pass for Budgeted tasks so background work shares remaining budget fairly.
	if budgetedQueue ~= nil and #budgetedQueue > 0 then
		local qCount = #budgetedQueue
		local startCursor = ((bucket.BudgetCursor - 1) % qCount) + 1
		local nextCursor = startCursor
		for offset = 0, qCount - 1 do
			local pos = ((startCursor + offset - 1) % qCount) + 1
			local record = budgetedQueue[pos]
			if record.Disconnected or record.Paused then
				continue
			end
			local phaseElapsed = self._clock() - stepStartClock
			if phaseElapsed >= record.BudgetSec then
				self:_recordDrop(record)
				nextCursor = pos
				break
			end
			record.EffectiveInterval = record.Interval
			self:_runIntervalTask(record, safeDt, record.Interval)
			nextCursor = (pos % qCount) + 1
		end
		bucket.BudgetCursor = nextCursor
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

	local interval = config.Interval
	if interval == nil and config.Rate ~= nil then
		assert(
			type(config.Rate) == "number" and config.Rate > 0,
			`[Nerve.Scheduler] Rate for "{config.Name}" must be a positive number`
		)
		interval = 1 / config.Rate
	end
	local resolvedInterval = if interval ~= nil then interval else 0
	assert(
		type(resolvedInterval) == "number" and resolvedInterval == resolvedInterval and resolvedInterval >= 0,
		`[Nerve.Scheduler] Interval for "{config.Name}" must be a non-negative number`
	)

	local mode = normalizeMode(config.Mode, resolvedInterval > 0)

	local minInterval = if config.MinInterval ~= nil then config.MinInterval else resolvedInterval
	assert(
		type(minInterval) == "number" and minInterval == minInterval and minInterval >= 0,
		`[Nerve.Scheduler] MinInterval for "{config.Name}" must be a non-negative number`
	)

	local maxInterval = config.MaxInterval
	if maxInterval == nil and config.MinRate ~= nil then
		assert(
			type(config.MinRate) == "number" and config.MinRate > 0,
			`[Nerve.Scheduler] MinRate for "{config.Name}" must be a positive number`
		)
		maxInterval = 1 / config.MinRate
	end
	local resolvedMaxInterval = if maxInterval ~= nil
		then maxInterval
		elseif mode == "Adaptive" then math.max(minInterval * 4, if minInterval > 0 then minInterval * 4 else 0.1)
		else minInterval
	assert(
		type(resolvedMaxInterval) == "number"
			and resolvedMaxInterval == resolvedMaxInterval
			and resolvedMaxInterval >= minInterval,
		`[Nerve.Scheduler] MaxInterval for "{config.Name}" must be >= MinInterval`
	)

	local targetFrameSec = if config.TargetFrameMs ~= nil
		then math.max(0.001, config.TargetFrameMs / 1000)
		else self._defaultTargetFrameSec
	local budgetSec = if config.BudgetMs ~= nil
		then math.max(0.0001, config.BudgetMs / 1000)
		else self._defaultBudgetSec
	local dropDtThreshold = config.DropDtThreshold
	if dropDtThreshold ~= nil then
		assert(
			type(dropDtThreshold) == "number" and dropDtThreshold > 0,
			`[Nerve.Scheduler] DropDtThreshold for "{config.Name}" must be > 0`
		)
	end
	local maxConsecutiveDrops = config.MaxConsecutiveDrops
	if maxConsecutiveDrops ~= nil then
		assert(
			type(maxConsecutiveDrops) == "number" and maxConsecutiveDrops >= 0,
			`[Nerve.Scheduler] MaxConsecutiveDrops for "{config.Name}" must be >= 0`
		)
		maxConsecutiveDrops = math.floor(maxConsecutiveDrops)
	end

	local stagger = if config.Stagger ~= nil then config.Stagger else 0
	assert(
		type(stagger) == "number" and stagger == stagger and stagger >= 0,
		`[Nerve.Scheduler] Stagger for "{config.Name}" must be a non-negative number`
	)

	local maxCatchUp = if config.MaxCatchUp ~= nil then math.floor(config.MaxCatchUp) else 1
	assert(maxCatchUp >= 1, `[Nerve.Scheduler] MaxCatchUp for "{config.Name}" must be >= 1`)

	local group = config.Group
	if group ~= nil then
		assert(
			type(group) == "string" and #group > 0,
			`[Nerve.Scheduler] Group for "{config.Name}" must be a non-empty string`
		)
	end

	local startDormant = config.Dormant == true or config.Enabled == false

	self._nextTaskId += 1
	local taskId = self._nextTaskId

	local record: TaskRecord = {
		Id = taskId,
		Name = config.Name,
		Group = group,
		Phase = phase,
		Mode = mode,
		Priority = priority,
		RenderPriority = renderPriority,
		Interval = resolvedInterval,
		MinInterval = minInterval,
		MaxInterval = resolvedMaxInterval,
		EffectiveInterval = if mode == "Adaptive" then minInterval else resolvedInterval,
		TargetFrameSec = targetFrameSec,
		BudgetSec = budgetSec,
		DropDtThreshold = dropDtThreshold,
		MaxConsecutiveDrops = maxConsecutiveDrops,
		ConsecutiveDrops = 0,
		MaxCatchUp = maxCatchUp,
		Accumulator = 0,
		StaggerRemaining = stagger,
		Elapsed = 0,
		Callback = config.Callback,
		Paused = startDormant,
		InBucket = false,
		Disconnected = false,
		ProfileLabel = `Nerve.Step.{config.Name}`,
		Runs = 0,
		Dropped = 0,
		Errors = 0,
		TotalDurationSec = 0,
		LastDurationSec = 0,
		PeakDurationSec = 0,
		LastErrorClock = -1e9,
		SuppressedErrors = 0,
		Handle = nil,
	}

	self._tasksById[taskId] = record
	if not startDormant then
		self:_attachRecord(record)
	end

	local handle: TaskHandle
	handle = {
		Name = record.Name,
		Phase = record.Phase,
		Mode = record.Mode,
		Priority = record.Priority,
		RenderPriority = record.RenderPriority,
		Group = record.Group,
		Pause = function()
			self:_setRecordDormant(record, true)
		end,
		Resume = function()
			self:_setRecordDormant(record, false)
		end,
		Sleep = function()
			self:_setRecordDormant(record, true)
		end,
		Wake = function()
			self:_setRecordDormant(record, false)
		end,
		SetDormant = function(_, dormant: boolean)
			self:_setRecordDormant(record, dormant == true)
		end,
		SetInterval = function(_, newInterval: number?)
			local resolved = if newInterval ~= nil then newInterval else 0
			assert(
				type(resolved) == "number" and resolved == resolved and resolved >= 0,
				`[Nerve.Scheduler] Interval for "{record.Name}" must be a non-negative number`
			)
			record.Interval = resolved
			record.MinInterval = resolved
			if record.MaxInterval < resolved then
				record.MaxInterval = resolved
			end
			if resolved == 0 then
				record.Accumulator = 0
				record.StaggerRemaining = 0
			end
		end,
		SetRate = function(_, rateHz: number?)
			if rateHz == nil then
				handle:SetInterval(0)
			else
				assert(
					type(rateHz) == "number" and rateHz > 0,
					`[Nerve.Scheduler] Rate for "{record.Name}" must be > 0`
				)
				handle:SetInterval(1 / rateHz)
			end
		end,
		SetMode = function(_, newMode: ScheduleMode)
			local canonical = normalizeMode(newMode, record.Interval > 0)
			record.Mode = canonical
			handle.Mode = canonical
		end,
		SetPriority = function(_, newPriority: number)
			assert(
				type(newPriority) == "number" and newPriority == newPriority,
				`[Nerve.Scheduler] Priority for "{record.Name}" must be a finite number`
			)
			record.Priority = newPriority
			handle.Priority = newPriority
			local activeBucket = self._buckets[makeBucketKey(record.Phase, record.RenderPriority)]
			if activeBucket then
				activeBucket.Dirty = true
			end
		end,
		IsActive = function(): boolean
			return not record.Disconnected and not record.Paused
		end,
		IsPaused = function(): boolean
			return record.Paused
		end,
		IsDormant = function(): boolean
			return record.Paused and not record.Disconnected
		end,
		Disconnect = function()
			if record.Disconnected then
				return
			end
			record.Disconnected = true
			record.Paused = true
			self._tasksById[taskId] = nil
			self:_detachRecord(record)
		end,
		Destroy = function()
			handle:Disconnect()
		end,
	}
	record.Handle = handle

	return handle
end

function Scheduler._attachRecord(self: SchedulerInstance, record: TaskRecord)
	if record.Disconnected or record.InBucket then
		return
	end
	local bucket = self:_ensureBucket(record.Phase, record.RenderPriority)
	record.InBucket = true
	table.insert(bucket.Tasks, record)
	bucket.Dirty = true
end

function Scheduler._detachRecord(self: SchedulerInstance, record: TaskRecord)
	if not record.InBucket then
		return
	end
	local bucket = self._buckets[makeBucketKey(record.Phase, record.RenderPriority)]
	if not bucket then
		record.InBucket = false
		return
	end
	bucket.PendingRemovals = true
	if not bucket.Stepping then
		compactBucket(bucket)
		self:_teardownBucketIfEmpty(bucket)
	end
end

function Scheduler._setRecordDormant(self: SchedulerInstance, record: TaskRecord, dormant: boolean)
	if record.Disconnected then
		return
	end
	if dormant then
		if record.Paused then
			return
		end
		record.Paused = true
		self:_detachRecord(record)
	else
		if not record.Paused then
			return
		end
		record.Paused = false
		record.Accumulator = 0
		record.ConsecutiveDrops = 0
		self:_attachRecord(record)
	end
end

--[=[
	Pauses or resumes all tasks matching `name`, returning the number of tasks
	updated. Dormant tasks incur zero per-frame iteration overhead and release
	idle RunService connections automatically.
]=]
function Scheduler.SetDormant(self: SchedulerInstance, name: string, dormant: boolean): number
	local updated = 0
	for _, record in self._tasksById do
		if not record.Disconnected and record.Name == name then
			self:_setRecordDormant(record, dormant == true)
			updated += 1
		end
	end
	return updated
end

function Scheduler.PauseTask(self: SchedulerInstance, name: string): number
	return self:SetDormant(name, true)
end

function Scheduler.ResumeTask(self: SchedulerInstance, name: string): number
	return self:SetDormant(name, false)
end

--[=[
	Pauses or resumes all tasks belonging to `group`, returning the number of
	tasks updated.
]=]
function Scheduler.SetGroupDormant(self: SchedulerInstance, group: string, dormant: boolean): number
	local updated = 0
	for _, record in self._tasksById do
		if not record.Disconnected and record.Group == group then
			self:_setRecordDormant(record, dormant == true)
			updated += 1
		end
	end
	return updated
end

function Scheduler.PauseGroup(self: SchedulerInstance, group: string): number
	return self:SetGroupDormant(group, true)
end

function Scheduler.ResumeGroup(self: SchedulerInstance, group: string): number
	return self:SetGroupDormant(group, false)
end

--[=[
	Convenience helper for periodic interval tasks on `"PostSimulation"` (or an
	optional overridden phase/mode/priority).

	@param interval number -- Seconds between invocations.
	@param name string
	@param callback StepCallback
	@param options table?
	@return TaskHandle
]=]
function Scheduler.Every(
	self: SchedulerInstance,
	interval: number,
	name: string,
	callback: StepCallback,
	options: {
		Phase: PhaseInput?,
		Mode: ScheduleMode?,
		Priority: number?,
		MinInterval: number?,
		MaxInterval: number?,
		BudgetMs: number?,
		Stagger: number?,
		MaxCatchUp: number?,
	}?
): TaskHandle
	assert(type(interval) == "number" and interval > 0, `Scheduler.Every interval for "{name}" must be > 0`)
	local opts = options or {}
	return self:Schedule({
		Name = name,
		Phase = opts.Phase or "PostSimulation",
		Mode = opts.Mode or "Fixed",
		Priority = opts.Priority,
		Interval = interval,
		MinInterval = opts.MinInterval,
		MaxInterval = opts.MaxInterval,
		BudgetMs = opts.BudgetMs,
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
				Group = record.Group,
				Phase = record.Phase,
				Mode = record.Mode,
				Priority = record.Priority,
				RenderPriority = record.RenderPriority,
				Interval = record.Interval,
				EffectiveInterval = record.EffectiveInterval,
				Paused = record.Paused,
				Dormant = record.Paused,
				Runs = record.Runs,
				Dropped = record.Dropped,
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
		DormantTasks = pausedTasks,
		PhaseConnections = phaseConnections,
		RenderBuckets = renderBuckets,
		TotalSteps = self._totalSteps,
		TotalDropped = self._totalDropped,
		TotalErrors = self._totalErrors,
		SmoothedFrameMs = self._smoothedFrameSec * 1000,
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
