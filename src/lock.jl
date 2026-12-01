## One build per store
##
## A build, and each command that deletes from the store, holds the store's
## lock while it runs: the directory `lock` in the store, created atomically
## (also on network filesystems), with the owner's details in `owner.toml`.
## Jobs never touch it, so it costs nothing while targets compute. A lock is
## stale, and taken over, when its owner is a process on this host that no
## longer exists, or a process on another host whose heartbeat stopped.

const LOCK_HEARTBEAT_SECONDS = 60
const LOCK_STALE_SECONDS = 600 # without a heartbeat from another host
const LOCK_SETUP_SECONDS = 60  # for a lock whose owner died before describing itself

lock_path(root::AbstractString) = joinpath(root, "lock")
owner_path(root::AbstractString) = joinpath(lock_path(root), "owner.toml")

"Raised when another build, or a command that deletes from the store, is using it."
struct StoreLocked <: Exception
    root::String
    owner::Dict{String, Any}
end
function Base.showerror(io::IO, e::StoreLocked)
    o = e.owner
    print(io, "another Targets process is using the store at $(e.root)")
    isempty(o) ||
        print(
            io,
            " (",
            get(o, "command", "?"),
            ", pid ",
            get(o, "pid", "?"),
            " on ",
            get(o, "host", "?"),
            ", started ",
            get(o, "started", "?"),
            " UTC)",
        )
    print(
        io,
        "; wait for it to finish. If that process is gone, delete ",
        lock_path(e.root),
        " to release the store.",
    )
end

"A held store lock: release it with [`unlock_store`](@ref)."
struct StoreLock
    root::String
    token::String
    heartbeat::Timer
end

"""
    with_store_lock(f, store, command)

Call `f()` holding `store`'s lock, as `command` (shown to whoever finds the
store locked). Throws [`StoreLocked`](@ref) if another process holds it.
Without a store there is nothing to protect, and none is created.
"""
function with_store_lock(f, s::Store, command::AbstractString)
    isdir(s.root) || return f()
    held = lock_store(s, command)
    try
        return f()
    finally
        unlock_store(held)
    end
end

function lock_store(s::Store, command::AbstractString)
    for _ in 1:2
        try_mkdir(lock_path(s.root)) && return hold_lock(s.root, command)
        owner = read_owner(s.root)
        stale_lock(s.root, owner) || throw(StoreLocked(s.root, owner))
        rm(lock_path(s.root); recursive = true, force = true)
    end
    # another process took the stale lock over first
    throw(StoreLocked(s.root, read_owner(s.root)))
end

"Create directory `path`; false if it already exists (atomic: only one creator wins)."
function try_mkdir(path::AbstractString)
    try
        mkdir(path)
        return true
    catch e
        e isa Base.IOError && ispath(path) && return false
        rethrow()
    end
end

function hold_lock(root::String, command::AbstractString)
    token = string(rand(UInt64); base = 16)
    owner = Dict{String, Any}(
        "command" => String(command),
        "pid" => Int(getpid()),
        "host" => gethostname(),
        "started" => utc_now(),
        "heartbeat" => utc_now(),
        "token" => token,
    )
    write_owner(root, owner)
    beat = Timer(LOCK_HEARTBEAT_SECONDS; interval = LOCK_HEARTBEAT_SECONDS) do _
        try
            # never recreate a lock that was taken over or released
            get(read_owner(root), "token", "") == token &&
                write_owner(root, merge(owner, Dict{String, Any}("heartbeat" => utc_now())))
        catch e
            e isa InterruptException && rethrow()
        end
    end
    return StoreLock(root, token, beat)
end

"Release a lock, unless another process has taken it over in the meantime."
function unlock_store(l::StoreLock)
    close(l.heartbeat)
    get(read_owner(l.root), "token", "") == l.token &&
        rm(lock_path(l.root); recursive = true, force = true)
    return nothing
end

utc_now() = string(Dates.now(Dates.UTC))

function write_owner(root::String, owner::AbstractDict)
    dir = lock_path(root)
    isdir(dir) || return nothing
    tmp = joinpath(dir, "owner.toml.tmp-" * string(rand(UInt32); base = 16))
    open(io -> TOML.print(io, owner), tmp, "w")
    mv(tmp, owner_path(root); force = true)
    return nothing
end

function read_owner(root::AbstractString)
    path = owner_path(root)
    isfile(path) || return Dict{String, Any}()
    try
        return TOML.parsefile(path)
    catch e
        e isa InterruptException && rethrow()
        return Dict{String, Any}()
    end
end

"""
Whether a lock held by `owner` can be taken over: its process is gone (this
host), its heartbeat stopped (another host), or it died before describing
itself.
"""
function stale_lock(root::AbstractString, owner::AbstractDict)
    if isempty(owner)
        age = time() - mtime(lock_path(root))
        return ispath(lock_path(root)) && age > LOCK_SETUP_SECONDS
    end
    pid = get(owner, "pid", 0)
    if get(owner, "host", "") == gethostname()
        return !(pid isa Integer && pid > 0 && process_exists(pid))
    end
    beat = tryparse(Dates.DateTime, string(get(owner, "heartbeat", "")))
    beat === nothing && return false
    return Dates.now(Dates.UTC) - beat > Dates.Second(LOCK_STALE_SECONDS)
end

process_exists(pid::Integer) = FileWatching.Pidfile.isvalidpid(gethostname(), Cuint(pid))

@testitem "a second build of a store is refused while the first holds it" begin
    using Targets: open_store, lock_store, unlock_store, StoreLocked, lock_path
    p = tar_pipeline(target(:a, () -> 1))
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        s = open_store(store)
        held = lock_store(s, "tar_make")
        try
            err = try
                tar_make(p; store, root = dir, io = devnull)
                nothing
            catch e
                e
            end
            @test err isa StoreLocked
            @test occursin(
                "another Targets process is using the store",
                sprint(showerror, err),
            )
            @test occursin("pid $(getpid())", sprint(showerror, err))
            for remove in (
                    () -> tar_delete(; names = :a, store),
                    () -> tar_invalidate(; names = :a, store),
                    () -> tar_prune(p; store),
                    () -> tar_destroy(; store, ask = false),
                )
                @test_throws StoreLocked remove()
            end
        finally
            unlock_store(held)
        end
        @test !ispath(lock_path(s.root))
        @test tar_make(p; store, root = dir, io = devnull).built == [:a]
        @test !ispath(lock_path(s.root)) # released after the build
        @test_throws "boom" tar_make(
            tar_pipeline(target(:a, () -> error("boom")));
            store,
            root = dir,
            io = devnull,
        )
        @test !ispath(lock_path(s.root)) # and after a failed one
        held = lock_store(s, "tar_make")
        @test tar_read(:a; store, on_outdated = :ignore) == 1 # reading needs no lock
        unlock_store(held)
    end
end

@testitem "a lock left by a process that is gone is taken over" begin
    using Targets: open_store, lock_store, unlock_store, StoreLocked, lock_path, owner_path
    using Dates: Dates
    using TOML: TOML
    p = tar_pipeline(target(:a, () -> 1))
    leave_lock(s, owner) = (
        mkpath(lock_path(s.root));
        open(io -> TOML.print(io, owner), owner_path(s.root), "w")
    )
    mktempdir() do dir
        store = joinpath(dir, "_targets")
        s = open_store(store)
        # a process on this host that has exited
        gone = run(`$(Base.julia_cmd()) --startup-file=no -e 0`; wait = false)
        pid = Int(getpid(gone))
        wait(gone)
        leave_lock(s, Dict("pid" => pid, "host" => gethostname(), "command" => "tar_make"))
        @test tar_make(p; store, root = dir, io = devnull).built == [:a]
        @test !ispath(lock_path(s.root))
        # a process on another host: held while its heartbeat is recent
        beat(minutes) = string(Dates.now(Dates.UTC) - Dates.Minute(minutes))
        other(minutes) = Dict(
            "pid" => 1,
            "host" => "another-host",
            "command" => "tar_make",
            "heartbeat" => beat(minutes),
        )
        leave_lock(s, other(1))
        @test_throws StoreLocked tar_make(p; store, root = dir, io = devnull)
        leave_lock(s, other(30))
        @test isempty(tar_make(p; store, root = dir, io = devnull).built)
        @test !ispath(lock_path(s.root))
    end
end

@testitem "of two processes starting at once, exactly one holds the store" begin
    using Targets: open_store, lock_store, unlock_store, StoreLocked
    mktempdir() do dir
        s = open_store(joinpath(dir, "_targets"))
        tries = map(1:8) do _
            Threads.@spawn try
                lock_store(s, "tar_make")
            catch e
                e isa StoreLocked || rethrow()
                nothing
            end
        end
        held = filter(!isnothing, fetch.(tries))
        @test length(held) == 1
        foreach(unlock_store, held)
    end
end
