using Archer
include_pipeline()   # every .jl file of pipelines/prep/: here, cleaning.jl

@pipeline begin
    @target raw_file = "data/raw.csv"  format = :file
    @target raw      = parse.(Float64, split(read(raw_file, String)))
    @target clean    = drop_nan(raw)
end
