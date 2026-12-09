## Terminal notifications (OSC 9 / 777 / 99 and BEL) when a build finishes
##
## Off by default; enabled via the `notify` preference in `LocalPreferences.toml`
## or the `notify` keyword of `make_targets`. Sequences travel in-band over the
## TTY (including over SSH), wrapped in DCS passthrough under `tmux`/`screen`,
## and are never written when `io` is not a terminal.

"Internal test switch to allow emitting notifications to non-TTY buffers."
const NOTIFY_NON_TTY = ScopedValue{Bool}(false)

can_notify(io::IO) = is_terminal(io) || (NOTIFY_NON_TTY[] && io !== devnull)

env_set(env::AbstractDict{String, String}, key::String) =
    !isempty(get(env, key, ""))

"""
    detect_notify_protocol(env = ENV) -> Symbol

Choose a terminal notification protocol (`:osc777`, `:osc9`, `:osc99`, or `:bell`)
from environment variables. Falls back to `:osc9` when the terminal cannot be
identified (for example, `xterm-256color` over SSH where `TERM_PROGRAM` is not
forwarded).
"""
function detect_notify_protocol(env::AbstractDict{String, String} = ENV)
    term = lowercase(get(env, "TERM", ""))
    program = lowercase(get(env, "TERM_PROGRAM", ""))
    (env_set(env, "KITTY_WINDOW_ID") || occursin("kitty", term)) && return :osc99
    (occursin("ghostty", term) || program in ("ghostty", "rex")) && return :osc777
    (env_set(env, "WEZTERM_EXECUTABLE") || occursin("wezterm", term) || program == "wezterm") &&
        return :osc777
    (
        occursin("foot", term) ||
        occursin("rxvt", term) ||
        env_set(env, "VTE_VERSION") ||
        program == "warpterminal"
    ) && return :osc777
    (program == "iterm.app" || env_set(env, "WT_SESSION") || env_set(env, "ConEmuPID")) &&
        return :osc9
    program == "apple_terminal" && return :bell
    return :osc9
end

"Strip control characters (and optionally semicolons) so text cannot break an OSC payload."
function sanitize_osc_text(
    s::AbstractString;
    allow_semicolon::Bool = true,
    limit::Int = 200,
)
    io = IOBuffer()
    for c in s
        if iscntrl(c) || (!allow_semicolon && c == ';')
            write(io, ' ')
        else
            write(io, c)
        end
    end
    cleaned = strip(replace(String(take!(io)), r" {2,}" => " "))
    length(cleaned) <= limit && return String(cleaned)
    return String(first(cleaned, max(limit - 1, 0))) * "…"
end

function format_osc(protocol::Symbol, title::AbstractString, body::AbstractString)
    protocol === :off && return ""
    protocol === :bell && return "\a"
    if protocol === :osc9
        t = sanitize_osc_text(title; limit = 80)
        b = sanitize_osc_text(body; limit = 200)
        msg = isempty(t) ? b : (isempty(b) ? t : "$t: $b")
        return "\e]9;$msg\e\\"
    elseif protocol === :osc777
        t = sanitize_osc_text(title; allow_semicolon = false, limit = 80)
        b = sanitize_osc_text(body; limit = 200)
        return "\e]777;notify;$t;$b\e\\"
    elseif protocol === :osc99
        t = sanitize_osc_text(title; allow_semicolon = false, limit = 80)
        b = sanitize_osc_text(body; limit = 200)
        return "\e]99;i=1:d=0;$t\e\\\e]99;i=1:d=1:p=body;$b\e\\"
    end
    throw(ArgumentError("unknown notification protocol `$(repr(protocol))`"))
end

"Wrap an OSC sequence in DCS passthrough when running inside `tmux` or `screen`."
function wrap_multiplexer(seq::String, env::AbstractDict{String, String})
    isempty(seq) && return seq
    if env_set(env, "TMUX")
        return "\ePtmux;" * replace(seq, "\e" => "\e\e") * "\e\\"
    elseif env_set(env, "STY")
        return "\eP" * seq * "\e\\"
    end
    return seq
end

"""
    notification_sequence(mode, title, body; env = ENV) -> String

Format the escape sequence for `mode` (`:off`, `:auto`, `:osc9`, `:osc777`,
`:osc99`, or `:bell`), wrapping OSC payloads in `tmux`/`screen` passthrough when
applicable.
"""
function notification_sequence(
    mode::Symbol,
    title::AbstractString,
    body::AbstractString;
    env::AbstractDict{String, String} = ENV,
)
    mode === :off && return ""
    protocol = mode === :auto ? detect_notify_protocol(env) : mode
    seq = format_osc(protocol, title, body)
    return protocol === :bell ? seq : wrap_multiplexer(seq, env)
end

"Write a notification escape sequence to `io` when `io` is a terminal. Never throws."
function emit_notification!(
    io::IO,
    mode::Symbol,
    title::AbstractString,
    body::AbstractString;
    env::AbstractDict{String, String} = ENV,
)
    mode === :off && return false
    can_notify(io) || return false
    seq = notification_sequence(mode, title, body; env)
    isempty(seq) && return false
    try
        print(io, seq)
        flush(io)
        return true
    catch
        return false
    end
end

"Short project/pipeline label for notification titles."
function build_label(rootdir::AbstractString, owner::Union{Nothing, Tuple{Symbol, String}})
    proj = basename(rstrip(String(rootdir), ('/', '\\')))
    if owner !== nothing && first(owner) !== :default
        pname = string(first(owner))
        return isempty(proj) ? pname : "$proj/$pname"
    end
    return proj
end

function notify_build_done(
    io::IO,
    mode::Symbol,
    min_seconds::Float64,
    sm::BuildSummary,
    warned::Set{String},
    rootdir::AbstractString,
    owner::Union{Nothing, Tuple{Symbol, String}},
    elapsed::Float64;
    env::AbstractDict{String, String} = ENV,
)
    mode === :off && return false
    elapsed < min_seconds && return false
    label = build_label(rootdir, owner)
    prefix = isempty(label) ? "Archer" : "Archer ($label)"
    title = isempty(sm.errored) ? "$prefix finished" : "$prefix finished with errors"
    parts = String["$(length(sm.built)) built"]
    isempty(sm.restored) || push!(parts, "$(length(sm.restored)) restored")
    push!(parts, "$(length(sm.skipped)) up to date")
    isempty(sm.errored) || push!(parts, "$(length(sm.errored)) errored")
    isempty(sm.blocked) || push!(parts, "$(length(sm.blocked)) blocked")
    isempty(warned) || push!(parts, "$(length(warned)) with warnings")
    body = join(parts, ", ") * " ($(format_seconds(elapsed)))"
    return emit_notification!(io, mode, title, body; env)
end

function notify_build_failed(
    io::IO,
    mode::Symbol,
    min_seconds::Float64,
    err,
    rootdir::AbstractString,
    owner::Union{Nothing, Tuple{Symbol, String}},
    elapsed::Float64;
    env::AbstractDict{String, String} = ENV,
)
    mode === :off && return false
    elapsed < min_seconds && return false
    label = build_label(rootdir, owner)
    prefix = isempty(label) ? "Archer" : "Archer ($label)"
    title = "$prefix failed"
    body = "$(error_message(err; limit = 160)) ($(format_seconds(elapsed)))"
    return emit_notification!(io, mode, title, body; env)
end

@testitem "notify preferences load from LocalPreferences.toml and validate inputs" setup = [
    JETChecks,
] begin
    using Archer: notify_preference, notify_min_seconds_preference, check_notify
    @test notify_preference() === :off
    @test notify_min_seconds_preference() == 0.0
    @test check_notify(false) === :off
    @test check_notify(true) === :auto
    for mode in (:off, :auto, :osc9, :osc777, :osc99, :bell)
        @test check_notify(mode) === mode
    end
    @test_throws ArgumentError check_notify(:desktop)
    @test_call notify_preference()
    @test_call notify_min_seconds_preference()
    @test_call check_notify(:osc777)

    mktempdir() do dir
        # Fresh project directory per case so Base.TOML_CACHE cannot serve a
        # stale parse when rapid overwrites on Windows keep the same mtime/size.
        function with_prefs(f, body)
            mktempdir(dir) do pref_dir
                write(
                    joinpath(pref_dir, "Project.toml"),
                    "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
                )
                write(joinpath(pref_dir, "LocalPreferences.toml"), "[Archer]\n" * body)
                pushfirst!(LOAD_PATH, pref_dir)
                try
                    return f()
                finally
                    popfirst!(LOAD_PATH)
                end
            end
        end

        with_prefs("notify = true\nnotify_min_seconds = 15\n") do
            @test notify_preference() === :auto
            @test notify_min_seconds_preference() == 15.0
        end

        with_prefs("notify = false\nnotify_min_seconds = 2.5\n") do
            @test notify_preference() === :off
            @test notify_min_seconds_preference() == 2.5
        end

        for mode in ("off", "auto", "osc9", "osc777", "osc99", "bell")
            with_prefs("notify = \"$mode\"\n") do
                @test notify_preference() === Symbol(mode)
            end
        end

        with_prefs("notify = \"toast\"\n") do
            @test_throws "the `notify` preference" notify_preference()
        end

        with_prefs("notify = 9\n") do
            @test_throws "the `notify` preference" notify_preference()
        end

        with_prefs("notify_min_seconds = -1\n") do
            @test_throws "the `notify_min_seconds` preference" notify_min_seconds_preference()
        end

        with_prefs("notify_min_seconds = true\n") do
            @test_throws "the `notify_min_seconds` preference" notify_min_seconds_preference()
        end

        with_prefs("notify_min_seconds = \"fast\"\n") do
            @test_throws "the `notify_min_seconds` preference" notify_min_seconds_preference()
        end
    end
end

@testitem "notification protocol detection and OSC formatting" setup = [JETChecks] begin
    using Archer: detect_notify_protocol, notification_sequence, sanitize_osc_text

    env(pairs...) = Dict{String, String}(pairs...)

    # Terminal auto-detection
    @test detect_notify_protocol(env("TERM" => "xterm-ghostty")) === :osc777
    @test detect_notify_protocol(env("TERM_PROGRAM" => "rex")) === :osc777
    @test detect_notify_protocol(env("TERM_PROGRAM" => "ghostty")) === :osc777
    @test detect_notify_protocol(env("TERM_PROGRAM" => "WezTerm")) === :osc777
    @test detect_notify_protocol(env("TERM" => "foot")) === :osc777
    @test detect_notify_protocol(env("VTE_VERSION" => "7600")) === :osc777
    @test detect_notify_protocol(env("TERM" => "xterm-kitty")) === :osc99
    @test detect_notify_protocol(env("KITTY_WINDOW_ID" => "1")) === :osc99
    @test detect_notify_protocol(env("TERM_PROGRAM" => "iTerm.app")) === :osc9
    @test detect_notify_protocol(env("WT_SESSION" => "abc")) === :osc9
    @test detect_notify_protocol(env("TERM_PROGRAM" => "Apple_Terminal")) === :bell
    @test detect_notify_protocol(env("TERM" => "xterm-256color")) === :osc9
    @test detect_notify_protocol(env()) === :osc9

    # Formatting for each mode
    plain = env()
    @test notification_sequence(:off, "T", "B"; env = plain) == ""
    @test notification_sequence(:bell, "T", "B"; env = plain) == "\a"
    @test notification_sequence(:osc9, "T", "B"; env = plain) == "\e]9;T: B\e\\"
    @test notification_sequence(:osc777, "T", "B"; env = plain) == "\e]777;notify;T;B\e\\"
    @test notification_sequence(:osc99, "T", "B"; env = plain) ==
        "\e]99;i=1:d=0;T\e\\\e]99;i=1:d=1:p=body;B\e\\"
    @test notification_sequence(:auto, "T", "B"; env = env("TERM" => "xterm-ghostty")) ==
        "\e]777;notify;T;B\e\\"

    # Sanitization strips control characters and semicolons in titles
    @test sanitize_osc_text("hi\e[31m\nthere\a") == "hi [31m there"
    @test notification_sequence(:osc777, "A;B\nC", "body\e\\bad"; env = plain) ==
        "\e]777;notify;A B C;body \\bad\e\\"
    @test length(sanitize_osc_text("x"^300; limit = 20)) == 20
    @test endswith(sanitize_osc_text("x"^300; limit = 20), "…")

    # tmux and GNU screen DCS passthrough (never wraps BEL)
    tmux_env = env("TMUX" => "/tmp/tmux-1000/default,123,0")
    @test notification_sequence(:osc777, "T", "B"; env = tmux_env) ==
        "\ePtmux;\e\e]777;notify;T;B\e\e\\\e\\"
    @test notification_sequence(:bell, "T", "B"; env = tmux_env) == "\a"

    screen_env = env("STY" => "1234.pts-0.host")
    @test notification_sequence(:osc9, "T", "B"; env = screen_env) ==
        "\eP\e]9;T: B\e\\\e\\"
    @test notification_sequence(:bell, "T", "B"; env = screen_env) == "\a"

    @test_call detect_notify_protocol(plain)
    @test_call notification_sequence(:osc777, "T", "B"; env = tmux_env)
end

@testitem "make_targets emits notifications on completion and failure only on terminals" setup = [
    JETChecks,
] begin
    mktempdir() do dir
        p = assemble_pipeline(target(:a, () -> 1), target(:b, a -> a + 1))
        store = joinpath(dir, "_targets")

        # Non-TTY io never gets escape codes even when notify is explicitly set
        buf = IOBuffer()
        make_targets(p; store, root = dir, io = buf, notify = :osc777)
        out = String(take!(buf))
        @test !occursin("\e]777;", out)

        # With TTY simulation enabled, success emits OSC 777 after the summary
        buf = IOBuffer()
        Archer.with(Archer.NOTIFY_NON_TTY => true) do
            make_targets(p; store, root = dir, io = buf, force = true, notify = :osc777)
        end
        out = String(take!(buf))
        @test occursin("summary: 2 built", out)
        @test occursin("\e]777;notify;Archer (", out)
        @test occursin("finished;2 built, 0 up to date (", out)

        # notify = false / :off emits nothing
        buf = IOBuffer()
        Archer.with(Archer.NOTIFY_NON_TTY => true) do
            make_targets(p; store, root = dir, io = buf, notify = false)
        end
        @test !occursin("\e]", String(take!(buf)))

        # Failure emits a failure notification and rethrows
        bad = assemble_pipeline(target(:boom, () -> error("kaboom")))
        bad_store = joinpath(dir, "_bad")
        buf = IOBuffer()
        Archer.with(Archer.NOTIFY_NON_TTY => true) do
            @test_throws "kaboom" make_targets(
                bad;
                store = bad_store,
                root = dir,
                io = buf,
                notify = :osc9,
            )
        end
        out = String(take!(buf))
        @test occursin("\e]9;Archer (", out)
        @test occursin("failed: ", out)
        @test occursin("kaboom", out)

        # keep_going = true emits "finished with errors"
        buf = IOBuffer()
        Archer.with(Archer.NOTIFY_NON_TTY => true) do
            make_targets(
                bad;
                store = bad_store,
                root = dir,
                io = buf,
                keep_going = true,
                notify = :osc777,
            )
        end
        out = String(take!(buf))
        @test occursin("finished with errors;0 built, 0 up to date, 1 errored (", out)

        # InterruptException does not emit a notification
        interrupted = assemble_pipeline(target(:halt, () -> throw(InterruptException())))
        buf = IOBuffer()
        Archer.with(Archer.NOTIFY_NON_TTY => true) do
            @test_throws InterruptException make_targets(
                interrupted;
                store = joinpath(dir, "_int"),
                root = dir,
                io = buf,
                notify = :osc777,
            )
        end
        @test !occursin("\e]777;", String(take!(buf)))

        # LocalPreferences.toml controls notify and notify_min_seconds
        function with_prefs(f, body)
            mktempdir(dir) do pref_dir
                write(
                    joinpath(pref_dir, "Project.toml"),
                    "[deps]\nArcher = \"ccd79084-dcf1-4aa0-8fea-6744ff5e7af6\"\n",
                )
                write(joinpath(pref_dir, "LocalPreferences.toml"), "[Archer]\n" * body)
                pushfirst!(LOAD_PATH, pref_dir)
                try
                    return f()
                finally
                    popfirst!(LOAD_PATH)
                end
            end
        end

        # Below min_seconds: suppressed
        with_prefs("notify = \"osc777\"\nnotify_min_seconds = 60\n") do
            buf = IOBuffer()
            Archer.with(Archer.NOTIFY_NON_TTY => true) do
                make_targets(p; store, root = dir, io = buf)
            end
            @test !occursin("\e]777;", String(take!(buf)))
        end

        # min_seconds = 0: emits from preference, and explicit notify = false overrides
        with_prefs("notify = \"osc777\"\nnotify_min_seconds = 0\n") do
            buf = IOBuffer()
            Archer.with(Archer.NOTIFY_NON_TTY => true) do
                make_targets(p; store, root = dir, io = buf)
            end
            @test occursin("\e]777;notify;", String(take!(buf)))

            buf = IOBuffer()
            Archer.with(Archer.NOTIFY_NON_TTY => true) do
                make_targets(p; store, root = dir, io = buf, notify = false)
            end
            @test !occursin("\e]777;", String(take!(buf)))
        end

        @test_call make_targets(p; store, root = dir, io = devnull, notify = :osc777)

        # Named pipeline label includes pipeline name
        @test Archer.build_label("/tmp/MyProject", (:prep, "/tmp/MyProject/pipelines/prep/_targets.jl")) ==
            "MyProject/prep"
        @test Archer.build_label("/tmp/MyProject", (:default, "/tmp/MyProject/_targets.jl")) ==
            "MyProject"

        # Invalid notify fails fast even for fresh = true
        script = joinpath(dir, "_targets.jl")
        write(script, "assemble_pipeline(target(:a, () -> 1))\n")
        @test_throws ArgumentError make_targets(
            ;
            script,
            store = joinpath(dir, "_fresh"),
            root = dir,
            fresh = true,
            io = devnull,
            notify = :invalid,
        )
    end
end
