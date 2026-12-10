module ArcherInfiltratorExt

# Loaded automatically once Infiltrator.jl is loaded (`using Infiltrator`):
# enables `debug_target(...; backend = :infiltrator)` (and `d` inside
# `pick_errors`) to drop directly into `infil>` at native speed with the failed
# target's saved workspace arguments, seed, error, and `_rerun()` bound.

using Infiltrator: Infiltrator
using Archer: Archer, entry_method_of

Archer.debugger_backend_available(::Val{:infiltrator}) = true

function Archer.run_target_debugger(
    ::Val{:infiltrator},
    f,
    args::Vector{Any},
    target_mod::Module,
    ws::Dict{String, Any},
    key::String,
    traceback::Vector{String},
    root::String,
    compile::Symbol,
)
    locals = Dict{Symbol, Any}()
    for (k, v) in pairs(ws["args"])
        locals[k] = v
    end
    locals[:_target] = key
    locals[:_f] = f
    locals[:_args] = args
    locals[:_seed] = ws["seed"]
    locals[:_error] = ws["error"]
    locals[:_traceback] = traceback
    locals[:_rerun] = () -> Base.invokelatest(f, args...)

    entry = entry_method_of(f, args)
    file = entry === nothing ? "<target $key>" : string(entry.file)
    line = entry === nothing ? 0 : Int(entry.line)

    arg_names = join(string.(keys(ws["args"])), ", ")
    println(
        "Infiltrating target `$key` (args: ",
        isempty(arg_names) ? "none" : arg_names,
        "; call `_rerun()` to re-execute, `@exit` to leave)...",
    )
    return Infiltrator.infiltrate(target_mod, locals, file, line)
end

end
