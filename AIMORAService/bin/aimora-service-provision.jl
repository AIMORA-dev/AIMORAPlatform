#!/usr/bin/env julia
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0
#
# Reusable cross-platform provisioning and precompilation entrypoint for AIMORAService.
# Separates cold depot compilation from service socket readiness while preserving
# deterministic cache invalidation across source, environment, Julia version, and
# compiler flag changes.

using FileWatching.Pidfile: mkpidlock
import SHA
using TOML
using UUIDs

const SERVICE_PKG_NAME = "AIMORAService"
const SERVICE_PKG_UUID = UUID("54bbdfc6-6134-4d5a-90dd-4d1a26642ec2")
const PKG_STDLIB_UUID = UUID("44cfe95a-1eb2-52ea-b672-e2afdf69b78f")
const PROVISION_SCHEMA_VERSION = "aimora-service-provision-v2"
const _FINGERPRINT_DATA_EXTENSIONS = (".jl", ".toml", ".json", ".yaml", ".yml", ".svg")

function _usage()
    return """
Usage: aimora-service-provision.jl [--check-only] [--force] [--help]

Provision and precompile AIMORAService and its local package graph in the active
Julia project and depot before launching aimora-service.jl.

Options:
  --check-only   Verify whether a valid precompiled cache matches the current fingerprint
                 (exit 0 if cached, exit 3 if provisioning is required).
  --force        Force re-precompilation even when the cache fingerprint matches.
  --help         Show this help message.
"""
end

function _parse_args(args::Vector{String})
    check_only = false
    force = false
    help = false
    for arg in args
        if arg == "--check-only"
            check_only = true
        elseif arg == "--force"
            force = true
        elseif arg == "--help"
            help = true
        else
            println(stderr, "AIMORA_SERVICE_PROVISION_ERROR\tINVALID_ARGUMENT\t", arg)
            return nothing
        end
    end
    return (; check_only, force, help)
end

function _update_file_hash!(ctx::SHA.SHA2_256_CTX, label::AbstractString, path::AbstractString)
    SHA.update!(ctx, codeunits(String(label)))
    SHA.update!(ctx, UInt8[0x00])
    if isfile(path)
        SHA.update!(ctx, UInt8[0x01])
        SHA.update!(ctx, read(path))
    else
        SHA.update!(ctx, UInt8[0x00])
    end
    SHA.update!(ctx, UInt8[0x00])
    return nothing
end

function _update_package_tree_hash!(ctx::SHA.SHA2_256_CTX, label::AbstractString, root::AbstractString)
    SHA.update!(ctx, codeunits("pkg:" * String(label)))
    SHA.update!(ctx, UInt8[0x00])
    if !isdir(root)
        SHA.update!(ctx, UInt8[0x00])
        return nothing
    end
    _update_file_hash!(ctx, "Project.toml", joinpath(root, "Project.toml"))
    _update_file_hash!(ctx, "Manifest.toml", joinpath(root, "Manifest.toml"))
    rel_files = String[]
    for subdir in (
        "src", "ext", "bin", "schema", "schemas", "generated",
        "assets", "data", "templates", "catalog", "catalogs",
        "equipment", "grammar", "metadata", "profiles", "symbols",
    )
        dir_path = joinpath(root, subdir)
        isdir(dir_path) || continue
        for (walk_root, subdirs, names) in walkdir(dir_path)
            filter!(d -> d != ".git", subdirs)
            for name in names
                any(ext -> endswith(name, ext), _FINGERPRINT_DATA_EXTENSIONS) || continue
                push!(rel_files, relpath(joinpath(walk_root, name), root))
            end
        end
    end
    sort!(rel_files)
    for rel in rel_files
        normalized = replace(rel, '\\' => '/')
        _update_file_hash!(ctx, normalized, joinpath(root, rel))
    end
    return nothing
end

function _collect_local_source_roots(project_dir::AbstractString)
    roots = Dict{String,String}()
    queue = String[abspath(project_dir)]
    visited = Set{String}()
    while !isempty(queue)
        current = popfirst!(queue)
        real_current = ispath(current) ? realpath(current) : current
        real_current in visited && continue
        push!(visited, real_current)
        proj_file = joinpath(real_current, "Project.toml")
        isfile(proj_file) || continue
        parsed = try
            TOML.parsefile(proj_file)
        catch
            continue
        end
        pkg_name = get(parsed, "name", basename(real_current))
        roots[String(pkg_name)] = real_current
        sources = get(parsed, "sources", nothing)
        if sources isa Dict
            for (dep_name, spec) in sources
                spec isa Dict || continue
                rel = get(spec, "path", nothing)
                rel isa AbstractString || continue
                dep_root = normpath(joinpath(real_current, String(rel)))
                if isdir(dep_root)
                    dep_real = realpath(dep_root)
                    roots[String(dep_name)] = dep_real
                    dep_real in visited || push!(queue, dep_real)
                end
            end
        end
    end
    return sort!(collect(roots); by = first)
end

function _compute_environment_fingerprint(project_file::AbstractString)
    project_dir = dirname(abspath(project_file))
    opts = Base.JLOptions()
    ctx = SHA.SHA2_256_CTX()
    for field in (
        PROVISION_SCHEMA_VERSION,
        string(VERSION),
        string(Sys.MACHINE),
        string(Sys.ARCH),
        "opt_level=$(opts.opt_level)",
        "compile_enabled=$(opts.compile_enabled)",
        "check_bounds=$(opts.check_bounds)",
        "project=$(realpath(project_file))",
        "depots=$(join(DEPOT_PATH, ';'))",
    )
        SHA.update!(ctx, codeunits(field))
        SHA.update!(ctx, UInt8[0x00])
    end
    _update_file_hash!(ctx, "active_Project.toml", project_file)
    _update_file_hash!(ctx, "active_Manifest.toml", joinpath(project_dir, "Manifest.toml"))
    for (pkg_name, pkg_root) in _collect_local_source_roots(project_dir)
        _update_package_tree_hash!(ctx, pkg_name, pkg_root)
    end
    return bytes2hex(SHA.digest!(ctx))
end

function _stamp_path(project_file::AbstractString)
    depot = isempty(DEPOT_PATH) ? joinpath(homedir(), ".julia") : first(DEPOT_PATH)
    version_dir = "v$(VERSION.major).$(VERSION.minor)"
    patch_tag = replace(string(VERSION), r"[^0-9A-Za-z._-]" => "_")
    env_hash = bytes2hex(SHA.sha256(realpath(project_file)))[1:16]
    return joinpath(depot, "compiled", version_dir, "aimora_service_provision_v$(patch_tag)_$(env_hash).stamp")
end

function _cache_is_valid(stamp_file::AbstractString, fingerprint::AbstractString)
    isfile(stamp_file) || return false
    stored = try
        strip(read(stamp_file, String))
    catch
        return false
    end
    stored == fingerprint || return false
    pkgid = Base.PkgId(SERVICE_PKG_UUID, SERVICE_PKG_NAME)
    cache_files = Base.find_all_in_cache_path(pkgid)
    (!isempty(cache_files) && any(isfile, cache_files)) || return false
    if isdefined(Base, :isprecompiled)
        isprecompiled_ok = try
            Base.isprecompiled(pkgid)
        catch
            false
        end
        isprecompiled_ok || return false
    end
    return true
end

function _write_stamp_atomically(stamp_file::AbstractString, fingerprint::AbstractString)
    mkpath(dirname(stamp_file))
    tmp = stamp_file * ".tmp.$(getpid())"
    write(tmp, fingerprint * "\n")
    mv(tmp, stamp_file; force = true)
    return nothing
end

function _with_lock_heartbeat(f::Function, lock_file::AbstractString; interval_s::Float64 = 30.0)
    timer = Timer(interval_s; interval = interval_s) do _
        try
            isfile(lock_file) && touch(lock_file)
        catch
        end
    end
    try
        return f()
    finally
        close(timer)
    end
end

function main(args::Vector{String} = copy(ARGS))
    parsed = _parse_args(args)
    parsed === nothing && return 2
    if parsed.help
        print(stdout, _usage())
        return 0
    end
    project_file = Base.active_project()
    if project_file === nothing || !isfile(project_file)
        println(stderr, "AIMORA_SERVICE_PROVISION_ERROR\tINVALID_PROJECT")
        return 2
    end
    fingerprint = _compute_environment_fingerprint(project_file)
    stamp_file = _stamp_path(project_file)

    if !parsed.force && _cache_is_valid(stamp_file, fingerprint)
        println(stdout, "AIMORA_SERVICE_PROVISION_READY\tcached\t", fingerprint, "\t0")
        flush(stdout)
        return 0
    end
    if parsed.check_only
        println(stdout, "AIMORA_SERVICE_PROVISION_REQUIRED\t", fingerprint)
        flush(stdout)
        return 3
    end

    t0_ns = time_ns()
    mkpath(dirname(stamp_file))
    lock_file = stamp_file * ".lock"
    return mkpidlock(lock_file; stale_age = 900.0) do
        return _with_lock_heartbeat(lock_file) do
            # Recompute effective digest under lock so any mutation while waiting is observed.
            effective_fp = _compute_environment_fingerprint(project_file)
            if !parsed.force && _cache_is_valid(stamp_file, effective_fp)
                elapsed_ms = round(Int, (time_ns() - t0_ns) / 1.0e6)
                println(stdout, "AIMORA_SERVICE_PROVISION_READY\tcached_after_wait\t", effective_fp, "\t", elapsed_ms)
                flush(stdout)
                return 0
            end

            println(stdout, "AIMORA_SERVICE_PROVISION_START\t", effective_fp)
            flush(stdout)

            if !haskey(ENV, "JULIA_NUM_PRECOMPILE_TASKS")
                bounded_tasks = clamp(Sys.CPU_THREADS ÷ 2, 1, 4)
                ENV["JULIA_NUM_PRECOMPILE_TASKS"] = string(bounded_tasks)
            end
            try
                pkg_mod = Base.require(Base.PkgId(PKG_STDLIB_UUID, "Pkg"))
                Base.invokelatest(pkg_mod.precompile; strict = true, io = stderr)
                Base.require(Base.PkgId(SERVICE_PKG_UUID, SERVICE_PKG_NAME))
                post_fp = _compute_environment_fingerprint(project_file)
                if post_fp != effective_fp
                    # Inputs mutated during precompilation: rebuild once for the new effective digest.
                    effective_fp = post_fp
                    Base.invokelatest(pkg_mod.precompile; strict = true, io = stderr)
                    Base.require(Base.PkgId(SERVICE_PKG_UUID, SERVICE_PKG_NAME))
                    final_fp = _compute_environment_fingerprint(project_file)
                    final_fp == effective_fp || error("environment inputs mutated repeatedly during provisioning")
                end
                _write_stamp_atomically(stamp_file, effective_fp)
            catch err
                println(stderr, "AIMORA_SERVICE_PROVISION_ERROR\tPRECOMPILE_FAILED\t", typeof(err))
                showerror(stderr, err, catch_backtrace())
                println(stderr)
                flush(stderr)
                return 1
            end
            elapsed_ms = round(Int, (time_ns() - t0_ns) / 1.0e6)
            println(stdout, "AIMORA_SERVICE_PROVISION_READY\tbuilt\t", effective_fp, "\t", elapsed_ms)
            flush(stdout)
            return 0
        end
    end
end

exit(main())
