return function()
	filter {}
	defines { 'STATE_FIVE' }

	dofile('components/citizen-server-state/init.lua')

	dofile('components/citizen-server-state/rust.lua')
end
