# PTY driver for recording the `errors-picker` asciinema cast in a real
# interactive Julia REPL so both `pick_errors()` (alternate screen) and
# `Debugger.jl` (`Base.active_repl`, `break_on(:error)` and stepping) run
# natively. Invoked by `docs/casts.jl` under `asciinema rec`.

struct Winsize
    row::UInt16
    col::UInt16
    xpixel::UInt16
    ypixel::UInt16
end

function open_pty(rows::Int, cols::Int)
    master = Ref{Cint}(-1)
    slave = Ref{Cint}(-1)
    ws = Ref(Winsize(UInt16(rows), UInt16(cols), 0x0000, 0x0000))
    ret = try
        ccall(
            :openpty,
            Cint,
            (Ptr{Cint}, Ptr{Cint}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Winsize}),
            master,
            slave,
            C_NULL,
            C_NULL,
            ws,
        )
    catch
        ccall(
            (:openpty, "libutil.so.1"),
            Cint,
            (Ptr{Cint}, Ptr{Cint}, Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Winsize}),
            master,
            slave,
            C_NULL,
            C_NULL,
            ws,
        )
    end
    ret == 0 || error("openpty failed with status $ret")
    return master[], slave[]
end

const ANSI_RE = r"\e\[[0-9;?]*[ -/]*[@-~]|\e\][^\a\e]*(?:\a|\e\\)|\e[()][A-Za-z0-9]"
strip_ansi(s::AbstractString) = replace(String(s), ANSI_RE => "")

function parse_size(size_str::AbstractString)
    cols_s, rows_s = split(size_str, 'x')
    return parse(Int, rows_s), parse(Int, cols_s)
end

function main()
    size_str = isempty(ARGS) ? "100x26" : ARGS[1]
    rows, cols = parse_size(size_str)
    julia_bin = first(Base.julia_cmd().exec)

    # Ensure Debugger.jl is reachable and precompiled before opening the cast
    check = run(
        ignorestatus(
            `$julia_bin --project=. --startup-file=no -e "Base.find_package(\"Debugger\") === nothing && exit(1)"`,
        ),
    )
    success(check) || error(
        "recording `errors-picker` needs Debugger.jl in your global or examples environment: " *
            "install it with `julia -e 'using Pkg; Pkg.add(\"Debugger\")'`",
    )

    master_fd_int, slave_fd_int = open_pty(rows, cols)
    master_io = Base.TTY(RawFD(master_fd_int))
    slave_fd = RawFD(slave_fd_int)

    # Use the resolved Julia binary directly (avoids juliaup version banners),
    # disable auto-precompilation inside the recorded REPL, and briefly flash
    # action keys (`[d: debug]`, `[s: step]`, `[q: exit]`) before screen changes.
    child_cmd = addenv(
        `$julia_bin --project=. --threads=4,1 --startup-file=no -i --banner=no`,
        "JULIA_PKG_PRECOMPILE_AUTO" => "0",
        "JULIAUP_UPDATE_CHECK" => "0",
        "ARCHER_PICKER_KEY_FLASH" => "0.9",
    )
    proc = run(
        pipeline(child_cmd; stdin = slave_fd, stdout = slave_fd, stderr = slave_fd);
        wait = false,
    )
    ccall(:close, Cint, (Cint,), slave_fd_int)

    buf_lock = ReentrantLock()
    buf = IOBuffer()
    cond = Condition()

    reader = @async begin
        try
            while isopen(master_io)
                chunk = readavailable(master_io)
                isempty(chunk) && break
                write(stdout, chunk)
                flush(stdout)
                lock(buf_lock) do
                    write(buf, chunk)
                    # Keep a bounded rolling window for pattern matching
                    if buf.size > 65536
                        data = String(take!(buf))
                        write(buf, last(data, 32768))
                    end
                end
                notify(cond)
            end
        catch e
            e isa Base.IOError || rethrow()
        finally
            notify(cond)
        end
    end

    function clear_buf!()
        lock(buf_lock) do
            truncate(buf, 0)
        end
        return nothing
    end

    function snapshot_clean()
        raw = lock(buf_lock) do
            String(copy(buf.data[1:buf.size]))
        end
        return strip_ansi(raw)
    end

    function wait_for(needle::AbstractString; timeout::Float64 = 90.0)
        deadline = time() + timeout
        while true
            clean = snapshot_clean()
            occursin(needle, clean) && return nothing
            if istaskdone(reader)
                error("child REPL exited while waiting for $(repr(needle)); tail:\n$(last(clean, 400))")
            end
            if time() > deadline
                error("timed out waiting for $(repr(needle)); tail:\n$(last(clean, 400))")
            end
            t = Timer(0.25)
            @async (wait(t); notify(cond))
            wait(cond)
            close(t)
        end
    end

    function send_raw(bytes::AbstractString)
        write(master_io, bytes)
        flush(master_io)
        return nothing
    end

    function type_text(text::AbstractString; delay::Float64 = 0.075)
        for c in text
            write(master_io, string(c))
            flush(master_io)
            sleep(delay)
        end
        return nothing
    end

    function send_cmd(
        cmd::AbstractString,
        expect::AbstractString;
        pause::Float64 = 1.6,
        before_enter::Float64 = 0.45,
    )
        sleep(pause)
        type_text(cmd)
        sleep(before_enter)
        # Clear AFTER typing so `wait_for(expect)` never matches the echoed prompt.
        clear_buf!()
        send_raw("\r")
        wait_for(expect)
        return nothing
    end

    try
        wait_for("julia>")

        # 1. Load Archer + Debugger and run the errors_macros pipeline
        send_cmd("using Archer, Debugger", "julia>"; pause = 0.7)
        send_cmd("make_targets(pipeline = :errors_macros, force = true)", "julia>"; pause = 1.0)

        # 2. Open pick_errors() on the broken targets
        send_cmd("pick_errors(pipeline = :errors_macros)", "Errors>"; pause = 1.6)

        # 3. Inspect `analysis` (25-frame nested stacktrace) and scroll slowly with vim keys
        sleep(1.8)
        clear_buf!()
        send_raw("\r")
        wait_for("esc: back")
        sleep(1.8)
        send_raw("\x05") # Ctrl-E: scroll down one line
        sleep(1.1)
        send_raw("\x05") # Ctrl-E: scroll down one more line
        sleep(1.1)
        send_raw("\x04") # Ctrl-D: half-page down
        sleep(1.5)
        send_raw("\x19") # Ctrl-Y: scroll up one line
        sleep(1.1)
        send_raw("\x15") # Ctrl-U: half-page up

        # 4. Press `d` -> Debugger.jl with `break_on(:error)` and `trace_guided`
        sleep(1.8)
        clear_buf!()
        send_raw("d")
        wait_for("1|debug>")
        send_cmd("up", "2|debug>"; pause = 2.0, before_enter = 0.5)
        send_cmd("up", "3|debug>"; pause = 1.8, before_enter = 0.5)
        send_cmd("fr", "3|debug>"; pause = 1.8, before_enter = 0.5)
        send_cmd("q", "Press any key"; pause = 2.4, before_enter = 0.4)

        # Single keystroke returns straight to `pick_errors()`
        sleep(1.2)
        clear_buf!()
        send_raw(" ")
        wait_for("esc: back")

        # 5. Return to list (`Esc`), fuzzy-filter to `model_fit`, and step-debug (`s`)
        sleep(1.2)
        clear_buf!()
        send_raw("\e")
        wait_for("Errors>")
        sleep(1.3)
        type_text("mod"; delay = 0.22)
        sleep(1.2)
        clear_buf!()
        send_raw("\r")
        wait_for("esc: back")

        # Press `s` -> `stop = :failing_frame` (pauses at entry of `check_invertible` before throw)
        sleep(1.8)
        clear_buf!()
        send_raw("s")
        wait_for("1|debug>")
        send_cmd("n", "1|debug>"; pause = 2.0, before_enter = 0.5)
        send_cmd("n", "1|debug>"; pause = 1.8, before_enter = 0.5)
        send_cmd("fr", "1|debug>"; pause = 1.8, before_enter = 0.5)
        send_cmd("bt", "1|debug>"; pause = 2.0, before_enter = 0.5)
        send_cmd("q", "Press any key"; pause = 2.4, before_enter = 0.4)

        # Single keystroke returns to picker, then `q` -> exit prompt -> `l` to log `.targets.log`
        sleep(1.2)
        clear_buf!()
        send_raw(" ")
        wait_for("esc: back")
        sleep(1.2)
        clear_buf!()
        send_raw("q")
        wait_for("On exit:")
        sleep(1.8)
        clear_buf!()
        send_raw("l")
        wait_for("julia>")

        sleep(1.8)
        send_raw("\x04")
        wait(proc)
        wait(reader)
    finally
        isopen(master_io) && close(master_io)
        rm(".targets.log"; force = true)
    end
    return nothing
end

main()
