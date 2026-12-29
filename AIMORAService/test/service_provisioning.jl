# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
using SHA
using Test

@testset "AIMORAService provisioning fingerprinting, stale-cache detection, and concurrency" begin
    service_root = normpath(joinpath(@__DIR__, ".."))
    provision_script = joinpath(service_root, "bin", "aimora-service-provision.jl")
    @test isfile(provision_script)

    julia_exe = joinpath(Sys.BINDIR, Base.julia_exename())

    # 1. --help and invalid option handling
    help_out = read(`$julia_exe --startup-file=no --project=$service_root $provision_script --help`, String)
    @test occursin("aimora-service-provision.jl", help_out)
    @test occursin("--check-only", help_out)

    bad_err = IOBuffer()
    bad_proc = run(pipeline(
        ignorestatus(`$julia_exe --startup-file=no --project=$service_root $provision_script --unknown-flag`);
        stderr = bad_err,
    ))
    @test bad_proc.exitcode == 2
    @test occursin("AIMORA_SERVICE_PROVISION_ERROR\tINVALID_ARGUMENT", String(take!(bad_err)))

    # 2. Fresh depot requires provisioning (--check-only exits 3)
    mktempdir() do fresh_depot
        env_fresh = merge(copy(ENV), Dict("JULIA_DEPOT_PATH" => fresh_depot))
        out1 = IOBuffer()
        p1 = run(pipeline(
            ignorestatus(setenv(`$julia_exe --startup-file=no --project=$service_root $provision_script --check-only`, env_fresh));
            stdout = out1,
        ))
        txt1 = strip(String(take!(out1)))
        @test p1.exitcode == 3
        @test startswith(txt1, "AIMORA_SERVICE_PROVISION_REQUIRED\t")
        fingerprint = split(txt1, '\t')[2]
        @test length(fingerprint) == 64

        # 3. Stale/missing cache despite a matching stamp file must STILL require provisioning!
        version_dir = "v$(VERSION.major).$(VERSION.minor)"
        patch_tag = replace(string(VERSION), r"[^0-9A-Za-z._-]" => "_")
        env_hash = bytes2hex(sha256(realpath(joinpath(service_root, "Project.toml"))))[1:16]
        stamp_file = joinpath(fresh_depot, "compiled", version_dir, "aimora_service_provision_v$(patch_tag)_$(env_hash).stamp")
        mkpath(dirname(stamp_file))
        write(stamp_file, fingerprint * "\n")

        out2 = IOBuffer()
        p2 = run(pipeline(
            ignorestatus(setenv(`$julia_exe --startup-file=no --project=$service_root $provision_script --check-only`, env_fresh));
            stdout = out2,
        ))
        @test p2.exitcode == 3
        @test startswith(strip(String(take!(out2))), "AIMORA_SERVICE_PROVISION_REQUIRED\t")

        # Even if an empty/corrupt dummy .ji file is planted alongside the stamp, Base.isprecompiled rejects it!
        dummy_ji_dir = joinpath(fresh_depot, "compiled", version_dir, "AIMORAService")
        mkpath(dummy_ji_dir)
        write(joinpath(dummy_ji_dir, "fake_corrupt.ji"), "not a valid ji cache")
        out3 = IOBuffer()
        p3 = run(pipeline(
            ignorestatus(setenv(`$julia_exe --startup-file=no --project=$service_root $provision_script --check-only`, env_fresh));
            stdout = out3,
        ))
        @test p3.exitcode == 3
        @test startswith(strip(String(take!(out3))), "AIMORA_SERVICE_PROVISION_REQUIRED\t")
    end

    # 4. Opt-level change changes fingerprint deterministically
    mktempdir() do depot_a
        env_a = merge(copy(ENV), Dict("JULIA_DEPOT_PATH" => depot_a))
        out_o1 = IOBuffer()
        p_o1 = run(pipeline(
            ignorestatus(setenv(`$julia_exe --startup-file=no -O1 --project=$service_root $provision_script --check-only`, env_a));
            stdout = out_o1,
        ))
        out_o2 = IOBuffer()
        p_o2 = run(pipeline(
            ignorestatus(setenv(`$julia_exe --startup-file=no -O2 --project=$service_root $provision_script --check-only`, env_a));
            stdout = out_o2,
        ))
        @test p_o1.exitcode == 3 && p_o2.exitcode == 3
        fp_o1 = split(strip(String(take!(out_o1))), '\t')[2]
        fp_o2 = split(strip(String(take!(out_o2))), '\t')[2]
        @test fp_o1 != fp_o2
    end

    # 5. Concurrent provisioning serializes on the per-project pidlock without corrupting the stamp
    active_depot = first(DEPOT_PATH)
    version_dir = "v$(VERSION.major).$(VERSION.minor)"
    patch_tag = replace(string(VERSION), r"[^0-9A-Za-z._-]" => "_")
    env_hash = bytes2hex(sha256(realpath(joinpath(service_root, "Project.toml"))))[1:16]
    stamp_file = joinpath(active_depot, "compiled", version_dir, "aimora_service_provision_v$(patch_tag)_$(env_hash).stamp")
    lock_file = stamp_file * ".lock"
    pkgid = Base.PkgId(Base.UUID("54bbdfc6-6134-4d5a-90dd-4d1a26642ec2"), "AIMORAService")
    if isdefined(Base, :isprecompiled) && !isempty(Base.find_all_in_cache_path(pkgid)) && Base.isprecompiled(pkgid)
        # When the active depot already has a valid cache, verify two concurrent runs both exit 0
        # and serialize cleanly through the pidlock when the stamp is removed.
        had_stamp = isfile(stamp_file)
        saved_stamp = had_stamp ? read(stamp_file, String) : nothing
        try
            isfile(stamp_file) && rm(stamp_file; force = true)
            out_a = IOBuffer()
            out_b = IOBuffer()
            t_a = @async run(pipeline(`$julia_exe --startup-file=no --project=$service_root $provision_script`; stdout = out_a, stderr = devnull))
            t_b = @async run(pipeline(`$julia_exe --startup-file=no --project=$service_root $provision_script`; stdout = out_b, stderr = devnull))
            p_a = fetch(t_a)
            p_b = fetch(t_b)
            @test p_a.exitcode == 0 && p_b.exitcode == 0
            lines = [strip(String(take!(out_a))), strip(String(take!(out_b)))]
            @test all(l -> occursin("AIMORA_SERVICE_PROVISION_READY\t", l), lines)
            @test any(l -> occursin("\tcached_after_wait\t", l) || occursin("\tcached\t", l), lines)
            @test isfile(stamp_file)
            @test !isfile(lock_file)
        finally
            if had_stamp && saved_stamp !== nothing
                mkpath(dirname(stamp_file))
                write(stamp_file, saved_stamp)
            end
        end
    end

    # 6. Local dependency equipment/models.toml and equipment/system.toml changes invalidate fingerprint
    mktempdir() do tmp_root
        dep_dir = joinpath(tmp_root, "FakeDep")
        proj_dir = joinpath(tmp_root, "FakeApp")
        mkpath(joinpath(dep_dir, "src"))
        mkpath(joinpath(dep_dir, "equipment"))
        mkpath(joinpath(proj_dir, "src"))
        write(joinpath(dep_dir, "Project.toml"), "name = \"FakeDep\"\nuuid = \"11111111-1111-1111-1111-111111111111\"\n")
        write(joinpath(dep_dir, "src", "FakeDep.jl"), "module FakeDep end\n")
        write(joinpath(dep_dir, "equipment", "models.toml"), "version = 1\n")
        write(joinpath(dep_dir, "equipment", "system.toml"), "freq_hz = 50.0\n")
        write(
            joinpath(proj_dir, "Project.toml"),
            "name = \"FakeApp\"\nuuid = \"22222222-2222-2222-2222-222222222222\"\n\n[deps]\nFakeDep = \"11111111-1111-1111-1111-111111111111\"\n\n[sources]\nFakeDep = {path = \"../FakeDep\"}\n",
        )
        write(joinpath(proj_dir, "src", "FakeApp.jl"), "module FakeApp end\n")

        depot_eq = joinpath(tmp_root, "depot")
        env_eq = merge(copy(ENV), Dict("JULIA_DEPOT_PATH" => depot_eq))
        function check_fp()
            out = IOBuffer()
            p = run(pipeline(
                ignorestatus(setenv(`$julia_exe --startup-file=no --project=$proj_dir $provision_script --check-only`, env_eq));
                stdout = out,
            ))
            @test p.exitcode == 3
            return split(strip(String(take!(out))), '\t')[2]
        end
        fp_base = check_fp()
        write(joinpath(dep_dir, "equipment", "models.toml"), "version = 2\n")
        fp_models = check_fp()
        @test fp_models != fp_base
        write(joinpath(dep_dir, "equipment", "system.toml"), "freq_hz = 60.0\n")
        fp_system = check_fp()
        @test fp_system != fp_models
    end
end
