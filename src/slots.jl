## Slot accounting
##
## One `SlotPool`, owned by the scheduler task, decides whether a job may start
## and where it runs. Executors only move jobs and results.

"""
    SlotPool

The slots of a build ([`slot_pool`](@ref) of its executor): `fits(pool,
slots)` says whether a job needing `slots` may start now, `acquire!(pool, key,
slots)` reserves them and returns `(; place, slots)` (where the job runs, and
the slots it is granted there), `release!(pool, key)` gives them back,
`lose!(pool, place)` stops offering a place that has gone, and `live(pool)`
says whether any place is left.
"""
abstract type SlotPool end

"""
    SharedSlots(capacity)

One pool of `capacity` slots in this process (`place = 0`). A job fits when
its slots are free, or when nothing is running, so that a job larger than the
build still runs, alone.
"""
mutable struct SharedSlots <: SlotPool
    capacity::Int
    const held::Dict{String, Int}
    used::Int
end
SharedSlots(capacity::Int) = SharedSlots(capacity, Dict{String, Int}(), 0)

fits(p::SharedSlots, slots::Int) = p.used == 0 || p.used + slots <= p.capacity
function acquire!(p::SharedSlots, key::String, slots::Int)
    p.held[key] = slots
    p.used += slots
    return (; place = 0, slots)
end
release!(p::SharedSlots, key::String) = (p.used -= pop!(p.held, key); nothing)
lose!(::SharedSlots, place) = nothing
live(::SharedSlots) = true

"""
    WorkerSlots(pids, per_worker)

The slots of workers `pids` (any hashable place identifiers, e.g. `Int` PIDs or
`String` node/job IDs), `per_worker` each. A job runs on a single worker, so it
is granted at most `per_worker` slots, and it goes to the live worker with the
most free slots among those with room for it (the first such worker on a tie).
The build's slots are also counted as a whole, as with [`SharedSlots`](@ref),
so a job that needs every slot (`slots = :all`) still waits for every worker to
finish its jobs, then runs alone. A lost worker's slots leave the build: it
then has `per_worker` slots per live worker.
"""
struct WorkerSlots{P} <: SlotPool
    build::SharedSlots
    per_worker::Int
    pids::Vector{P}                     # live workers, in order
    used::Dict{P, Int}                  # slots granted on each live worker
    placed::Dict{String, Tuple{P, Int}} # job key => (worker, slots granted)
end
function WorkerSlots(pids, per_worker::Int)
    live = collect(pids)
    P = eltype(live)
    return WorkerSlots{P}(
        SharedSlots(length(live) * per_worker),
        per_worker,
        live,
        Dict{P, Int}(pid => 0 for pid in live),
        Dict{String, Tuple{P, Int}}(),
    )
end

granted(p::WorkerSlots, slots::Int) = min(slots, p.per_worker)
free(p::WorkerSlots{P}, pid::P) where {P} = p.per_worker - p.used[pid]

"The live worker with the most free slots that has room for `slots`, or `nothing`."
function pick_worker(p::WorkerSlots, slots::Int)
    room = filter(pid -> free(p, pid) >= granted(p, slots), p.pids)
    isempty(room) && return nothing
    return argmax(pid -> free(p, pid), room)
end

fits(p::WorkerSlots, slots::Int) = fits(p.build, slots) && pick_worker(p, slots) !== nothing
function acquire!(p::WorkerSlots, key::String, slots::Int)
    pid = something(pick_worker(p, slots))
    acquire!(p.build, key, slots)
    g = granted(p, slots)
    p.used[pid] += g
    p.placed[key] = (pid, g)
    return (; place = pid, slots = g)
end
function release!(p::WorkerSlots, key::String)
    release!(p.build, key)
    pid, g = pop!(p.placed, key)
    haskey(p.used, pid) && (p.used[pid] -= g)
    return nothing
end
function lose!(p::WorkerSlots, pid)
    pid in p.pids || return nothing
    filter!(!=(pid), p.pids)
    delete!(p.used, pid)
    p.build.capacity -= p.per_worker
    return nothing
end
live(p::WorkerSlots) = !isempty(p.pids)

@testitem "WorkerSlots places a job only where it fits" begin
    using Archer: WorkerSlots, fits, acquire!, release!, lose!, live
    p = WorkerSlots([2, 3], 2)
    @test acquire!(p, "a", 1) == (; place = 2, slots = 1)
    @test acquire!(p, "b", 1) == (; place = 3, slots = 1)
    @test !fits(p, 2) # 2 of 4 slots are free, but on neither worker
    release!(p, "a")
    @test acquire!(p, "c", 2) == (; place = 2, slots = 2)
    release!(p, "b")
    release!(p, "c")
    @test acquire!(p, "all", 4) == (; place = 2, slots = 2) # runs alone
    @test !fits(p, 1)
    release!(p, "all")
    lose!(p, 2)
    @test acquire!(p, "d", 1).place == 3
    lose!(p, 3)
    @test !live(p) && !fits(p, 1)
    # a lost worker's slots leave the build: a 2-slot job no longer fits
    # next to a 1-slot one on what is left of three 1-slot workers
    q = WorkerSlots(1:3, 1)
    lose!(q, 3)
    acquire!(q, "a", 1)
    @test !fits(q, 2)
    @test fits(q, 1)
end

@testitem "property: the slot pool never overfills a worker or uses a lost one" tags = [
    :verification,
] setup = [Properties] begin
    using Archer: WorkerSlots, fits, acquire!, release!, lose!, live

    op = @composed (
        kind = Data.SampledFrom([:acquire, :acquire, :release, :lose]),
        slots = Data.Integers(1, 7),
        which = Data.Integers(1, 6),
    ) -> (; kind, slots, which)

    report = @check config = check_config(;
        max_examples = 300,
    ) rng = property_rng() function slot_pool_is_sound(
        workers = Data.Integers(1, 3),
        per_worker = Data.Integers(1, 3),
        ops = Data.Vectors(op; max_size = 30),
    )
        capacity = workers * per_worker
        p = WorkerSlots(1:workers, per_worker)
        grants = Dict{String, @NamedTuple{place::Int, slots::Int}}()
        charged = Dict{String, Int}()
        lost = Set{Int}()
        for (k, o) in enumerate(ops)
            if o.kind === :acquire
                slots = min(o.slots, capacity) # job_slots
                fits(p, slots) || continue
                # the build's slots, less a lost worker's, unless it runs alone
                left = per_worker * (workers - length(lost))
                isempty(charged) || sum(values(charged)) + slots <= left || return false
                g = acquire!(p, "j$k", slots)
                g.place in lost && return false
                g.slots == min(slots, per_worker) || return false
                grants["j$k"] = g
                charged["j$k"] = slots
            elseif o.kind === :release && !isempty(grants)
                key = sort!(collect(keys(grants)))[mod1(o.which, length(grants))]
                release!(p, key)
                delete!(grants, key)
                delete!(charged, key)
            elseif o.kind === :lose
                pid = mod1(o.which, workers)
                lose!(p, pid)
                push!(lost, pid)
            end
            live(p) == (length(lost) < workers) || return false
            for pid in setdiff(1:workers, lost)
                load = sum(g -> g.place == pid ? g.slots : 0, values(grants); init = 0)
                load <= per_worker || return false
            end
            # with nothing running, anything fits while a worker is left
            if isempty(grants) && live(p)
                all(s -> fits(p, s), 1:capacity) || return false
            end
        end
        return true
    end
    @test check_result(report).holds
end
