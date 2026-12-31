#+build darwin
package konbu_app

import "core:fmt"
import NS "core:sys/darwin/Foundation"

foreign import carbon_register "system:Carbon.framework"

@(default_calling_convention = "c")
foreign carbon_register {
	TISRegisterInputSource :: proc(location: ^NS.URL) -> i32 ---
}

// Make macOS list the bundle that contains this program without a new login. Run after an
// installation; it neither enables nor selects an input source.
register_input_source :: proc() -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	bundle := NS.Bundle.mainBundle()
	if bundle == nil || bundle->bundleIdentifier() == nil {
		fmt.eprintln("konbu --register: not inside an app bundle")
		return false
	}
	url := bundle->bundleURL()
	if url == nil {
		return false
	}
	status := TISRegisterInputSource(url)
	if status != 0 {
		fmt.eprintfln("konbu --register: macOS refused the input method (%d)", status)
		return false
	}
	fmt.println("konbu: registered; add it under System Settings > Keyboard > Text Input")
	return true
}
