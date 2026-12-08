using Archer
include_pipeline()   # models.jl

@pipeline begin
    @target clean  from = :prep
    @target fit    = fit_mean(clean)
    @target report = summarize_fit(fit)
end
