-- Links the Rust parts of OneSync into the current project if the build made them (ONESYNC_RUST_LIB names the library).
-- Without it the original C++ is compiled.
local library = os.getenv('ONESYNC_RUST_LIB')

if library and os.isfile(library) then
	filter { 'configurations:Release' }
		defines { 'ONESYNC_RUST' }
		linkoptions { '"' .. path.translate(library, '\\') .. '"' }
		-- used by Rust's standard library
		links { 'ntdll', 'userenv', 'ws2_32', 'dbghelp' }

	filter {}
end
