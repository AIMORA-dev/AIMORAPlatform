# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

function _rename_directory_noreplace(stage::String, destination::String)
    # The existence check and publication must be one filesystem operation.
    # Base.mv may replace a concurrently created empty directory or fall back to copying.
    @static if Sys.iswindows()
        moved = ccall((:MoveFileExW, "kernel32"), stdcall, Int32,
            (Ptr{UInt16}, Ptr{UInt16}, UInt32), Base.cwstring(stage),
            Base.cwstring(destination), 0)
        moved != 0 && return :published
        code = Base.Libc.GetLastError()
        # ERROR_FILE_EXISTS and ERROR_ALREADY_EXISTS
        code in (80, 183) || Base.windowserror("Publish project directory", code)
    elseif Sys.islinux() || Sys.isapple()
        @static if Sys.islinux()
            at_fdcwd = Cint(-100)
            rename_noreplace = Cuint(1)
            moved = ccall(:renameat2, Cint, (Cint, Cstring, Cint, Cstring, Cuint),
                at_fdcwd, stage, at_fdcwd, destination, rename_noreplace)
        else
            rename_excl = Cuint(0x00000004)
            moved = ccall(:renamex_np, Cint, (Cstring, Cstring, Cuint),
                stage, destination, rename_excl)
        end
        moved == 0 && return :published
        code = Base.Libc.errno()
        code == Base.Libc.EEXIST || throw(SystemError("Publish project directory", code))
    else
        return :unsupported
    end
    return :exists
end
